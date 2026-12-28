//! Shows and converts high dynamic range pictures that are still in planar YUV.
//! Role: Owns the borrowed view and its conversion to images and planes. Renderers can draw directly from the view.

#global #[Swag.StrictSafety]

using Core, Core.Errors, Core.Math

// Borrows one PQ or HLG picture in planar YUV, with samples of sixteen bits, from whatever produced it.
//
// It is the high dynamic range counterpart of [[Pixel.YuvPlanarView]], with the same planes, row order
// and chroma layouts. Strides count samples. A renderer draws it as sRGB, where one is
// [[Pixel.HdrDiffuseWhite]]: brighter light and colors outside sRGB are clipped, without tone mapping.
public struct HdrPlanarView
{
    public
    {
        luma:    [..] const u16     // Full-resolution luma, from the visible corner, or green with `YuvMatrix.Identity`.
        chromaB: [..] const u16     // Blue-difference chroma, or blue.
        chromaR: [..] const u16     // Red-difference chroma, or red.

        lumaStride:   u64     // Samples between luma rows.
        chromaStride: u64     // Samples between chroma rows.

        width:  s32     // Visible width in luma samples.
        height: s32     // Visible height in luma samples.

        bitDepth:       u32 = 10     // Low bits of a luma sample that are used, from 8 to 16.
        chromaBitDepth: u32 = 10     // The same for a chroma sample.

        // The horizontal chroma shift. Use one for 4:2:0 or 4:2:2, and zero for 4:4:4.
        chromaShift:      s32 = 1
        fullHeightChroma: bool     // Keeps chroma at full height when it has half width.

        matrix:      YuvMatrix = .Bt2020     // Matrix from the planes to coded RGB.
        studioRange: bool      = true        // Whether the samples use the studio range rather than the full one.

        transfer:  HdrTransfer        // Curve of the coded samples. HLG is shown as on a display of 1000 candelas per square meter.
        primaries: ColorPrimaries     // Primaries of the coded colors.

        // Opacity of every luma sample over its full range, or null for an opaque picture.
        //
        // The colors are not multiplied by it.
        alpha:         maybe [..] const u16
        alphaStride:   u64          // Samples between opacity rows; unused without them.
        alphaBitDepth: u32 = 16     // Low bits of an opacity sample that are used, from 8 to 16.
    }
}

public impl HdrPlanarView
{
    // Reports whether dimensions, depths, chroma subsampling, and row strides form a supported layout, and the planes have all their rows.
    mtd const isValidLayout()->bool
    {
        func isDepth(bits: u32)->bool
            where never writes => bits >= 8 and bits <= 16

        if .width <= 0 or
           .height <= 0 or
           (.chromaShift != 0 and .chromaShift != 1) or
           (.matrix == .Identity and .chromaShift) or
           not isDepth(.bitDepth) or
           not isDepth(.chromaBitDepth)
        {
            return false
        }

        if let alpha = .alpha
        {
            if not isDepth(.alphaBitDepth) or not YuvPlanarView.hasRows(alpha.count, .alphaStride, .width, .height)
            {
                return false
            }
        }

        return YuvPlanarView.hasRows(.luma.count, .lumaStride, .width, .height) and
               YuvPlanarView.hasRows(.chromaB.count, .chromaStride, .chromaWidth(), .chromaHeight()) and
               YuvPlanarView.hasRows(.chromaR.count, .chromaStride, .chromaWidth(), .chromaHeight())
    }

    // Returns the width of one chroma plane, in samples.
    mtd const chromaWidth()->s32 => .chromaShift ? .width / 2 + .width % 2 : .width

    // Returns the number of rows of one chroma plane.
    mtd const chromaHeight()->s32 => .chromaShift and not .fullHeightChroma ? .height / 2 + .height % 2 : .height

    // Converts the picture to linear sRGB light, one row of `target` for each row of luma.
    //
    // `target` becomes `RGBF16`. One is [[Pixel.HdrDiffuseWhite]], brighter samples exceed it, and colors
    // outside the sRGB gamut have negative components. Nothing is clipped nor tone-mapped. The opacity is
    // left out. Fails with [[Core.Errors.InvalidFormatError]] when the primaries do not span a color space.
    mtd const convertToLinear(target: *Image) fail
        where ends target
        where lends target
        where target apart from me
    {
        Swag.assert(.isValidLayout(), "HDR planar view has an invalid layout")
        let color = try HdrColor.create(.transfer, .primaries)
        deref target = Image.create(.width, .height, .RGBF16)
        let view      = me
        let converter = ref color
        let output    = target.layout()
        let stored    = target.storedRows()
        parallel for |view, const output, stored, converter| row in stored.count()
        {
            // An image stores its rows from the bottom.
            var rows = CodedRows.create(view)
            view.codedRow(cast(s32, row), ref rows)
            let width = cast(u64, view.width)
            converter.writeRow(stored.fromEnd(row), ref output, rows.red[until width], rows.green[until width], rows.blue[until width])
        }

        target.setColorEncoding(.Linear)
    }
}

impl HdrPlanarView
{
    // Converts row `y` to coded red, green and blue between zero and one, still on their transfer curve.
    internal mtd const codedRow(y: s32, rows: *CodedRows)
    {
        let width      = cast(u64, .width)
        let luma       = sampleLevels(.bitDepth, .studioRange, isChroma: false)
        let isIdentity = .matrix == .Identity
        let chroma     = sampleLevels(.chromaBitDepth, .studioRange, isChroma: not isIdentity)
        let red        = rows.red.toSlice()
        let green      = rows.green.toSlice()
        let blue       = rows.blue.toSlice()
        let mixed      = rows.mixed.toSlice()
        let start      = cast(u64, y) * .lumaStride
        convertSamples(green, .luma[start until start + width], 1, luma)
        .chromaRow(.chromaB, y, blue, mixed, chroma)
        .chromaRow(.chromaR, y, red, mixed, chroma)
        if isIdentity
        {
            // The planes already hold green, blue and red.
            var x = 0_u64
            while x < width
            {
                Slice.storeAt(red, x, Math.saturate(Slice.loadAt!{Simd.F32x8}(red, x)))
                Slice.storeAt(green, x, Math.saturate(Slice.loadAt!{Simd.F32x8}(green, x)))
                Slice.storeAt(blue, x, Math.saturate(Slice.loadAt!{Simd.F32x8}(blue, x)))

                x += 8
            }

            return
        }

        let matrix    = .codedMatrix()
        let greenBlue = matrix.m[1, 1]
        let blueScale = matrix.m[1, 2]
        let redScale  = matrix.m[2, 0]
        let greenRed  = matrix.m[2, 1]
        var x         = 0_u64
        while x < width
        {
            let light = Slice.loadAt!{Simd.F32x8}(green, x)
            let cr    = Slice.loadAt!{Simd.F32x8}(red, x)
            let cb    = Slice.loadAt!{Simd.F32x8}(blue, x)
            Slice.storeAt(green, x, Math.saturate(light + cr * greenRed + cb * greenBlue))
            Slice.storeAt(red, x, Math.saturate(light + cr * redScale))
            Slice.storeAt(blue, x, Math.saturate(light + cb * blueScale))
            x += 8
        }
    }

    // Returns the matrix from the levels of the planes, in a row, to coded red, green and blue.
    internal mtd const codedMatrix()->Matrix3x3
    {
        if .matrix == .Identity
        {
            // The planes already hold green, blue and red.
            return {m: [[0, 1, 0], [0, 0, 1], [1, 0, 0]]}
        }

        let redWeight   = .matrix == .Bt709 ? 0.2126_f32 : .matrix == .Bt2020 ? 0.2627_f32 : 0.299_f32
        let blueWeight  = .matrix == .Bt709 ? 0.0722_f32 : .matrix == .Bt2020 ? 0.0593_f32 : 0.114_f32
        let greenWeight = 1 - redWeight - blueWeight
        let redScale    = 2 * (1 - redWeight)
        let blueScale   = 2 * (1 - blueWeight)
        return {m: [[1, 1, 1], [0, -blueWeight * blueScale / greenWeight, blueScale], [redScale, -redWeight * redScale / greenWeight, 0]]}
    }

    // Interpolates one row of a chroma plane at the centers of the luma samples. `mixed` is scratch.
    private mtd const chromaRow(plane: [..] const u16, y: s32, target, mixed: [..] f32, levels: SampleLevels)
    {
        // The nearest chroma sample holds three quarters of the weight along a halved axis.
        let isHalfHeight = .chromaShift != 0 and not .fullHeightChroma
        let near         = isHalfHeight ? y / 2 : y
        let far          = isHalfHeight ? Math.clamp(y & 1 ? near + 1 : near - 1, 0_s32, .chromaHeight() - 1) : near
        let count        = cast(u64, .chromaWidth())
        let nearStart    = cast(u64, near) * .chromaStride
        let farStart     = cast(u64, far) * .chromaStride
        let first        = plane[nearStart until nearStart + count]
        if not .chromaShift
        {
            convertSamples(target, first, 1, levels)
            return
        }

        // One more sample on each side repeats the ends.
        convertSamples(mixed[1 to], first, 0.75, levels, plane[farStart until farStart + count], 0.25)
        mixed[0]         = mixed[1]
        mixed[count + 1] = mixed[count]
        var column = 0_u64
        while column < count
        {
            let middle = Slice.loadAt!{Simd.F32x4}(mixed, column + 1) * 0.75_f32
            let even   = cast #bit(Simd.U32x4, middle + Slice.loadAt!{Simd.F32x4}(mixed, column) * 0.25_f32)
            let odd    = cast #bit(Simd.U32x4, middle + Slice.loadAt!{Simd.F32x4}(mixed, column + 2) * 0.25_f32)
            Slice.storeAt(target, column * 2, cast #bit(Simd.F32x4, Simd.interleaveLow(even, odd)))
            Slice.storeAt(target, column * 2 + 4, cast #bit(Simd.F32x4, Simd.interleaveHigh(even, odd)))
            column += 4
        }
    }
}

// One row of coded colors, with room to compute eight of them at a time.
internal struct CodedRows
{
    red, green, blue: Array!{f32}
    mixed: Array!{f32}
}

internal impl CodedRows
{
    func create(frame: *const HdrPlanarView)->CodedRows
    {
        let stride = (cast(u64, frame.width) + 7) / 8 * 8 + 8
        var result: #returntype
        result.red.resize(stride)
        result.green.resize(stride)
        result.blue.resize(stride)
        result.mixed.resize(stride)
        return result
    }
}

// How samples map to a signal between zero and one, or around zero for chroma.
internal struct SampleLevels
{
    zero:  f32
    scale: f32
}

internal func sampleLevels(bitDepth: u32, isStudio, isChroma: bool)->SampleLevels
{
    let unit    = cast(f32, 1_u32 << (bitDepth - 8))
    let maximum = cast(f32, (1_u32 << bitDepth) - 1)
    let span    = isStudio ? (isChroma ? 224 : 219) * unit : maximum
    return {isChroma ? 128 * unit : isStudio ? 16 * unit : 0, 1 / span}
}

// Converts the samples of `source`, or the weighted sum of two rows. `target` has room up to a multiple of eight.
private func convertSamples(target: [..] f32, source: [..] const u16, weight: f32, levels: SampleLevels, other: maybe [..] const u16 = null, otherWeight = 0_f32)
{
    // Reads samples as floats. The bits of a small integer are the mantissa of a float of 2^23.
    #[Swag.Inline]
    func load(from: [..] const u16, at: u64)->Simd.F32x8
    {
        var samples: Simd.U16x8
        if from.count - at >= 8
        {
            samples = Slice.loadAt!{Simd.U16x8}(from, at)
        }
        else
        {
            var last: [8] u16
            Slice.copy(last[until from.count - at], from[at to])
            samples = Slice.loadAt!{Simd.U16x8}(last[0 to])
        }

        return cast #bit(Simd.F32x8, Simd.widen(samples) | 0x4B00_0000_u32) - 8388608_f32
    }

    let offset = levels.zero * levels.scale
    var x      = 0_u64
    while x < source.count
    {
        var value = load(source, x) * (weight * levels.scale)
        if other
        {
            value += load(other, x) * (otherWeight * levels.scale)
        }

        Slice.storeAt(target, x, value - offset)
        x += 8
    }
}

// Steps of the table that holds a transfer curve, between which light is interpolated.
//
// The nearest step is not enough: light can be fifty times that of the diffuse white, and converting
// the primaries takes such components from one another to give a dark one.
internal const CurveSteps = 4096_u32

// Steps of the table that encodes light, which `Pixel.linearToSrgbByte` resolves no finer.
internal const LightSteps = 16384_u32

// Steps of the exposure table, which follows the square root of the luminance of a pixel.
internal const GainSteps = 16384_u32

// The tables that turn coded colors into sRGB bytes, for one transfer curve and one set of primaries.
internal struct DisplayTables
{
    curve:     Array!{f32}          // Light by coded value.
    slope:     Array!{f32}          // What the next step of the curve adds.
    gain:      Array!{f32}          // What scene light of a luminance is multiplied by in HLG. Empty for PQ.
    bytes:     Array!{s32}          // sRGB bytes by light.
    matrix:    [3] Math.Vector3     // What the light of each source primary adds to the sRGB components.
    luminance: Math.Vector3         // Luminance of the source primaries.
    transfer:  HdrTransfer
    primaries: ColorPrimaries
    isReady:   bool
}

internal impl DisplayTables
{
    mtd prepare(transfer: HdrTransfer, primaries: ColorPrimaries) fail
        where ends .bytes
        where ends .curve
        where ends .gain
        where ends .slope
    {
        if .isReady and
           .transfer == transfer and
           .primaries.x == primaries.x and
           .primaries.y == primaries.y
        {
            return
        }

        .isReady = false
        let isHlg = transfer == .Hlg
        let color = try HdrColor.create(transfer, primaries)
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
            deref value = linearToSrgbByte(cast(f32, index) / LightSteps)
        }

        // The light of PQ goes through a matrix alone, which the primaries give one by one.
        let linear = try HdrColor.create(.Pq, primaries)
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
        .isReady   = true
    }

    // Converts the coded colors of a row to red, green and blue bytes, as many as `outRed` has. The rows can be read up to a multiple of eight.
    mtd const convertRow(rows: *const CodedRows, outRed, outGreen, outBlue: [..] u8)
    {
        let red   = rows.red.toSlice()
        let green = rows.green.toSlice()
        let blue  = rows.blue.toSlice()
        var x     = 0_u64
        while x < outRed.count
        {
            var r = .light(red, x)
            var g = .light(green, x)
            var b = .light(blue, x)
            if not .gain.isEmpty()
            {
                let luminance = r * .luminance.x + g * .luminance.y + b * .luminance.z
                let root      = Math.sqrt(luminance) * cast(f32, GainSteps) + 0.5_f32
                let index     = Simd.truncateToS32(Math.min(root, Simd.splatWide(cast(f32, GainSteps))))
                let factor    = Slice.gather(.gain.toSlice(), cast #bit(Simd.U32x8, index))
                r *= factor
                g *= factor
                b *= factor
            }

            .store(outRed, x, r * .matrix[0].x + g * .matrix[1].x + b * .matrix[2].x)
            .store(outGreen, x, r * .matrix[0].y + g * .matrix[1].y + b * .matrix[2].y)
            .store(outBlue, x, r * .matrix[0].z + g * .matrix[1].z + b * .matrix[2].z)
            x += 8
        }
    }

    #[Swag.Inline]
    private mtd const light(row: [..] const f32, x: u64)->Simd.F32x8
    {
        let position = Slice.loadAt!{Simd.F32x8}(row, x) * cast(f32, CurveSteps)
        let step     = cast #bit(Simd.U32x8, Simd.truncateToS32(position))
        let base     = Slice.gather(.curve.toSlice(), step)
        let slope    = Slice.gather(.slope.toSlice(), step)
        return base + slope * (position - Math.trunc(position))
    }

    #[Swag.Inline]
    private mtd const store(target: [..] u8, x: u64, light: Simd.F32x8)
    {
        let index = Simd.truncateToS32(Math.saturate(light) * cast(f32, LightSteps) + 0.5_f32)
        let value = Slice.gather(.bytes.toSlice(), cast #bit(Simd.U32x8, index))
        let words = cast #bit(Simd.S16x8, Simd.packUnsigned(value))
        let bytes = Simd.packUnsigned(words, words)
        if target.count - x >= 8
        {
            Slice.storeAt(target, x, cast #bit(Simd.U64x2, bytes)[0])
            return
        }

        for column in target.count - x
        {
            target[x + column] = bytes[column]
        }
    }
}

// Rows that one job converts.
internal const RowsPerBand = 16_s32

// Converts high dynamic range pictures to sRGB, as the renderers show them.
//
// It keeps the tables of the last curve and primaries, so one converter serves a whole stream. A caller
// that draws through a renderer hands it the [[Pixel.HdrPlanarView]] instead: a graphics processor
// converts where it draws.
#[Swag.NoCopy]
public struct HdrDisplay
{
    tables:         DisplayTables
    gainThresholds: Array!{u32}    // Exact CPU gain boundaries, first prepared for GPU HLG.
}

public impl HdrDisplay
{
    // Converts a picture to three planes of sRGB bytes, whose rows are `stride` bytes apart and run top-down.
    //
    // Each plane has `stride` bytes for every row of the picture.
    // The opacity is left out. Fails with [[Core.Errors.InvalidFormatError]] when the primaries do not span
    // a color space.
    mtd convertToPlanes(view: *const HdrPlanarView, red, green, blue: [..] u8, stride: u64) fail
        where ends .tables.bytes
        where ends .tables.curve
        where ends .tables.gain
        where ends .tables.slope
        where lends red
        where lends green
        where lends blue
    {
        Swag.assert(view.isValidLayout() and stride >= cast(u64, view.width), "HDR planar view has an invalid layout")
        try .tables.prepare(view.transfer, view.primaries)
        let tables     = ref .tables
        let size       = stride * cast(u64, view.height)
        let redBands   = Swag.partsOf(red[until size], stride * RowsPerBand)
        let greenBands = Swag.partsOf(green[until size], stride * RowsPerBand)
        let blueBands  = Swag.partsOf(blue[until size], stride * RowsPerBand)
        parallel for |view, tables, const redBands, const greenBands, const blueBands, stride| band in redBands.count()
        {
            let width     = cast(u64, view.width)
            let redRows   = redBands[band]
            let greenRows = greenBands[band]
            let blueRows  = blueBands[band]
            let first     = cast(s32, band) * RowsPerBand
            var rows      = CodedRows.create(view)
            for y in first until Math.min(first + RowsPerBand, view.height)
            {
                view.codedRow(y, ref rows)
                let start = cast(u64, y - first) * stride
                tables.convertRow(ref rows,
                                  redRows[start until start + width],
                                  greenRows[start until start + width],
                                  blueRows[start until start + width])
            }
        }
    }

    // Converts a picture to an sRGB image, which is created or reused.
    //
    // It is straight `RGBA8` for a picture with an opacity, and `RGB8` for an opaque one. Fails with
    // [[Core.Errors.InvalidFormatError]] when the primaries do not span a color space.
    mtd convertToImage(view: *const HdrPlanarView, target: *Image) fail
        where ends .tables.bytes
        where ends .tables.curve
        where ends .tables.gain
        where ends .tables.slope
        where ends target
        where lends target
        where target apart from view
    {
        Swag.assert(view.isValidLayout(), "HDR planar view has an invalid layout")
        try .tables.prepare(view.transfer, view.primaries)
        let format = view.alpha ? PixelFormat.RGBA8 : PixelFormat.RGB8
        if target.width != view.width or
           target.height != view.height or
           target.pixelFormat != format or
           target.alphaMode != .Straight
        {
            deref target = Image.create(view.width, view.height, format)
        }

        let tables = ref .tables
        let stride = cast(u64, target.rowStride)
        let size   = target.bytesPerPixel
        let bands  = target.storedBands(RowsPerBand)
        parallel for |view, tables, bands, stride, size| band in bands.count()
        {
            // Local values: a write of a byte could change what a closure captured.
            let pixels = bands[band]
            let line   = stride
            let step   = cast(u64, size)
            let width  = cast(u64, view.width)
            var rows   = CodedRows.create(view)
            var bytes: Array!{u8}
            bytes.resize(width * 3)
            let red   = bytes[until width]
            let green = bytes[width until width * 2]
            let blue  = bytes[width * 2 to]
            let count = pixels.count / line
            for index in count
            {
                // An image stores its rows from the bottom.
                let row = count - 1 - index
                let y   = view.height - 1 - cast(s32, band * RowsPerBand + row)
                view.codedRow(y, ref rows)
                tables.convertRow(ref rows, red, green, blue)
                let output = pixels[row * line until row * line + width * step]
                for x in width
                {
                    output[x * step]     = red[x]
                    output[x * step + 1] = green[x]
                    output[x * step + 2] = blue[x]
                }

                let alpha = view.alpha
                if alpha
                {
                    let source  = alpha[cast(u64, y) * view.alphaStride to]
                    let maximum = (1_u32 << view.alphaBitDepth) - 1
                    for x in width
                    {
                        output[x * 4 + 3] = cast(u8, (Math.min(cast(u32, source[x]), maximum) * 255 + maximum / 2) / maximum)
                    }
                }
            }
        }
    }
}
