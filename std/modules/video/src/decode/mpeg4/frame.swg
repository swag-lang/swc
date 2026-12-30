//! Format: MPEG-4 Part 2 (Simple and Advanced Simple Profile) decoder component.
//! Supported: Rectangular 8-bit 4:2:0 video object layers: I, P, B and GMC planes, half- and quarter-sample motion, four motion vectors a macroblock, unrestricted vectors, interlaced pictures, intra AC/DC prediction, data partitioning with reversible codes, and both the H.263 and MPEG quantisers.
//! Not supported: Static sprites, sprite brightness, scalability, reduced resolution, new prediction, complexity estimation, and arbitrary object shapes.
//! Role: This file owns picture storage, edge extension, and planar export.
//
#global namespace Mpeg4
#global internal
#global #[Swag.StrictSafety]

using Core, Core.Errors

// Samples kept around each plane so an unrestricted motion vector still reads inside it.
//
// The format lets a vector point up to sixteen samples outside the picture, and half-sample
// interpolation reads one sample further, so the edge is replicated far enough that motion
// compensation never has to test a coordinate.
const FramePadding = 32_u32

// One decoded picture: 4:2:0 planes with replicated edges.
#[Swag.NoCopy]
struct Frame
{
    luma:          Array!{u8}
    chromaB:       Array!{u8}
    chromaR:       Array!{u8}
    strideLuma:    u64
    strideChroma:  u64
    width:         u32     // Coded luma width, a multiple of sixteen.
    height:        u32
    displayWidth:  u32     // What the layer says is visible.
    displayHeight: u32
    order:         FieldOrder
    inUse:         bool     // The picture is a reference or is waiting for its display turn.
}

impl Frame
{
    // Sizes the planes for one layer geometry, keeping what is already the right size.
    mtd prepare(codedWidth, codedHeight, visibleWidth, visibleHeight: u32)
        where ends .chromaB
        where ends .chromaR
        where ends .luma
    {
        let strideLuma   = spreadStride(cast(u64, (codedWidth + 2 * FramePadding)))
        let strideChroma = spreadStride(cast(u64, (codedWidth / 2 + 2 * FramePadding)))
        let rowsLuma     = cast(u64, (codedHeight + 2 * FramePadding))
        let rowsChroma   = cast(u64, (codedHeight / 2 + 2 * FramePadding))

        if .strideLuma != strideLuma or .luma.count != strideLuma * rowsLuma
        {
            .luma.resize(strideLuma * rowsLuma)
            .chromaB.resize(strideChroma * rowsChroma)
            .chromaR.resize(strideChroma * rowsChroma)
            Slice.fill(.luma.toSlice(), 0_u8)
            Slice.fill(.chromaB.toSlice(), 128_u8)
            Slice.fill(.chromaR.toSlice(), 128_u8)
        }

        .strideLuma    = strideLuma
        .strideChroma  = strideChroma
        .width         = codedWidth
        .height        = codedHeight
        .displayWidth  = visibleWidth
        .displayHeight = visibleHeight
    }

    // The first sample of the picture inside its padded plane.
    mtd const lumaOrigin()->u64   => cast(u64, FramePadding) * .strideLuma + cast(u64, FramePadding)
    mtd const chromaOrigin()->u64 => cast(u64, FramePadding) * .strideChroma + cast(u64, FramePadding)

    // One plane as motion compensation reads it: zero is luminance.
    mtd const reference(plane: u64)->Reference
        where result from .luma or .chromaB or .chromaR
    {
        switch plane
        {
        case 0:  return {samples: .luma.toSlice(), origin: .lumaOrigin(), stride: .strideLuma, width: .width, height: .height}
        case 1:  return {samples: .chromaB.toSlice(), origin: .chromaOrigin(), stride: .strideChroma, width: .width / 2, height: .height / 2}
        default: return {samples: .chromaR.toSlice(), origin: .chromaOrigin(), stride: .strideChroma, width: .width / 2, height: .height / 2}
        }
    }

    // Borrows the padded plane starting at one sample.
    mtd samplesAt(plane: u64, x, y: s32)->[..] u8
        where result from .luma or .chromaB or .chromaR
    {
        if not plane
        {
            let first = .lumaOrigin() + cast(u64, y) * .strideLuma + cast(u64, x)
            return .luma.toSlice()[first until]
        }

        let samples = plane == 1 ? .chromaB.toSlice() : .chromaR.toSlice()
        let first   = .chromaOrigin() + cast(u64, y) * .strideChroma + cast(u64, x)
        return samples[first until]
    }

    // Replicates the border of every plane into the padding.
    //
    // Motion compensation reads through the padding rather than clamping each coordinate, so the
    // padding has to hold what a clamp would have produced.
    mtd extendEdges()
    {
        extendPlane(.luma.toSlice(), .strideLuma, .width, .height)
        extendPlane(.chromaB.toSlice(), .strideChroma, .width / 2, .height / 2)
        extendPlane(.chromaR.toSlice(), .strideChroma, .width / 2, .height / 2)
    }

    private func extendPlane(plane: [..] u8, stride: u64, width, height: u32)
    {
        let pad    = cast(u64, FramePadding)
        let origin = pad * stride + pad

        // Left and right of every row.
        for y in cast(u64, height)
        {
            let first = origin + y * stride
            let end   = first + cast(u64, width)
            Slice.fill(plane[first - pad until first], plane[first])
            Slice.fill(plane[end until end + pad], plane[end - 1])
        }

        // Whole rows above and below, which now include the corners.
        let top    = origin - pad
        let bottom = top + (cast(u64, height) - 1) * stride
        let first  = plane[top until top + stride]
        let last   = plane[bottom until bottom + stride]
        for y in 1_u64 until pad + 1
        {
            let above = top - y * stride
            let below = bottom + y * stride
            Slice.copy(plane[above until above + stride], first)
            Slice.copy(plane[below until below + stride], last)
        }
    }

    // Hands the visible picture over as three tightly packed planes.
    mtd const writePlanar(target: *PlanarFrame)
        where ends target
    {
        let width        = cast(s32, .displayWidth)
        let height       = cast(s32, .displayHeight)
        let chromaWidth  = cast(u64, ((width + 1) / 2))
        let chromaHeight = cast(u64, ((height + 1) / 2))

        target.resize(width, height)
        target.studioRange = true
        target.matrix      = .Bt601
        target.color       = {range: .Limited}
        target.fieldOrder  = .order

        copyVisiblePlane(target.luma.toSlice(), .luma.toSlice(), .lumaOrigin(), .strideLuma, cast(u64, width), cast(u64, height))
        copyVisiblePlane(target.chromaB.toSlice(), .chromaB.toSlice(), .chromaOrigin(), .strideChroma, chromaWidth, chromaHeight)
        copyVisiblePlane(target.chromaR.toSlice(), .chromaR.toSlice(), .chromaOrigin(), .strideChroma, chromaWidth, chromaHeight)
    }

    private func copyVisiblePlane(target: [..] u8, source: [..] const u8, origin, stride, width, height: u64)
    {
        for y in height
        {
            let output = y * width
            let input  = origin + y * stride
            Slice.copy(target[output until output + width], source[input until input + width])
        }
    }
}
