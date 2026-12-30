#global private
#global #[Swag.StrictSafety]

using Core

const Unwritten = 0xD5_u8

func sampleAt(x, y: u64, base: u8)->u8 => base + cast(u8, x + 7 * y)

func fillCodedPlane(plane: [..] u8, origin, stride, width, height: u64, base: u8)
{
    Slice.fill(plane, Unwritten)
    for y in height
    {
        for x in width
        {
            plane[origin + y * stride + x] = sampleAt(x, y, base)
        }
    }
}

func requirePaddedPlane(plane: [..] const u8, stride, width, height: u64, base: u8)
{
    let pad = cast(u64, Mpeg4.FramePadding)
    for row in height + 2 * pad
    {
        let y = cast(u64, Math.clamp(cast(s64, row) - cast(s64, pad), 0, cast(s64, height) - 1))
        for column in stride
        {
            var expected = Unwritten
            if column < width + 2 * pad
            {
                let x = cast(u64, Math.clamp(cast(s64, column) - cast(s64, pad), 0, cast(s64, width) - 1))
                expected = sampleAt(x, y, base)
            }

            Swag.require(plane[row * stride + column] == expected)
        }
    }
}

func requireVisiblePlane(plane: [..] const u8, width, height: u64, base: u8)
{
    Swag.require(plane.count == width * height)
    for y in height
    {
        for x in width
        {
            Swag.require(plane[y * width + x] == sampleAt(x, y, base))
        }
    }
}

// A new visible size keeps the coded samples. Padding copies the corners, while export
// writes just the visible rows, with the chroma sizes rounded up for an odd crop.
#test
{
    var frame: Mpeg4.Frame
    frame.prepare(16, 16, 16, 16)
    Swag.require(frame.luma[0] == 0 and frame.chromaB[0] == 128 and frame.chromaR[0] == 128)
    fillCodedPlane(frame.luma.toSlice(), frame.lumaOrigin(), frame.strideLuma, 16, 16, 41)
    fillCodedPlane(frame.chromaB.toSlice(), frame.chromaOrigin(), frame.strideChroma, 8, 8, 91)
    fillCodedPlane(frame.chromaR.toSlice(), frame.chromaOrigin(), frame.strideChroma, 8, 8, 151)

    frame.prepare(16, 16, 13, 11)
    frame.order = .TopFirst
    frame.extendEdges()
    requirePaddedPlane(frame.luma.toSlice(), frame.strideLuma, 16, 16, 41)
    requirePaddedPlane(frame.chromaB.toSlice(), frame.strideChroma, 8, 8, 91)
    requirePaddedPlane(frame.chromaR.toSlice(), frame.strideChroma, 8, 8, 151)

    var picture: PlanarFrame
    frame.writePlanar(ref picture)
    Swag.require(picture.width == 13 and picture.height == 11 and picture.fieldOrder == .TopFirst)
    Swag.require(picture.studioRange and picture.matrix == .Bt601 and picture.color.range == .Limited)
    requireVisiblePlane(picture.luma.toSlice(), 13, 11, 41)
    requireVisiblePlane(picture.chromaB.toSlice(), 7, 6, 91)
    requireVisiblePlane(picture.chromaR.toSlice(), 7, 6, 151)
}
