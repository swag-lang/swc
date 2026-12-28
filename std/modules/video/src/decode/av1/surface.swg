//! Format: AV1 decoded surface.
//! Role: Describes a picture to show at its own chroma sampling and depth, and exports it as 8-bit planar YUV.
//
#global namespace Av1
#global internal

using Core, Core.Math, Pixel

// Borrows the planes of the decoder, one byte per sample at eight bits and two above. Strides count samples.
struct Surface
{
    planes:     [3] maybe [*] const u8
    strides:    [3] u32
    planeCount: u32
    width:      u32
    height:     u32
    bitDepth:   u32
    shiftX:     u32     // Chroma has half the samples of luma along an axis whose shift is one.
    shiftY:     u32
    matrix:     u32     // The code of H.273.
    fullRange:  bool
    color:      FrameColor
}

impl Surface
{
    mtd const planeWidth(plane: u32)->u32  => plane ? (.width + .shiftX) >> .shiftX : .width
    mtd const planeHeight(plane: u32)->u32 => plane ? (.height + .shiftY) >> .shiftY : .height

    // Describes the picture as planar YUV. `converted` holds the planes when they need a conversion.
    //
    // The view borrows the decoder or `converted`.
    mtd const view(converted: *PlanarFrame)->YuvPlanarView
        where result from me or converted
    {
        if .bitDepth != 8 or .planeCount == 1
        {
            .copyTo(converted)
            return converted.view()
        }

        let width        = cast(s32, .width)
        let height       = cast(s32, .height)
        let chromaWidth  = cast(s32, .planeWidth(1))
        let chromaHeight = cast(s32, .planeHeight(1))
        return {
            luma: planeSamples(Swag.makeSlice(unwrap .planes[0], .strides[0] * .height), .strides[0], width, height),
            chromaB: planeSamples(Swag.makeSlice(unwrap .planes[1], .strides[1] * .planeHeight(1)), .strides[1], chromaWidth, chromaHeight),
            chromaR: planeSamples(Swag.makeSlice(unwrap .planes[2], .strides[1] * .planeHeight(2)), .strides[1], chromaWidth, chromaHeight),
            lumaStride: .strides[0],
            chromaStride: .strides[1],
            width,
            height,
            chromaShift: cast(s32, .shiftX),
            studioRange: not .fullRange,
            fullHeightChroma: .shiftX > .shiftY}
    }

    // Copies the picture as planar YUV. Deeper samples are rounded to eight bits.
    mtd const copyTo(target: *PlanarFrame)
    {
        target.resize(cast(s32, .width), cast(s32, .height), cast(s32, .shiftX), .shiftX > .shiftY)
        target.studioRange = not .fullRange
        if .bitDepth == 8
        {
            .convertPlanes!{u8}(target)
        }
        else
        {
            .convertPlanes!{u16}(target)
        }
    }

    // Copies the picture with every bit of its samples.
    mtd const copyDeep(target: *DeepFrame)
        where ends target.alpha
        where ends target.chromaB
        where ends target.chromaR
        where ends target.luma
    {
        target.resize(cast(s32, .width), cast(s32, .height), cast(s32, .shiftX), .shiftX > .shiftY, .bitDepth, .bitDepth)
        target.studioRange = not .fullRange
        if .bitDepth == 8
        {
            .copyDeepPlanes!{u8}(target)
        }
        else
        {
            .copyDeepPlanes!{u16}(target)
        }
    }

    private mtd const copyDeepPlanes!{T}(target: *DeepFrame)
    {
        copyDeepPlane!{T}(target.luma.toSlice(), target.strideLuma, Swag.makeSlice(cast([*] const T, unwrap .planes[0]), .strides[0] * .height), .strides[0], .width, .height)
        if .planeCount == 1
        {
            target.clearChroma()
            return
        }

        copyDeepPlane!{T}(target.chromaB.toSlice(), target.strideChroma, Swag.makeSlice(cast([*] const T, unwrap .planes[1]), .strides[1] * .planeHeight(1)), .strides[1], .planeWidth(1), .planeHeight(1))
        copyDeepPlane!{T}(target.chromaR.toSlice(), target.strideChroma, Swag.makeSlice(cast([*] const T, unwrap .planes[2]), .strides[2] * .planeHeight(2)), .strides[2], .planeWidth(2), .planeHeight(2))
    }

    private mtd const convertPlanes!{T}(target: *PlanarFrame)
    {
        let shift = .bitDepth - 8
        convertPlane!{T}(target.luma.storage(), target.strideLuma, cast([*] const T, unwrap .planes[0]), .strides[0], .width, .height, shift)
        if .planeCount == 1
        {
            target.chromaB.fill(128)
            target.chromaR.fill(128)
            return
        }

        convertPlane!{T}(target.chromaB.storage(), target.strideChroma, cast([*] const T, unwrap .planes[1]), .strides[1], .planeWidth(1), .planeHeight(1), shift)
        convertPlane!{T}(target.chromaR.storage(), target.strideChroma, cast([*] const T, unwrap .planes[2]), .strides[2], .planeWidth(2), .planeHeight(2), shift)
    }
}

private func convertPlane!{T}(destination: [*] u8, destinationStride: u32, source: [*] const T, sourceStride, width, height, shift: u32)
{
    for row in cast(u64, height)
    {
        let output = destination + row * destinationStride
        let input  = source + row * sourceStride
        #static if T == u8
        {
            Memory.copy(output, input, width)
        }
        else
        {
            let rounding = (1_u32 << shift) >> 1
            let half     = Simd.splat(cast(u16, rounding))
            var column: u32
            while column + 16 <= width
            {
                let low  = cast #bit(Simd.S16x8, (Simd.load(input + column) + half) >> shift)
                let high = cast #bit(Simd.S16x8, (Simd.load(input + column + 8) + half) >> shift)
                Simd.store(output + column, Simd.packUnsigned(low, high))
                column += 16
            }

            while column < width
            {
                output[column] = cast(u8, min((input[column] + rounding) >> shift, 255_u32))
                column         += 1
            }
        }
    }
}
