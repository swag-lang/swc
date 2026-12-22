#global private

using Core, Core.Errors, Audio

const DigestSize = 32_u64

func requireDigest(picture: *const PlanarFrame, digests: [..] const u8, index: u64)
{
    Swag.require(index < digests.count / DigestSize)
    var hash: Hash.Sha256
    hash.reset()
    hash.update(picture.luma.toSlice())
    hash.update(picture.chromaB.toSlice())
    hash.update(picture.chromaR.toSlice())
    let actual = hash.finalize()
    for word in 8_u64
    {
        let at = index * DigestSize + word * 4
        Swag.require(actual[word] == Math.make32(digests[at], digests[at + 1], digests[at + 2], digests[at + 3]))
    }
}

// Checks every picture in display order, then a seek to each of them from the last to the first.
func requirePictures(name, digestName: string, frameCount: u64)
{
    var reader  = expect Reader.open(videoFixturePath(name))
    let digests = expect File.readAllBytes(videoFixturePath(digestName))
    Swag.require(reader.hasPlanarFrames())
    Swag.require(digests.count == frameCount * DigestSize)

    var picture: PlanarFrame
    for index in frameCount
    {
        expect reader.decodeFramePlanesInto(ref picture, index)
        requireDigest(ref picture, digests.toSlice(), index)
    }

    Swag.require(reader.frameCount() == frameCount)
    for back in frameCount
    {
        let index = frameCount - 1 - back
        expect reader.decodeFramePlanesInto(ref picture, index)
        requireDigest(ref picture, digests.toSlice(), index)
    }
}

// The generated streams draw macroblock types, vectors and coefficients at random, so that they
// reach the syntax no available encoder writes: field pictures, dual prime, 16 by 8 prediction,
// concealment vectors, transmitted matrices and every scan and table.
#test { requirePictures("generated-mpeg2-fields.m2v", "generated-mpeg2-fields.sha256", 12) }
#test { requirePictures("generated-mpeg2-frames.m2v", "generated-mpeg2-frames.sha256", 11) }
#test { requirePictures("generated-mpeg2-422.m2v", "generated-mpeg2-422.sha256", 12) }
#test { requirePictures("ffmpeg-mpeg1.m1v", "ffmpeg-mpeg1.sha256", 24) }
#test { requirePictures("ffmpeg-mpeg2.mkv", "ffmpeg-mpeg2.sha256", 24) }
#test { requirePictures("ffmpeg-mpeg2.mp4", "ffmpeg-mpeg2.sha256", 24) }
#test { requirePictures("ffmpeg-mpeg2-ac3.vob", "ffmpeg-mpeg2-ac3.sha256", 24) }
#test { requirePictures("ffmpeg-mpeg1-mp3.mpg", "ffmpeg-mpeg1-mp3.sha256", 24) }
#test { requirePictures("ffmpeg-ts-mpeg2-ac3.ts", "ffmpeg-mpeg2-ac3.sha256", 24) }
#test { requirePictures("generated-ts-mpeg2-fields.ts", "generated-mpeg2-fields.sha256", 12) }

// A transport stream states the times and the sound of the same program.
#test
{
    var program   = expect Reader.open(videoFixturePath("ffmpeg-mpeg2-ac3.vob"))
    var transport = expect Reader.open(videoFixturePath("ffmpeg-ts-mpeg2-ac3.ts"))
    Swag.require(transport.streamInfo().codecName == "MPEG-2 Video")
    Swag.require(transport.frameRate() == program.frameRate() and transport.audioTrackCount() == 1)
    let first = transport.frameTimestamp(0)
    for index in transport.frameCount()
    {
        let expected = program.frameTimestamp(index) - program.frameTimestamp(0)
        Swag.require(Math.abs(transport.frameTimestamp(index) - first - expected) < 0.000_1)
    }
}

#test
{
    for name in ["a.mpg", "a.MPEG", "a.vob", "a.m2v", "a.m1v", "a.mpv"]
    {
        Swag.require(Reader.canOpen(name))
    }

    var mpeg1 = expect Reader.open(videoFixturePath("ffmpeg-mpeg1-mp3.mpg"))
    var mpeg2 = expect Reader.open(videoFixturePath("ffmpeg-mpeg2.mp4"))
    Swag.require(mpeg1.streamInfo().codecName == "MPEG-1 Video")
    Swag.require(mpeg2.streamInfo().codecName == "MPEG-2 Video")
    Swag.require(mpeg1.frameRate() == expect FrameRate.create(25, 1))
}

// Pictures of a film cadence stay for three and two fields in turn.
#test
{
    requirePictures("generated-mpeg2-film.m2v", "generated-mpeg2-film.sha256", 16)
    var reader = expect Reader.open(videoFixturePath("generated-mpeg2-film.m2v"))
    Swag.require(reader.frameRate() == expect FrameRate.create(20, 1))
    var fields = 0_u64
    for index in reader.frameCount()
    {
        let time = cast(f64, fields) / 50
        Swag.require(Math.abs(reader.frameTimestamp(index) - time) < 0.000_001)
        Swag.require(reader.frameAtTime(time + 0.001) == index)
        fields += index & 1 ? 2 : 3
    }

    Swag.require(reader.frameAtTime(cast(f64, fields) / 50) == reader.frameCount())
}

func requireSound(name: string, encoding: SoundFileEncoding, packets, bytes: u64, digest: [8] u32)
{
    var reader = expect Reader.open(videoFixturePath(name))
    Swag.require(reader.audioTrackCount() == 1)
    let sound = unwrap reader.audioTrack(0)
    Swag.require(sound.sampleEncoding() == encoding and
                 sound.sampleRateHz() == 48_000 and
                 sound.numChannels() == 1)
    Swag.require(sound.packetCount() == packets and sound.payloadSize() == bytes)

    // Packets run across the pieces the multiplex cuts them into.
    let payload = expect sound.readPayload(0, bytes)
    var hash: Hash.Sha256
    hash.reset()
    hash.update(payload.toSlice())
    let actual = hash.finalize()
    for word in 8_u64
    {
        Swag.require(actual[word] == digest[word])
    }

    var peak = 0_s32
    expect sound.decodePcm16(func|ref peak|(samples: [..] const s16)->bool
    {
        for sample in samples
        {
            peak = Math.max(peak, Math.abs(cast(s32, sample)))
        }

        return true
    })
    Swag.require(peak > 3000)
}

#test { requireSound("ffmpeg-mpeg2-ac3.vob", .Ac3, 30, 11_520, [0x4B1C9BC7_u32, 0xB65BE239, 0x95101EDA, 0xC14CCF9E, 0x2C12D68B, 0x2D67597A, 0x0C691904, 0x27911EFE]) }
#test { requireSound("ffmpeg-mpeg1-mp3.mpg", .Mp3, 41, 7872, [0x6E33D8C3_u32, 0x7DC3DA33, 0x8355093A, 0xA45FE39E, 0x20185B7E, 0xD728B34A, 0xF740C4A1, 0xC29C9302]) }

// Two programs joined end to end restart their clock. The second follows the first, and its
// sound stays beside its pictures.
#test
{
    let program = expect File.readAllBytes(videoFixturePath("ffmpeg-mpeg2-ac3.vob"))
    let digests = expect File.readAllBytes(videoFixturePath("ffmpeg-mpeg2-ac3.sha256"))
    var joined: Array!{u8}
    joined.add(program.toSlice())
    joined.add(program.toSlice())
    let path = videoTempPath("joined", "vob")
    expect File.writeAllBytes(path, joined.toSlice())
    defer discard catch File.delete(path)

    var reader = expect Reader.open(path)
    var single = expect Reader.open(videoFixturePath("ffmpeg-mpeg2-ac3.vob"))
    Swag.require(reader.frameCount() == 48)
    var picture: PlanarFrame
    for index in [47_u64, 24, 23, 0]
    {
        expect reader.decodeFramePlanesInto(ref picture, index)
        requireDigest(ref picture, digests.toSlice(), index % 24)
        Swag.require(Math.abs(reader.frameTimestamp(index) - cast(f64, index) / 25) < 0.001)
    }

    let sound  = unwrap reader.audioTrack(0)
    let part   = unwrap single.audioTrack(0)
    let second = sound.sampleFrameCount() - part.sampleFrameCount()
    Swag.require(second > 48_000 * 9 / 10 and second <= 48_000)
}

// A stream cut at an open group starts with pictures that predict from the part cut away. They
// are left out, and the ones after them decode.
#test
{
    let bytes   = expect File.readAllBytes(videoFixturePath("ffmpeg-mpeg1.m1v"))
    let digests = expect File.readAllBytes(videoFixturePath("ffmpeg-mpeg1.sha256"))
    var cut     = 4_u64
    while bytes[cut] or bytes[cut + 1] or bytes[cut + 2] != 1 or bytes[cut + 3] != 0xB3
    {
        cut += 1
    }

    var reader  = expect Reader.openMemory("cut.m1v", bytes[cut until bytes.count])
    let skipped = 24 - reader.frameCount()
    Swag.require(skipped > 1 and skipped < 12)
    var picture: PlanarFrame
    for index in reader.frameCount()
    {
        expect reader.decodeFramePlanesInto(ref picture, index)
        requireDigest(ref picture, digests.toSlice(), index + skipped)
    }
}

// Damaged pictures fail, and those of the other groups still decode.
#test
{
    var bytes   = expect File.readAllBytes(videoFixturePath("ffmpeg-mpeg1.m1v"))
    let digests = expect File.readAllBytes(videoFixturePath("ffmpeg-mpeg1.sha256"))
    for index in 200_u64 until 260
    {
        bytes[index] = 0xFF
    }

    var reader = expect Reader.openMemory("damaged.m1v", bytes.toSlice())
    var picture: PlanarFrame
    var problem: Swag.Error
    discard catch reader.decodeFramePlanesInto(ref picture, 0) into problem
    Swag.require(problem.value() is InvalidFormatError)

    let last = reader.frameCount() - 1
    expect reader.decodeFramePlanesInto(ref picture, last)
    requireDigest(ref picture, digests.toSlice(), last)
}

// A stream without an intra picture, and one without a picture at all, do not open.
#test
{
    let bytes = expect File.readAllBytes(videoFixturePath("generated-mpeg2-frames.m2v"))
    for size in [4_u64, 12, 60]
    {
        var problem: Swag.Error
        discard catch Reader.openMemory("short.m2v", bytes[until size]) into problem
        Swag.require(problem.value() is InvalidFormatError)
    }
}
