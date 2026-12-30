#global #[Swag.StrictSafety]

#global private

using Swag, Core, Core.Errors, Pixel

const SequenceName   = "avif-libaom-sequence.avifs"
const SequenceWidth  = 66_s32
const SequenceHeight = 42_s32

func sequenceBytes(name: string)->Array!{u8}
{
    Avif.registerImageDecoder()
    return expect File.readAllBytes(videoFixturePath(name))
}

// Finds the payload of the first box named `kind` after `start`.
func payloadOf(bytes: [..] const u8, kind: string, start = 0_u64)->u64
{
    let offset = Slice.findSubslice(bytes[start to], kind)
    Swag.require(offset != U64.Max)
    return start + offset + 4
}

// Checks one picture of the sequence against the one libavif gives.
func checkFrame(image: *const Image, reference: *const Image, index: s32)
{
    Swag.require(image.width == SequenceWidth and image.height == SequenceHeight and image.pixelFormat == .RGBA8)
    for row in image.height
    {
        let line     = cast(u64, image.height - 1 - row) * cast(u64, image.rowStride)
        let expected = cast(u64, reference.height - 1 - index * SequenceHeight - row) * cast(u64, reference.rowStride)
        for column in cast(u64, image.rowStride)
        {
            Swag.require(Math.abs(cast(s32, image.pixels[line + column]) - reference.pixels[expected + column]) <= 1)
        }
    }
}

// The colors and the opacity are two tracks. The pictures play in order and from any of them.
#test
{
    let bytes     = sequenceBytes(SequenceName)
    var reader    = expect ImageReader.decode("renamed.avif", bytes.toSlice())
    let reference = expect Image.load(videoFixturePath("avif-libaom-sequence.png"))
    let info      = ref reader.info
    const Durations = [0.1_f64, 0.04, 0.25, 0.1, 0.03]
    Swag.require(info.frames.count == 5 and not info.loopCount and not info.isAnimationDropped)
    Swag.require(info.canvasWidth == SequenceWidth and info.canvasHeight == SequenceHeight)
    for duration, index in Durations
    {
        let frame = ref info.frames[index]
        Swag.require(frame.kind == .Animation and frame.pixelFormat == .RGBA8)
        Swag.require(Math.abs(frame.durationSeconds - duration) < 0.0001)
    }

    for index in [0_u32, 1, 2, 3, 4, 2, 3, 0, 4]
    {
        let image = expect reader.read(index)
        checkFrame(ref image, ref reference, cast(s32, index))
    }

    // The still of the file is its first picture too.
    let still = expect Image.decode(SequenceName, bytes.toSlice())
    Swag.require(still.width == SequenceWidth and still.height == SequenceHeight and still.pixelFormat == .RGBA8)

    // Past the limit of pictures, only the still is left.
    let limited = expect ImageReader.decode(SequenceName, bytes.toSlice(), DecodeOptions{maxFrames: 4})
    Swag.require(limited.info.frames.count == 1 and limited.info.isAnimationDropped)
}

// A file without a still shows its first picture, and one without a movie its still.
#test
{
    var bytes     = sequenceBytes(SequenceName)
    let reference = expect Image.load(videoFixturePath("avif-libaom-sequence.png"))
    let movie     = payloadOf(bytes.toSlice(), "moov") - 4
    let meta      = payloadOf(bytes.toSlice(), "meta") - 4
    bytes[movie] = 'x'
    let still = expect ImageReader.decode(SequenceName, bytes.toSlice())
    Swag.require(still.info.frames.count == 1 and still.info.frames[0].kind == .Still)

    bytes[movie] = 'm'
    bytes[meta]  = 'x'
    let first = expect Image.decode(SequenceName, bytes.toSlice())
    checkFrame(ref first, ref reference, 0)

    // A damaged track leaves the still, and nothing when there is none.
    let sizes = payloadOf(bytes.toSlice(), "stsz")
    bytes[sizes + 8] = 0xFF
    requireError(try ImageReader.decode(SequenceName, bytes.toSlice()))
    bytes[meta] = 'm'
    let kept = expect ImageReader.decode(SequenceName, bytes.toSlice())
    Swag.require(kept.info.frames.count == 1 and kept.info.isAnimationDropped)
}

// A main brand of `avif` asks for the still beside the track.
#test
{
    var bytes = sequenceBytes(SequenceName)
    let brand = payloadOf(bytes.toSlice(), "ftyp")
    Swag.require(bytes[brand + 3] == 's')
    bytes[brand + 3] = 'f'
    let reader = expect ImageReader.decode(SequenceName, bytes.toSlice())
    Swag.require(reader.info.frames.count == 1 and not reader.info.isAnimationDropped)
}

// Opacity of limited range covers every level. The ramp goes from the lowest one to the highest.
#test
{
    let bytes  = sequenceBytes("avif-libaom-sequence-studio-alpha.avif")
    var reader = expect ImageReader.decode("ramp.avif", bytes.toSlice())
    let image  = expect reader.read(0)
    const Levels = [0_s32, 28, 57, 85, 113, 141, 170, 198, 226, 255]
    Swag.require(reader.info.frames.count == 3 and image.pixelFormat == .RGBA8)
    for level, index in Levels
    {
        Swag.require(Math.abs(cast(s32, image.pixels[index * 7 * 4 + 3]) - level) <= 1)
    }
}

// PQ pictures are linear light, where one is 203 cd/m2. This file plays twice.
#test
{
    let bytes  = sequenceBytes("avif-libaom-sequence-pq.avif")
    var reader = expect ImageReader.decode("bars.avif", bytes.toSlice())
    Swag.require(reader.info.frames.count == 4 and reader.info.loopCount == 2)
    Swag.require(reader.info.frames[0].pixelFormat == .RGBF16)
    var image = expect Image.decode("bars.avif", bytes.toSlice())
    Swag.require(image.pixelFormat == .RGBF16 and image.colorEncoding == .Linear)
    image.convertTo(.RGBF32)

    // The light of the first five color bars, computed from the ten-bit samples dav1d gives.
    const Bars = [[4.7438_f32, 4.7438, 4.7438], [7.1852, 2.5549, -0.3826], [-2.5251, 4.0760, 5.5899],
                  [-1.2184, 2.3489, -0.2085], [9.1243, -0.7709, 7.0233]]
    let row = cast(u64, image.height - 5) * cast(u64, image.rowStride)
    for bar, index in Bars
    {
        let start = row + (index * 8 + 4) * 3 * #sizeof(f32)
        for channel in 3_u32
        {
            let light = Slice.loadAt!{f32}(image.pixels.toSlice(), start + channel * #sizeof(f32))
            Swag.require(Math.abs(light - bar[channel]) < 0.01)
        }
    }
}
