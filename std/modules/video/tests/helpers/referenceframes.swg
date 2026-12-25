#global internal

using Core, Pixel

// Samples centered chroma with integer area weights, independently of the renderer's floats.
// Clamping repeats the plane's edge samples. A sample of a smaller plane covers two pixels, so the
// last one of an odd size goes past the picture.
func videoReferenceChroma(plane: [*] const u8, stride: u64, planeWidth, planeHeight, width, height, x, y: s32)->u8
{
    let spanX = planeWidth < width ? planeWidth * 2 : width
    let spanY = planeHeight < height ? planeHeight * 2 : height
    let dx    = cast(s64, spanX) * 2
    let dy    = cast(s64, spanY) * 2
    let px    = Math.clamp((cast(s64, x) * 2 + 1) * planeWidth - spanX, 0, (planeWidth - 1) * dx)
    let py    = Math.clamp((cast(s64, y) * 2 + 1) * planeHeight - spanY, 0, (planeHeight - 1) * dy)
    let x0    = px / dx
    let y0    = py / dy
    let x1    = Math.min(x0 + 1, cast(s64, planeWidth - 1))
    let y1    = Math.min(y0 + 1, cast(s64, planeHeight - 1))
    let wx    = px % dx
    let wy    = py % dy

    let a   = cast(s64, plane[cast(u64, y0) * stride + cast(u64, x0)])
    let b   = cast(s64, plane[cast(u64, y0) * stride + cast(u64, x1)])
    let c   = cast(s64, plane[cast(u64, y1) * stride + cast(u64, x0)])
    let d   = cast(s64, plane[cast(u64, y1) * stride + cast(u64, x1)])
    let sum = (a * (dx - wx) + b * wx) * (dy - wy) +
              (c * (dx - wx) + d * wx) * wy
    let divisor = dx * dy
    return cast(u8, (sum + divisor / 2) / divisor)
}

// Converts one frame of a raw planar reference dump with the exact arithmetic the module's
// decoders use, so a correct H.264 decode matches it byte for byte.
//
// `chromaShift` is how far a pixel coordinate shifts right to reach the chroma planes: one for a
// 4:2:0 dump, none for a 4:4:4 one. A 4:2:2 dump shifts only X.
func videoReferenceFrame(bytes: [..] const u8, index: u64, width, height: s32, chromaShift = 1_s32, chromaFullHeight = false)->Image
{
    let round        = cast(u64, ((1_s32 << chromaShift) - 1))
    let lumaSize     = cast(u64, width) * cast(u64, height)
    let chromaWidth  = (cast(u64, width) + round) >> chromaShift
    let chromaHeight = chromaFullHeight ? cast(u64, height) : (cast(u64, height) + round) >> chromaShift
    let chromaSize   = chromaWidth * chromaHeight
    let frameSize    = lumaSize + chromaSize * 2
    let base         = index * frameSize
    Swag.require(base + frameSize <= bytes.count)

    var result: #returntype = Image.create(width, height, .RGB8)
    for y in height
    {
        let destinationRow = cast(u64, (height - y - 1)) * cast(u64, result.rowStride)
        for x in width
        {
            let luma        = cast(s32, bytes[base + cast(u64, y) * cast(u64, width) + cast(u64, x)])
            let cb          = videoReferenceChroma(bytes.buffer + base + lumaSize, chromaWidth, cast(s32, chromaWidth), cast(s32, chromaHeight), width, height, x, y)
            let cr          = videoReferenceChroma(bytes.buffer + base + lumaSize + chromaSize, chromaWidth, cast(s32, chromaWidth), cast(s32, chromaHeight), width, height, x, y)
            let d           = cast(s32, cb) - 128
            let e           = cast(s32, cr) - 128
            let c           = Math.max(luma - 16, 0)
            let destination = result.pixels.storage() + destinationRow + cast(u64, x) * 3
            destination[0] = cast(u8, Math.clamp((298 * c + 409 * e + 128) >> 8, 0, 255))
            destination[1] = cast(u8, Math.clamp((298 * c - 100 * d - 208 * e + 128) >> 8, 0, 255))
            destination[2] = cast(u8, Math.clamp((298 * c + 516 * d + 128) >> 8, 0, 255))
        }
    }

    return result
}

// Compares a decoded frame against the reference, reporting the number of differing bytes.
func videoAssertReferenceFrame(frame: Image, reference: [..] const u8, index: u64, width, height: s32, chromaShift = 1_s32)
{
    Swag.require(frame.width == width and frame.height == height and frame.pixelFormat == .RGB8)
    let expected   = videoReferenceFrame(reference, index, width, height, chromaShift)
    var mismatches = 0_u64
    for position in frame.pixels.count where frame.pixels.storage()[position] != expected.pixels.storage()[position]
    {
        mismatches += 1
    }

    if mismatches > 0
    {
        Swag.print("frame ", index, ": ", mismatches, " of ", frame.pixels.count, " bytes differ\n")
    }

    Swag.require(mismatches == 0)
}

// Decodes a whole stream in order and demands byte-exact frames.
//
// `container` carries no leading dot: it names the file beside `name.yuv` the stream is read from,
// so one reference dump serves every container the same access units were muxed into.
func videoAssertReferenceStream(name: string, width, height: s32, frameCount: u64, container = "mp4", chromaShift = 1_s32, workers = 16_u32)
{
    let savedWorkers = Swag.workerCount()
    defer Swag.setWorkerCount(savedWorkers)
    Swag.setWorkerCount(workers)

    var reader = expect Reader.open(videoFixturePath(Format.toString("%.%", name, container).toString()))
    Swag.require(reader.width() == width and reader.height() == height)

    let reference = expect File.readAllBytes(videoFixturePath(Format.toString("%.yuv", name).toString()).toString())
    var frame: Image
    for index in frameCount
    {
        expect reader.decodeFrameInto(ref frame, index)
        videoAssertReferenceFrame(frame, reference.toSlice(), index, width, height, chromaShift)
    }

    // A progressive container only knows its length once the stream has been walked, so the count
    // is demanded here rather than at open.
    Swag.require(reader.frameCount() == frameCount)
}
