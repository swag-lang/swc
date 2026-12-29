//! Format: Apple ProRes (SMPTE RDD 36) decoder component.
//! Supported: 4:2:2 and 4:4:4 frames at the depth they are decoded with, and planar export with alpha at that depth or in eight bits.
//! Role: This file owns picture storage and its export to what a reader returns.
//
#global #[Swag.StrictSafety]
#global namespace ProRes
#global internal

using Core, Core.Math, Pixel

// How the alpha of a frame is decoded.
enum AlphaForm
{
    Bytes     // Reduced to eight bits.
    Coded     // As the frame codes it.
}

// One decoded frame, in whole macroblocks. Field pictures write every second row of it.
#[Swag.NoCopy]
struct Frame
{
    planes:        [3] Array!{u16}     // Luma, blue-difference chroma, red-difference chroma.
    strides:       [3] u64             // In samples.
    alpha:         Array!{u8}          // Rows of the luma stride, empty when the frame has none or this form is not wanted.
    deepAlpha:     Array!{u16}         // The same for the coded form.
    deepAlphaBits: u32
    width:         u32
    height:        u32
    is444:         bool
    matrix:        YuvMatrix
    order:         FieldOrder
}

impl Frame
{
    // Sizes the planes for one frame, keeping what is already the right size.
    mtd prepare(header: *const FrameHeader, matrix: YuvMatrix, alpha: AlphaForm)
        where ends me
    {
        .width  = header.width
        .height = header.height
        .is444  = header.is444
        .order  = not header.isInterlaced() ? .Progressive : header.structure == .TopFieldFirst ? .TopFirst : .BottomFirst
        .matrix = matrix

        let mbRows = cast(u64, header.mbHeight()) * (header.isInterlaced() ? 2 : 1)
        let width  = cast(u64, header.mbWidth()) * 16
        for index in 3_u64
        {
            let columns = index and not header.is444 ? width / 2 : width
            let stride  = spreadStride(columns * #sizeof(u16)) / #sizeof(u16)
            let size    = stride * mbRows * 16
            .strides[index] = stride
            if .planes[index].count != size
            {
                .planes[index].resize(size)
            }
        }

        let count = header.alpha != .None ? .planes[0].count : 0
        .alpha.resize(alpha == .Bytes ? count : 0)
        .deepAlpha.resize(alpha == .Coded ? count : 0)
        .deepAlphaBits = header.alpha == .Bits16 ? 16 : 8
    }

    mtd const depth()->u32 => .is444 ? DeepDepth : ShallowDepth

    // Hands the visible picture over as eight-bit planes, reduced with the rounding every deeper
    // format of this module uses.
    mtd const writePlanar(target: *PlanarFrame)
        where ends target
        where lends target
    {
        target.resize(cast(s32, .width), cast(s32, .height), .is444 ? 0 : 1, fullHeightChroma: not .is444)
        target.studioRange = true
        target.matrix      = .matrix
        target.fieldOrder  = .order
        .writePlane(0, target.luma.toSlice(), target.strideLuma)
        .writePlane(1, target.chromaB.toSlice(), target.strideChroma)
        .writePlane(2, target.chromaR.toSlice(), target.strideChroma)
    }

    // Gives `target`, which holds the colour of this frame, the alpha it was decoded with.
    mtd const writeAlpha(target: *PlanarFrame)
        where ends target.alpha
    {
        let width = cast(u64, .width)
        target.alpha.resize(.alpha.isEmpty() ? 0 : width * cast(u64, .height))
        for row in target.alpha.count / width
        {
            let from = row * .strides[0]
            Slice.copy(target.alpha.toSlice()[row * width until (row + 1) * width], .alpha.toSlice()[from until from + width])
        }
    }

    private mtd const writePlane(index: u64, target: [..] u8, width: u64)
        where lends target
    {
        let source = .planes[index].toSlice()
        let stride = .strides[index]
        let shift  = .depth() - 8
        let rows   = Swag.partsOf(target[until width * .height], width)
        parallel for |source, rows, stride, shift| row in rows.count()
        {
            reduceRow(rows[row], source[row * stride until row * stride + rows[row].count], shift)
        }
    }

    // Copies the visible picture with every bit of its samples, and its alpha if it was decoded as coded.
    mtd const copyDeep(target: *DeepFrame)
        where ends target.alpha
        where ends target.chromaB
        where ends target.chromaR
        where ends target.luma
    {
        let depth    = .depth()
        let hasAlpha = not .deepAlpha.isEmpty()
        target.resize(cast(s32, .width), cast(s32, .height), .is444 ? 0 : 1, not .is444, depth, depth, hasAlpha ? .deepAlphaBits : 0)
        target.studioRange = true
        target.matrix      = .matrix
        target.fieldOrder  = .order
        copyDeepPlane!{u16}(target.luma.toSlice(), target.strideLuma, .planes[0].toSlice(), .strides[0], target.strideLuma, .height)
        copyDeepPlane!{u16}(target.chromaB.toSlice(), target.strideChroma, .planes[1].toSlice(), .strides[1], target.strideChroma, .height)
        copyDeepPlane!{u16}(target.chromaR.toSlice(), target.strideChroma, .planes[2].toSlice(), .strides[2], target.strideChroma, .height)
        if hasAlpha
        {
            copyDeepPlane!{u16}(target.alpha.toSlice(), target.strideLuma, .deepAlpha.toSlice(), .strides[0], target.strideLuma, .height)
        }
    }
}

// Writes one row of samples as bytes, without their `shift` lowest bits, rounded.
func reduceRow(target: [..] u8, source: [..] const u16, shift: u32)
{
    let width    = target.count
    let rounding = cast(u16, 1_u32 << (shift - 1))
    let packed   = Simd.splat(rounding)
    var column   = 0_u64
    while column + 16 <= width
    {
        let first  = cast #bit(Simd.S16x8, (Slice.loadAt!{Simd.U16x8}(source, column) + packed) >> shift)
        let second = cast #bit(Simd.S16x8, (Slice.loadAt!{Simd.U16x8}(source, column + 8) + packed) >> shift)
        Slice.storeAt(target, column, Simd.packUnsigned(first, second))
        column += 16
    }

    while column < width
    {
        target[column] = cast(u8, Math.min((source[column] + rounding) >> shift, 255))
        column         += 1
    }
}
