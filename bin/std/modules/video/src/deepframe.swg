#global public

using Core, Core.Errors, Core.Math, Pixel

// One decoded picture in planar YUV, at the precision its codec decodes.
//
// It has the layout of [[Video.PlanarFrame]], with samples of sixteen bits whose low `bitDepth` bits are
// used, so nothing is rounded. An eight-bit stream gives eight-bit samples. [[Video.PlanarFrame]] is
// smaller, and what a renderer draws; this one is for measuring, grading, or encoding again.
//
// The samples are those the codec decoded, whatever `color` states about them. PQ and HLG samples
// stay on their curve, and [[Video.DeepFrame.convertToLinear]] turns them into light.
//
// Storage is reused across frames, so decoding a whole stream allocates one picture in total.
struct DeepFrame
{
    public
    {
        luma:    Array!{u16}     // Full-resolution luma, `height` rows of `strideLuma`.
        chromaB: Array!{u16}     // Blue-difference chroma.
        chromaR: Array!{u16}     // Red-difference chroma.
        alpha:   Array!{u16}     // Full-resolution opacity with the rows of luma, or empty for an opaque picture.

        width:  s32     // Visible picture width in luma samples.
        height: s32     // Visible picture height in luma samples.

        strideLuma:   u32     // Samples between luma rows, and between alpha rows.
        strideChroma: u32     // Samples between chroma rows.

        bitDepth:       u32 = 8     // Bits of a luma sample.
        chromaBitDepth: u32 = 8     // Bits of a chroma sample, which some streams code apart from those of luma.
        alphaBitDepth:  u32         // Bits of an alpha sample, or zero without alpha. Alpha always uses its full range.

        chromaShift:      s32       = 1          // The horizontal chroma shift: one for 4:2:0 or 4:2:2, and zero for 4:4:4.
        fullHeightChroma: bool                   // Keeps chroma at full height when it has half width.
        studioRange:      bool      = true       // Whether the samples use the studio range rather than the full one.
        matrix:           YuvMatrix = .Bt601     // Matrix that converts the planes to RGB, the usual one when `color` leaves it unspecified.
        color:            FrameColor             // What the stream declares about its colors.
        fieldOrder:       FieldOrder             // How the stream says the rows were captured.
    }

    internal narrow: PlanarFrame     // Holds the picture of a codec that decodes eight bits.
}

impl DeepFrame
{
    // Returns the number of chroma rows: the luma rows shifted down and rounded up.
    mtd const chromaHeight()->s32 => .chromaShift and not .fullHeightChroma ? .height / 2 + .height % 2 : .height

    // Converts a PQ or HLG picture to linear sRGB light, one row of `target` for each row of luma.
    //
    // `target` becomes `RGBF16`. One is [[Pixel.HdrDiffuseWhite]], brighter samples exceed it, and colors
    // outside the sRGB gamut have negative components. Nothing is clipped nor tone-mapped. HLG is
    // converted for a display of 1000 candelas per square meter. Chroma is interpolated from the middle of
    // its luma samples, wherever `color` places it. A picture that declares a transfer without its primaries
    // or matrix has those of Rec. ITU-R BT.2020. Alpha is left out.
    //
    // Fails with [[Core.Errors.UnsupportedFormatError]] when the picture has another transfer curve, or
    // primaries that [[Pixel.ColorPrimaries.fromCicp]] does not know.
    mtd const convertToLinear(target: *Image) fail
    {
        if not .color.isHighDynamicRange()
        {
            fail UnsupportedFormatError{"linear light conversion needs PQ or HLG samples"}
        }

        let primaries = try sourcePrimaries(.color.primaries)
        let color     = try HdrColor.create(.color.transfer == PqTransfer ? .Pq : .Hlg, primaries)
        deref target = Image.create(.width, .height, .RGBF16)
        let frame     = me
        let converter = ref color
        parallel for |frame, target, converter| row in .height
        {
            var rows = CodedRows.create(frame)
            frame.codedRow(cast(s32, row), ref rows)
            converter.storeRow(target, cast(s32, row), rows.red, rows.green, rows.blue)
        }

        target.setColorEncoding(.Linear)
    }
}

internal impl DeepFrame
{
    // Sizes the planes. Those that already have the right size are kept.
    mtd resize(width, height, chromaShift: s32, fullHeightChroma: bool, bitDepth, chromaBitDepth: u32, alphaBitDepth = 0_u32)
    {
        .width            = width
        .height           = height
        .chromaShift      = chromaShift
        .fullHeightChroma = fullHeightChroma
        .bitDepth         = bitDepth
        .chromaBitDepth   = chromaBitDepth
        .alphaBitDepth    = alphaBitDepth
        .fieldOrder       = .Unspecified
        .strideLuma       = cast(u32, width)
        .strideChroma     = cast(u32, chromaShift ? width / 2 + width % 2 : width)

        let lumaSize   = cast(u64, .strideLuma) * cast(u64, height)
        let chromaSize = cast(u64, .strideChroma) * cast(u64, .chromaHeight())
        resizePlane(ref .luma, lumaSize)
        resizePlane(ref .chromaB, chromaSize)
        resizePlane(ref .chromaR, chromaSize)
        resizePlane(ref .alpha, alphaBitDepth ? lumaSize : 0)
    }

    private func resizePlane(plane: *Array!{u16}, count: u64)
    {
        if plane.count != count
        {
            plane.resize(count)
        }
    }

    // Gives a picture without colors its neutral chroma.
    mtd clearChroma()
    {
        let middle = cast(u16, 1_u32 << (.chromaBitDepth - 1))
        .chromaB.fill(middle)
        .chromaR.fill(middle)
    }

    // Takes an eight-bit picture over.
    mtd widen(source: *const PlanarFrame)
    {
        .resize(source.width, source.height, source.chromaShift, source.fullHeightChroma, 8, 8)
        .studioRange = source.studioRange
        .matrix      = source.matrix
        .color       = source.color
        .fieldOrder  = source.fieldOrder
        let chromaRows = cast(u64, .chromaHeight())
        copyDeepPlane!{u8}(.luma.storage(), .strideLuma, source.luma.storage(), source.strideLuma, .strideLuma, cast(u64, .height))
        copyDeepPlane!{u8}(.chromaB.storage(), .strideChroma, source.chromaB.storage(), source.strideChroma, .strideChroma, chromaRows)
        copyDeepPlane!{u8}(.chromaR.storage(), .strideChroma, source.chromaR.storage(), source.strideChroma, .strideChroma, chromaRows)
    }

    // Copies this field into every other row of `target`, from `row` on. The target is twice as high.
    mtd const weaveInto(target: *DeepFrame, row: u64)
    {
        let lumaRows   = cast(u64, .height)
        let chromaRows = cast(u64, .chromaHeight())
        let chroma     = row * target.strideChroma
        copyDeepPlane!{u16}(target.luma.storage() + row * target.strideLuma, 2 * target.strideLuma, .luma.storage(), .strideLuma, .strideLuma, lumaRows)
        copyDeepPlane!{u16}(target.chromaB.storage() + chroma, 2 * target.strideChroma, .chromaB.storage(), .strideChroma, .strideChroma, chromaRows)
        copyDeepPlane!{u16}(target.chromaR.storage() + chroma, 2 * target.strideChroma, .chromaR.storage(), .strideChroma, .strideChroma, chromaRows)
    }

    // Sizes this frame to weave two pictures like `field` into it.
    mtd prepareWeave(field: *const DeepFrame)
    {
        .resize(field.width, field.height * 2, field.chromaShift, field.fullHeightChroma, field.bitDepth, field.chromaBitDepth)
        .studioRange = field.studioRange
        .matrix      = field.matrix
    }

    // Converts row `y` to coded red, green and blue between zero and one, still on their transfer curve.
    mtd const codedRow(y: s32, rows: *CodedRows)
    {
        let width      = cast(u64, .width)
        let luma       = sampleLevels(.bitDepth, .studioRange, isChroma: false)
        let isIdentity = .matrix == .Identity
        let chroma     = sampleLevels(.chromaBitDepth, .studioRange, isChroma: not isIdentity)
        let source     = .luma.storage() + cast(u64, y) * .strideLuma
        convertSamples(rows.green, source, width, 1, luma)
        .chromaRow(.chromaB.storage(), y, rows.blue, rows.mixed, chroma)
        .chromaRow(.chromaR.storage(), y, rows.red, rows.mixed, chroma)
        if isIdentity
        {
            // The planes already hold green, blue and red.
            var x = 0_u64
            while x < width
            {
                for row in [rows.red, rows.green, rows.blue]
                {
                    Simd.store(row + x, Math.saturate(Simd.loadWide(row + x)))
                }

                x += 8
            }

            return
        }

        let redWeight   = .matrix == .Bt709 ? 0.2126_f32 : .matrix == .Bt2020 ? 0.2627_f32 : 0.299_f32
        let blueWeight  = .matrix == .Bt709 ? 0.0722_f32 : .matrix == .Bt2020 ? 0.0593_f32 : 0.114_f32
        let greenWeight = 1 - redWeight - blueWeight
        let redScale    = 2 * (1 - redWeight)
        let blueScale   = 2 * (1 - blueWeight)
        let greenRed    = redWeight * redScale / greenWeight
        let greenBlue   = blueWeight * blueScale / greenWeight
        var x           = 0_u64
        while x < width
        {
            let light = Simd.loadWide(rows.green + x)
            let red   = Simd.loadWide(rows.red + x)
            let blue  = Simd.loadWide(rows.blue + x)
            Simd.store(rows.green + x, Math.saturate(light - red * greenRed - blue * greenBlue))
            Simd.store(rows.red + x, Math.saturate(light + red * redScale))
            Simd.store(rows.blue + x, Math.saturate(light + blue * blueScale))
            x += 8
        }
    }

    // Interpolates one row of a chroma plane at the centers of the luma samples. `mixed` is scratch.
    private mtd const chromaRow(plane: [*] const u16, y: s32, target, mixed: [*] f32, levels: SampleLevels)
    {
        // The nearest chroma sample holds three quarters of the weight along a halved axis.
        let isHalfHeight = .chromaShift != 0 and not .fullHeightChroma
        let near         = isHalfHeight ? y / 2 : y
        let far          = isHalfHeight ? Math.clamp(y & 1 ? near + 1 : near - 1, 0_s32, .chromaHeight() - 1) : near
        let first        = plane + cast(u64, near) * .strideChroma
        let other        = plane + cast(u64, far) * .strideChroma
        if not .chromaShift
        {
            convertSamples(target, first, cast(u64, .width), 1, levels)
            return
        }

        // One more sample on each side repeats the ends.
        let count = cast(u64, .width / 2 + .width % 2)
        let row   = mixed + 1
        convertSamples(row, first, count, 0.75, levels, other, 0.25)
        mixed[0]   = row[0]
        row[count] = row[count - 1]
        var column = 0_u64
        while column < count
        {
            let middle = Simd.load(row + column) * 0.75_f32
            let even   = cast #bit(Simd.U32x4, middle + Simd.load(mixed + column) * 0.25_f32)
            let odd    = cast #bit(Simd.U32x4, middle + Simd.load(row + column + 1) * 0.25_f32)
            Simd.store(target + column * 2, cast #bit(Simd.F32x4, Simd.interleaveLow(even, odd)))
            Simd.store(target + column * 2 + 4, cast #bit(Simd.F32x4, Simd.interleaveHigh(even, odd)))
            column += 4
        }
    }
}

// One row of coded colors, with room to compute eight of them at a time.
internal struct CodedRows
{
    red, green, blue: [*] f32
    mixed:   [*] f32
    storage: Array!{f32}
}

internal impl CodedRows
{
    func create(frame: *const DeepFrame)->CodedRows
    {
        let stride = (cast(u64, frame.width) + 7) / 8 * 8 + 8
        var storage: Array!{f32}
        storage.resize(stride * 4)
        let first = storage.storage()
        return {first, first + stride, first + stride * 2, first + stride * 3, #move storage}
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

// Converts `count` samples, or the weighted sum of two rows. `target` has room up to a multiple of eight.
private func convertSamples(target: [*] f32, source: [*] const u16, count: u64, weight: f32, levels: SampleLevels, other: maybe [*] const u16 = null, otherWeight = 0_f32)
{
    // Reads samples as floats. The bits of a small integer are the mantissa of a float of 2^23.
    #[Swag.Inline]
    func load(from: [*] const u16, count: u64)->Simd.F32x8
    {
        var last: [8] u16
        var row = from
        if count < 8
        {
            Memory.copy(last.buffer, from, count * #sizeof(u16))
            row = last.buffer
        }

        return cast #bit(Simd.F32x8, Simd.widen(Simd.load(row)) | 0x4B00_0000_u32) - 8388608_f32
    }

    let offset = levels.zero * levels.scale
    var x      = 0_u64
    while x < count
    {
        var value = load(source + x, count - x) * (weight * levels.scale)
        if other
        {
            value += load(other + x, count - x) * (otherWeight * levels.scale)
        }

        Simd.store(target + x, value - offset)
        x += 8
    }
}

// Copies rows of samples whose pitches are in samples.
internal func copyDeepPlane!{T}(target: [*] u16, targetStride: u64, source: [*] const T, sourceStride, width, height: u64)
{
    for row in height
    {
        let output = target + row * targetStride
        let input  = source + row * sourceStride
        #static if T == u16
        {
            Memory.copy(output, input, width * #sizeof(u16))
        }
        else
        {
            for column in width
            {
                output[column] = input[column]
            }
        }
    }
}
