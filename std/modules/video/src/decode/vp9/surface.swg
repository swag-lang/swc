#global #[Swag.StrictSafety]
//! Format: VP9 decoded surface.
//! Role: Stores the planes of a picture at its own chroma sampling and depth, and exports them as 8-bit planar YUV.
//
#global namespace Vp9
#global internal

using Core, Core.Math, Pixel

// How a picture samples its colors. It stays in force from one intra picture to the next.
struct SurfaceFormat
{
    bitDepth:    u32       = 8
    shiftX:      u32       = 1     // Chroma has half the samples of luma along an axis whose shift is one.
    shiftY:      u32       = 1
    matrix:      YuvMatrix = .Bt601
    studioRange: bool      = true
    namesMatrix: bool      = false     // Whether the pictures name their matrix or leave it to the container.
    matrixCode:  u8        = 2         // The one they name, as a code of H.273.
}

impl SurfaceFormat
{
    // Whether pictures of both formats can predict from each other.
    mtd const sharesSamples(other: SurfaceFormat)->bool
    {
        return .bitDepth == other.bitDepth and .shiftX == other.shiftX and .shiftY == other.shiftY
    }
}

// Samples take one byte at eight bits and two above. Strides count samples.
struct Surface
{
    luma:         Array!{u8}
    chromaB:      Array!{u8}
    chromaR:      Array!{u8}
    strideLuma:   u32
    strideChroma: u32
    width:        s32
    height:       s32
    format:       SurfaceFormat
}

impl Surface
{
    mtd const chromaWidth()->s32  => (.width + cast(s32, .format.shiftX)) >> .format.shiftX
    mtd const chromaHeight()->s32 => (.height + cast(s32, .format.shiftY)) >> .format.shiftY

    // Resizes the planes to tightly packed rows, keeping the storage it can.
    mtd resize(width, height: s32, format = SurfaceFormat{})
        where ends .chromaB
        where ends .chromaR
        where ends .luma
    {
        .width        = width
        .height       = height
        .format       = format
        .strideLuma   = cast(u32, width)
        .strideChroma = cast(u32, .chromaWidth())

        let sampleSize = format.bitDepth > 8 ? 2_u64 : 1_u64
        let chromaSize = sampleSize * .strideChroma * cast(u64, .chromaHeight())
        .luma.resize(sampleSize * .strideLuma * cast(u64, height))
        .chromaB.resize(chromaSize)
        .chromaR.resize(chromaSize)
    }

    // Planar YUV carries eight bits per sample and has no layout with chroma halved on its height alone.
    private mtd const isPlanar()->bool => .format.bitDepth == 8 and (.format.shiftX != 0 or .format.shiftY == 0)

    // Describes the picture as planar YUV. `converted` holds the planes when they need a conversion.
    //
    // The view borrows this surface or `converted`.
    mtd const view(converted: *PlanarFrame)->YuvPlanarView
        where result from me or converted
        where ends converted
        where converted apart from me
    {
        if not .isPlanar()
        {
            .copyTo(converted)
            return converted.view()
        }

        return .planes()
    }

    // Describes the planes of a picture that needs no conversion. The view borrows this surface alone.
    private mtd const planes()->YuvPlanarView
        where result from me
    {
        return {
            luma: .luma.toSlice(),
            chromaB: .chromaB.toSlice(),
            chromaR: .chromaR.toSlice(),
            lumaStride: .strideLuma,
            chromaStride: .strideChroma,
            width: .width,
            height: .height,
            chromaShift: cast(s32, .format.shiftX),
            matrix: .format.matrix,
            studioRange: .format.studioRange,
            fullHeightChroma: .format.shiftX > .format.shiftY}
    }

    // Copies the picture as planar YUV. Deeper samples are rounded to eight bits, and 4:4:0 chroma is
    // interpolated to 4:4:4.
    mtd const copyTo(target: *PlanarFrame)
        where ends target
        where target apart from me
    {
        if .isPlanar()
        {
            let source = .planes()
            target.copyView(ref source)
            return
        }

        target.resize(.width, .height, cast(s32, .format.shiftX), .format.shiftX > .format.shiftY)
        target.matrix      = .format.matrix
        target.studioRange = .format.studioRange
        if .format.bitDepth == 8
        {
            .convertPlanes!{u8}(target)
        }
        else
        {
            .convertPlanes!{u16}(target)
        }
    }

    // Returns the colors the pictures declare. The rest is left to the container.
    mtd const color()->FrameColor => {range: .format.studioRange ? .Limited : .Full, matrix: .format.matrixCode}

    // Copies the picture with every bit of its samples. 4:4:0 chroma is interpolated to 4:4:4.
    mtd const copyDeep(target: *DeepFrame)
        where ends target.alpha
        where ends target.chromaB
        where ends target.chromaR
        where ends target.luma
    {
        target.resize(.width, .height, cast(s32, .format.shiftX), .format.shiftX > .format.shiftY, .format.bitDepth, .format.bitDepth)
        target.studioRange = .format.studioRange
        if .format.bitDepth == 8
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
        copyDeepPlane!{T}(target.luma.toSlice(), target.strideLuma, samplesOf!{T}(.luma.toSlice())[until .strideLuma * cast(u64, .height)], .strideLuma, cast(u64, .width), cast(u64, .height))
        let width  = cast(u32, .chromaWidth())
        let height = cast(u32, .chromaHeight())
        for chroma in 2_u32
        {
            let output = chroma ? target.chromaR.toSlice() : target.chromaB.toSlice()
            let source = samplesOf!{T}(chroma ? .chromaR.toSlice() : .chromaB.toSlice())
            if .format.shiftY > .format.shiftX
            {
                expandPlane!{u16, T}(output, target.strideChroma, source, .strideChroma, width, cast(u32, .height), height, 0)
            }
            else
            {
                copyDeepPlane!{T}(output[until target.strideChroma * height], target.strideChroma, source[until .strideChroma * height], .strideChroma, width, height)
            }
        }
    }

    private mtd const convertPlanes!{T}(target: *PlanarFrame)
    {
        let shift    = .format.bitDepth - 8
        let width    = cast(u32, .chromaWidth())
        let height   = cast(u32, .chromaHeight())
        let expanded = .format.shiftY > .format.shiftX
        convertPlane!{T}(target.luma.toSlice(), target.strideLuma, samplesOf!{T}(.luma.toSlice()), .strideLuma, cast(u32, .width), cast(u32, .height), shift)
        for chroma in 2_u32
        {
            let output = chroma ? target.chromaR.toSlice() : target.chromaB.toSlice()
            let source = samplesOf!{T}(chroma ? .chromaR.toSlice() : .chromaB.toSlice())
            if expanded
            {
                expandPlane!{u8, T}(output, target.strideChroma, source, .strideChroma, width, cast(u32, .height), height, shift)
            }
            else
            {
                convertPlane!{T}(output, target.strideChroma, source, .strideChroma, width, height, shift)
            }
        }
    }
}

private func convertPlane!{T}(destination: [..] u8, destinationStride: u32, source: [..] const T, sourceStride, width, height, shift: u32)
{
    let rounding = (1_u32 << shift) >> 1
    for row in cast(u64, height)
    {
        let output = destination[row * destinationStride until destination.count]
        let input  = source[row * sourceStride until source.count]
        var column: u32
        #static if T == u16
        {
            let half = Simd.splat(cast(u16, rounding))
            while column + 16 <= width
            {
                let low  = cast #bit(Simd.S16x8, (Slice.loadAt!{Simd.U16x8}(input, column) + half) >> shift)
                let high = cast #bit(Simd.S16x8, (Slice.loadAt!{Simd.U16x8}(input, column + 8) + half) >> shift)
                Slice.storeAt(output, column, Simd.packUnsigned(low, high))
                column += 16
            }
        }

        while column < width
        {
            output[column] = cast(u8, min((input[column] + rounding) >> shift, 255_u32))
            column         += 1
        }
    }
}

// Doubles the rows of a plane. Every row lies a quarter of the source spacing from its nearest source row.
private func expandPlane!{Out, T}(destination: [..] Out, destinationStride: u32, source: [..] const T, sourceStride, width, height, sourceHeight, shift: u32)
{
    let rounding = 2_u32 << shift
    for row in height
    {
        let nearest  = row / 2
        let adjacent = row & 1 ? min(nearest + 1, sourceHeight - 1) : (nearest ? nearest - 1 : 0_u32)
        let output   = destination[cast(u64, row) * destinationStride until destination.count]
        let near     = source[cast(u64, nearest) * sourceStride until source.count]
        let far      = source[cast(u64, adjacent) * sourceStride until source.count]
        for column in width
        {
            let sum = 3 * cast(u32, near[column]) + far[column] + rounding
            output[column] = cast(Out, min(sum >> (shift + 2), Out == u8 ? 255_u32 : 65535))
        }
    }
}
