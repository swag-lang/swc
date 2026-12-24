#global private

using Core, Core.Errors, Pixel

const DigestSize = 32_u64

func requireDigest(samples: [..] const u8, digests: [..] const u8, index: u64)
{
    Swag.require(index < digests.count / DigestSize)
    var hash: Hash.Sha256
    hash.reset()
    hash.update(samples)
    let actual = hash.finalize()
    for word in 8_u64
    {
        let at = index * DigestSize + word * 4
        Swag.require(actual[word] == Math.make32(digests[at], digests[at + 1], digests[at + 2], digests[at + 3]))
    }
}

func streamOf(reader: *Reader, name: string)->*ProRes.Stream
{
    if Utf8.endsWith(name, ".mkv")
    {
        return ref (expect cast(*Matroska.Decoder, reader.decoder)).video.prores
    }

    return ref (expect cast(*Mp4.Decoder, reader.decoder)).video.prores
}

// Compares the decoded samples with the reference at their full depth, and the planes the reader
// hands over with the same samples reduced to eight bits.
func requirePicture(frame: *const ProRes.Frame, planes: *const PlanarFrame, digests: [..] const u8, index: u64)
{
    let outputs = [planes.luma.toSlice(), planes.chromaB.toSlice(), planes.chromaR.toSlice()]
    let shift   = frame.depth() - 8
    var samples: Array!{u8}
    for plane in 3_u64
    {
        let width = cast(u64, plane and not frame.is444 ? (frame.width + 1) / 2 : frame.width)
        Swag.require(outputs[plane].count == width * frame.height)
        for row in cast(u64, frame.height)
        {
            for column in width
            {
                let sample  = cast(u32, frame.planes[plane][row * frame.strides[plane] + column])
                let reduced = Math.min((sample + (1_u32 << (shift - 1))) >> shift, 255)
                Swag.require(outputs[plane][row * width + column] == reduced)
                samples.add(Math.byteAt(sample, 0))
                samples.add(Math.byteAt(sample, 1))
            }
        }
    }

    requireDigest(samples.toSlice(), digests, index)
}

// Checks every picture in order, then a seek to each of them from the last to the first.
func requirePictures(name, digestName: string, frameCount: u64)
{
    var reader  = expect Reader.open(videoFixturePath(name))
    let digests = expect File.readAllBytes(videoFixturePath(digestName))
    let stream  = streamOf(ref reader, name)
    Swag.require(reader.hasPlanarFrames())
    Swag.require(digests.count == frameCount * DigestSize)

    var picture: PlanarFrame
    for step in frameCount * 2
    {
        let index = step < frameCount ? step : frameCount * 2 - 1 - step
        expect reader.decodeFramePlanesInto(ref picture, index)
        requirePicture(ref stream.decoder.frame, ref picture, digests.toSlice(), index)
        Swag.require(reader.syncFrameAt(index) == index)
    }

    Swag.require(reader.frameCount() == frameCount)
}

// The generated streams draw coefficients, matrices, quantisers and slice sizes at random, so that
// they reach the syntax no available encoder writes. Their frames are progressive, then coded with
// either field first, in turn.
#test { requirePictures("ffmpeg-prores-422.mov", "ffmpeg-prores-422.sha256", 4) }
#test { requirePictures("ffmpeg-prores-422.mkv", "ffmpeg-prores-422.sha256", 4) }
#test { requirePictures("ffmpeg-prores-interlaced.mov", "ffmpeg-prores-interlaced.sha256", 3) }
#test { requirePictures("ffmpeg-prores-4444.mov", "ffmpeg-prores-4444.sha256", 3) }
#test { requirePictures("generated-prores-422.mov", "generated-prores-422.sha256", 6) }
#test { requirePictures("generated-prores-4444.mov", "generated-prores-4444.sha256", 6) }

// A sound track in a sample description this module does not read leaves the pictures playable.
#test { requirePictures("ffmpeg-prores-pcm-96khz.mov", "ffmpeg-prores-422.sha256", 4) }

// An image and planes carry the alpha of their frame, with the same colour.
func requireAlpha(name, digestName: string)
{
    var reader  = expect Reader.open(videoFixturePath(name))
    let digests = expect File.readAllBytes(videoFixturePath(digestName))
    var image:  Image
    var colour: Image
    var planes: PlanarFrame
    var alpha:  Array!{u8}
    for index in reader.frameCount()
    {
        expect reader.decodeFramePlanesInto(ref planes, index)
        planes.view().convertToRgb(ref colour)
        Swag.require(planes.isValid())
        requireDigest(planes.alpha.toSlice(), digests.toSlice(), index)
        expect reader.decodeFrameInto(ref image, index)
        Swag.require(image.pixelFormat == .RGBA8 and image.alphaMode == .Straight)
        alpha.clear()
        for y in image.height
        {
            for x in image.width
            {
                let pixel    = image.pixelColor(x, y)
                let expected = colour.pixelColor(x, y)
                Swag.require(pixel.r == expected.r and pixel.g == expected.g and pixel.b == expected.b)
                alpha.add(pixel.a)
            }
        }

        requireDigest(alpha.toSlice(), digests.toSlice(), index)
    }
}

#test { requireAlpha("ffmpeg-prores-4444.mov", "ffmpeg-prores-4444-alpha.sha256") }
#test { requireAlpha("generated-prores-4444.mov", "generated-prores-4444-alpha.sha256") }

#test
{
    var standard = expect Reader.open(videoFixturePath("ffmpeg-prores-422.mov"))
    var high     = expect Reader.open(videoFixturePath("generated-prores-422.mov"))
    var matroska = expect Reader.open(videoFixturePath("ffmpeg-prores-422.mkv"))
    var extreme  = expect Reader.open(videoFixturePath("generated-prores-4444.mov"))
    Swag.require(standard.streamInfo().codecName == "Apple ProRes 422")
    Swag.require(matroska.streamInfo().codecName == "Apple ProRes 422")
    Swag.require(high.streamInfo().codecName == "Apple ProRes 422 HQ")
    Swag.require(extreme.streamInfo().codecName == "Apple ProRes 4444 XQ")
    Swag.require(high.width() == 54 and high.height() == 37)
    Swag.require(standard.frameRate() == expect FrameRate.create(12_800, 512))

    // A frame without alpha stays opaque, in planes that held another film as well.
    var image: Image
    expect standard.decodeFrameInto(ref image, 0)
    Swag.require(image.pixelFormat == .RGB8)

    var planes: PlanarFrame
    expect extreme.decodeFramePlanesInto(ref planes, 0)
    Swag.require(planes.view().alpha != null)
    expect standard.decodeFramePlanesInto(ref planes, 0)
    Swag.require(planes.isValid() and planes.view().alpha == null)
}

// Returns the offset of the first frame of `media`, past its atom header.
func firstFrame(media: [..] const u8)->u64
{
    var at = 4_u64
    while not Utf8.startsWith(media[at to], "icpf")
    {
        at += 1
    }

    return at + 4
}

// The colour matrix comes from the frame, then from the container, then from the picture size.
#test
{
    let media = expect File.readAllBytes(videoFixturePath("ffmpeg-prores-422.mov"))
    var header: ProRes.FrameHeader
    discard expect header.read(media.toSlice()[firstFrame(media.toSlice()) to])
    header.matrixCoefficients = 9
    Swag.require(header.yuvMatrix(1) == .Bt2020)
    header.matrixCoefficients = 2
    Swag.require(header.yuvMatrix(1) == .Bt709)
    Swag.require(header.yuvMatrix(2) == .Bt601)
    header.width = 1920
    Swag.require(header.yuvMatrix(2) == .Bt709)
}

func requireFrameFailure(decoder: *ProRes.Decoder, bytes: [..] const u8)
{
    requireError(try decoder.decode(bytes, UnspecifiedMatrix, .Bytes))
}

// Every truncation fails, and so does every reserved value of a header.
#test
{
    for name in ["ffmpeg-prores-interlaced.mov", "generated-prores-4444.mov"]
    {
        let media = expect File.readAllBytes(videoFixturePath(name))
        let at    = firstFrame(media.toSlice())
        let size  = cast(u64, Math.make32(media[at - 8], media[at - 7], media[at - 6], media[at - 5])) - 8
        let frame = media.toSlice()[at until at + size]
        var decoder: ProRes.Decoder
        expect decoder.decode(frame, UnspecifiedMatrix, .Bytes)
        for length in size
        {
            requireFrameFailure(ref decoder, frame[until length])
        }

        const Reserved: [7, 2] u8 = [[1, 19], [3, 2], [8, 0xFF], [12, 0x40], [12, 0x8C], [12, 0], [17, 3]]
        for change in Reserved.count / 2
        {
            var bytes: Array!{u8}
            bytes.add(frame)
            bytes[Reserved[change, 0]] = Reserved[change, 1]
            requireFrameFailure(ref decoder, bytes.toSlice())
        }

        // The largest dimensions the header can state are refused before any storage is taken.
        var huge:  ProRes.FrameHeader
        var bytes: Array!{u8}
        bytes.add(frame)
        Memory.set(bytes.storage() + 8, 0xFF, 4)
        requireError(try huge.read(bytes.toSlice()), UnsupportedFormatError)
    }
}

// ProRes RAW shares the name alone, and is refused by its own.
#test
{
    let media = expect File.readAllBytes(videoFixturePath("generated-prores-422.mov"))
    var bytes: Array!{u8}
    bytes.add(media.toSlice())
    for at in bytes.count - 4 where Utf8.startsWith(bytes.toSlice()[at to], "apch")
    {
        bytes[at + 2] = 'r'_u8
    }

    var problem: Swag.Error
    discard catch Reader.openMemory("raw.mov", bytes.toSlice()) into problem
    if problem.value() is UnsupportedFormatError as error
    {
        Swag.require(Utf8.contains(error.message orelse "", "aprh"))
        return
    }

    Swag.require(false)
}

// A frame of another size than the first one is refused before it reaches a caller.
#test
{
    let media = expect File.readAllBytes(videoFixturePath("ffmpeg-prores-422.mov"))
    var bytes: Array!{u8}
    bytes.add(media.toSlice())
    let second = firstFrame(media.toSlice())
    let next   = second + firstFrame(media.toSlice()[second to])
    bytes[next + 9] = 65

    var reader = expect Reader.openMemory("resized.mov", bytes.toSlice())
    var picture: PlanarFrame
    requireError(try reader.decodeFramePlanesInto(ref picture, 1), UnsupportedFormatError)
    expect reader.decodeFramePlanesInto(ref picture, 2)
}
