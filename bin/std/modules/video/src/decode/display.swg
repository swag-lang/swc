//! Format: Eight-bit output of high dynamic range pictures.
//! Supported: PQ and HLG samples of any depth, shown as sRGB with a diffuse white of 203 candelas per square meter.
//! Not supported: Tone mapping. Brighter light and colors outside sRGB are clipped.
//! Role: This file turns the deep samples of a picture into what a player shows, the way high dynamic range stills are.
//
#global internal

using Core, Core.Errors, Pixel

// Steps of the table that holds a transfer curve, between which light is interpolated.
//
// The nearest step is not enough: light can be fifty times that of the diffuse white, and converting
// the primaries takes such components from one another to give a dark one.
private const CurveSteps = 4096_u32

// Steps of the table that encodes light, which `Pixel.linearToSrgbByte` resolves no finer.
private const LightSteps = 16384_u32

// Steps of the exposure table, which follows the square root of the luminance of a pixel.
private const GainSteps = 16384_u32

// Rows that one job converts.
private const RowsPerBand = 16_s32

// The tables that turn coded colors into sRGB bytes, for one transfer curve and one set of primaries.
struct DisplayTables
{
    curve:     Array!{f32}          // Light by coded value.
    slope:     Array!{f32}          // What the next step of the curve adds.
    gain:      Array!{f32}          // What scene light of a luminance is multiplied by in HLG. Empty for PQ.
    bytes:     Array!{s32}          // sRGB bytes by light.
    matrix:    [3] Math.Vector3     // What the light of each source primary adds to the sRGB components.
    luminance: Math.Vector3         // Luminance of the source primaries.
    transfer:  u8
    primaries: u8
}

impl DisplayTables
{
    mtd prepare(transfer, primaries: u8) fail
    {
        if .transfer == transfer and .primaries == primaries
        {
            return
        }

        let source = try sourcePrimaries(primaries)
        let isHlg  = transfer == HlgTransfer
        let color  = try HdrColor.create(isHlg ? .Hlg : .Pq, source)
        .curve.resize(CurveSteps + 1)
        .slope.resize(CurveSteps + 1)
        for index in CurveSteps + 1
        {
            let light = color.lightOf(cast(f32, index) / CurveSteps)
            .curve[index] = light
            .slope[index] = index < CurveSteps ? color.lightOf(cast(f32, index + 1) / CurveSteps) - light : 0
        }

        .bytes.resize(LightSteps + 1)
        for ref value, index in .bytes
        {
            deref value = Pixel.linearToSrgbByte(cast(f32, index) / LightSteps)
        }

        // The light of PQ goes through a matrix alone, which the primaries give one by one.
        let linear = try HdrColor.create(.Pq, source)
        let white  = linear.displayOf({1, 1, 1}).y
        let scale  = isHlg ? 1 / white : 1_f32
        const SrgbLuminance = Math.Vector3{0.21264, 0.71517, 0.07219}
        .matrix    = [linear.displayOf({1, 0, 0}), linear.displayOf({0, 1, 0}), linear.displayOf({0, 0, 1})]
        .luminance = {.matrix[0].dot(SrgbLuminance), .matrix[1].dot(SrgbLuminance), .matrix[2].dot(SrgbLuminance)}
        .luminance *= 1 / white
        for ref column in .matrix
        {
            deref column *= scale
        }

        .gain.clear()
        if isHlg
        {
            .gain.resize(GainSteps + 1)
            for ref factor, index in .gain
            {
                let root  = Math.max(cast(f32, index), 0.5) / GainSteps
                let light = root * root
                deref factor = color.displayOf({light, light, light}).y / light
            }
        }

        .transfer  = transfer
        .primaries = primaries
    }

    // Converts `count` coded colors to green, blue and red bytes. The rows can be read up to a multiple of eight.
    mtd const convertRow(red, green, blue: [*] const f32, outRed, outGreen, outBlue: [*] u8, count: u64)
    {
        var x = 0_u64
        while x < count
        {
            var r = .light(red + x)
            var g = .light(green + x)
            var b = .light(blue + x)
            if not .gain.isEmpty()
            {
                let luminance = r * .luminance.x + g * .luminance.y + b * .luminance.z
                let root      = Math.sqrt(luminance) * cast(f32, GainSteps) + 0.5_f32
                let index     = Simd.truncateToS32(Math.min(root, Simd.splatWide(cast(f32, GainSteps))))
                let factor    = cast #bit(Simd.F32x8, Simd.gather(cast([*] const s32, .gain.storage()), cast #bit(Simd.U32x8, index)))
                r *= factor
                g *= factor
                b *= factor
            }

            let left = count - x
            .store(outRed + x, r * .matrix[0].x + g * .matrix[1].x + b * .matrix[2].x, left)
            .store(outGreen + x, r * .matrix[0].y + g * .matrix[1].y + b * .matrix[2].y, left)
            .store(outBlue + x, r * .matrix[0].z + g * .matrix[1].z + b * .matrix[2].z, left)
            x += 8
        }
    }

    #[Swag.Inline]
    private mtd const light(row: [*] const f32)->Simd.F32x8
    {
        let position = Simd.loadWide(row) * cast(f32, CurveSteps)
        let step     = cast #bit(Simd.U32x8, Simd.truncateToS32(position))
        let base     = cast #bit(Simd.F32x8, Simd.gather(cast([*] const s32, .curve.storage()), step))
        let slope    = cast #bit(Simd.F32x8, Simd.gather(cast([*] const s32, .slope.storage()), step))
        return base + slope * (position - Math.trunc(position))
    }

    #[Swag.Inline]
    private mtd const store(target: [*] u8, light: Simd.F32x8, left: u64)
    {
        let index = Simd.truncateToS32(Math.saturate(light) * cast(f32, LightSteps) + 0.5_f32)
        let value = Simd.gather(.bytes.storage(), cast #bit(Simd.U32x8, index))
        let words = cast #bit(Simd.S16x8, Simd.packUnsigned(value))
        let bytes = Simd.packUnsigned(words, words)
        if left >= 8
        {
            Simd.storeLow8(target, bytes)
            return
        }

        for column in left
        {
            target[column] = bytes[column]
        }
    }
}

// Returns the primaries of a high dynamic range picture. One that names none has those of BT.2020.
func sourcePrimaries(code: u8)->ColorPrimaries fail => try ColorPrimaries.fromCicp(code == 2 ? 9 : code)

// Gives the pictures of one stream to its reader, in the eight-bit form of a player or at their own depth.
#[Swag.NoCopy]
struct DisplayOutput
{
    declared: FrameColor      // What the container states.
    color:    FrameColor      // What is known about the picture that `begin` announced.
    deep:     DeepFrame       // Receives the samples of a picture to convert.
    planes:   PlanarFrame     // Keeps the storage of a picture converted to packed colors.
    tables:   DisplayTables
}

impl DisplayOutput
{
    // Takes the next picture. Returns whether its samples follow a high dynamic range curve, so that the
    // eight-bit forms come from `show` or `showImage` once `deep` holds them.
    mtd begin(color: *const FrameColor)->bool
    {
        .color = deref color
        .color.complete(ref .declared)
        return .color.isHighDynamicRange()
    }

    // Completes a picture that was copied at its own depth.
    mtd const describe(frame: *DeepFrame)
    {
        frame.color = .color
        if not .color.isHighDynamicRange()
        {
            return
        }

        // Eight-bit defaults for older pictures do not fit these.
        switch .color.matrix
        {
        case 0:        frame.matrix = frame.chromaShift ? .Bt2020 : .Identity
        case 1:        frame.matrix = .Bt709
        case 2, 9, 10: frame.matrix = .Bt2020
        case 5, 6:     frame.matrix = .Bt601
        }

        if .color.range != .Unspecified
        {
            frame.studioRange = .color.range == .Limited
        }
    }

    // Converts the picture of `deep` to green, blue and red planes of sRGB.
    mtd show(target: *PlanarFrame) fail
    {
        .describe(ref .deep)

        // A picture with rare primaries still plays, as if they were those of BT.2020.
        catch .tables.prepare(.color.transfer, .color.primaries) { try .tables.prepare(.color.transfer, 9); }

        let frame  = ref .deep
        let tables = ref .tables
        target.resize(frame.width, frame.height, chromaShift: 0)
        target.matrix      = .Identity
        target.studioRange = false
        target.color       = .color
        target.fieldOrder  = frame.fieldOrder
        parallel for |frame, tables, target| band in cast(u64, (frame.height + RowsPerBand - 1) / RowsPerBand)
        {
            let first = cast(s32, band) * RowsPerBand
            let width = cast(u64, frame.width)
            var rows  = CodedRows.create(frame)
            for y in first until Math.min(first + RowsPerBand, frame.height)
            {
                frame.codedRow(y, ref rows)
                let start = cast(u64, y) * target.strideLuma
                tables.convertRow(rows.red, rows.green, rows.blue, target.chromaR.storage() + start, target.luma.storage() + start, target.chromaB.storage() + start, width)
            }
        }
    }

    mtd showImage(target: *Image) fail
    {
        try .show(ref .planes)
        .planes.view().convertToRgb(target)
    }
}
