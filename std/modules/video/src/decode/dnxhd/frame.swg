#global #[Swag.StrictSafety]
//! Format: Avid DNxHD and DNxHR (VC-3, SMPTE ST 2019-1) decoder component.
//! Supported: 4:2:0, 4:2:2 and 4:4:4 planes and RGB at the depth they are decoded with, and planar export at that depth or in eight bits.
//! Role: This file owns picture storage, the inverse transform, and the conversion to what a reader returns.
//
#global namespace Dnxhd
#global internal

using Core, Core.Math, Pixel

// One decoded frame, in whole macroblocks. Fields write every second row of it.
#[Swag.NoCopy]
struct Frame
{
    planes:   [3] Array!{u16}     // Luma, blue-difference and red-difference chroma, or red, green and blue.
    strides:  [3] u64             // In samples.
    width:    u32
    height:   u32
    shiftX:   u32
    shiftY:   u32
    depth:    u32
    isRgb:    bool
    isStudio: bool     // Samples use the levels of studio pictures.
    matrix:   YuvMatrix
    order:    FieldOrder
}

impl Frame
{
    // Sizes the planes for one frame, keeping what is already the right size.
    mtd prepare(header: *const FrameHeader, matrix: YuvMatrix, usesLuma: bool)
        where ends me
    {
        .width  = header.width
        .height = header.height
        .shiftX = header.shiftX
        .shiftY = header.shiftY
        .depth  = header.depth
        .isRgb  = header.isRgb
        .order  = not header.profile.isField ? .Progressive : header.isSecond ? .BottomFirst : .TopFirst

        // The conversion of formula 9.2 keeps the levels of the luma it starts from.
        .isStudio = not header.isRgb or usesLuma
        .matrix   = matrix

        let rows  = cast(u64, header.mbRows) * (header.profile.isField ? 32 : 16)
        let width = cast(u64, header.mbWidth) * 16
        for index in 3_u64
        {
            let columns = index ? width >> .shiftX : width
            let stride  = spreadStride(columns * #sizeof(u16)) / #sizeof(u16)
            let size    = stride * (index ? rows >> .shiftY : rows)
            .strides[index] = stride
            if .planes[index].count != size
            {
                .planes[index].resize(size)
            }
        }
    }

    // Hands the visible picture over as eight-bit planes, reduced with the rounding every deeper
    // format of this module uses.
    mtd const writePlanar(target: *PlanarFrame)
        where ends target
        where lends target
    {
        target.resize(cast(s32, .width), cast(s32, .height), cast(s32, .shiftX), fullHeightChroma: .shiftX and not .shiftY)
        target.studioRange = .isStudio
        target.matrix      = .matrix
        target.fieldOrder  = .order

        // Planes of RGB hold green, blue and red.
        let green = .isRgb ? 1_u64 : 0_u64
        .writePlane(green, target.luma.toSlice(), target.strideLuma, .height)
        .writePlane(green + 1, target.chromaB.toSlice(), target.strideChroma, (.height + .shiftY) >> .shiftY)
        .writePlane(.isRgb ? 0 : 2, target.chromaR.toSlice(), target.strideChroma, (.height + .shiftY) >> .shiftY)
    }

    // Copies the visible picture with every bit of its samples.
    mtd const copyDeep(target: *DeepFrame)
        where ends target.alpha
        where ends target.chromaB
        where ends target.chromaR
        where ends target.luma
    {
        target.resize(cast(s32, .width), cast(s32, .height), cast(s32, .shiftX), .shiftX and not .shiftY, .depth, .depth)
        target.studioRange = .isStudio
        target.matrix      = .matrix
        target.fieldOrder  = .order

        // Planes of RGB hold green, blue and red.
        let green = .isRgb ? 1_u64 : 0_u64
        let blue  = green + 1
        let red   = .isRgb ? 0_u64 : 2_u64
        let rows  = cast(u64, target.chromaHeight())
        copyDeepPlane!{u16}(target.luma.toSlice(), target.strideLuma, .planes[green].toSlice(), .strides[green], target.strideLuma, .height)
        copyDeepPlane!{u16}(target.chromaB.toSlice(), target.strideChroma, .planes[blue].toSlice(), .strides[blue], target.strideChroma, rows)
        copyDeepPlane!{u16}(target.chromaR.toSlice(), target.strideChroma, .planes[red].toSlice(), .strides[red], target.strideChroma, rows)
    }

    // Returns the colours the frame declares. `header` is the one it was decoded with.
    mtd const color(header: *const FrameHeader)->FrameColor
    {
        let matrix = .isRgb ? 0_u8 : not header.statesMatrix ? 2_u8 : .matrix == .Bt2020 ? 9_u8 : 1_u8
        return {range: .isStudio ? .Limited : .Full,
                primaries: not header.statesMatrix ? 2 : header.isWideGamut ? 9 : 1,
                matrix: matrix}
    }

    private mtd const writePlane(index: u64, target: [..] u8, width: u64, height: u32)
    {
        let source = .planes[index].toSlice()
        let stride = .strides[index]
        let shift  = .depth - 8
        let rows   = Swag.partsOf(target[until width * height], width)
        parallel for |source, rows, stride, shift| row in rows.count()
        {
            let output = rows[row]
            if shift
            {
                ProRes.reduceRow(output, source[row * stride until row * stride + output.count], shift)
            }
            else
            {
                for column in output.count
                {
                    output[column] = cast(u8, source[row * stride + column])
                }
            }
        }
    }
}

// Writes the samples of `block`, whose rows and columns are exchanged. `stride` counts samples.
//
// The standard states the transform and not its precision. The first pass keeps the fractional bits
// that sixteen-bit lanes hold for the range of the coefficients: `shift` is the rest of the scale.
func writeBlock(block: [..] const s16, target: [..] u16, stride: u64, isDeep: bool, depth: u32)
{
    var rows: [8] Simd.S16x8
    for index in 8_u64
    {
        rows[index] = Slice.loadAt!{Simd.S16x8}(block, index * 8)
    }

    // Both passes scale by 2 to the power of 31 for coefficients of the depth of the samples. Those
    // of a deep identifier always have the range of ten bits.
    let rowShift    = isDeep ? 12_u32 : 11_u32
    let columnShift = 31 - rowShift - (isDeep ? depth - 10 : 0)
    ProRes.transformColumns!{false}(ref rows, 1_s32 << (rowShift - 1), rowShift)
    #[Swag.Trusted("Eight vectors of signed and of unsigned lanes have the same bytes, and any bytes make both")]
    {
        Simd.transpose8x8(cast(*[8] Simd.U16x8, cast(*void, ref rows)))
    }

    // Samples are centred on zero. The middle level goes into the constant term, with the rounding.
    let center   = 1_s32 << (depth - 1)
    let rounding = 1_s32 << (columnShift - 1)
    ProRes.transformColumns!{false}(ref rows, rounding, columnShift)
    let offset  = Simd.splat(cast(s16, center))
    let lowest  = Simd.splat(cast(s16, -center))
    let highest = Simd.splat(cast(s16, center - 1))
    for index in 8_u64
    {
        let samples = Math.min(Math.max(rows[index], lowest), highest) + offset
        Slice.storeAt(target, index * stride, cast #bit(Simd.U16x8, samples))
    }
}
