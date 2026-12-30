//! Role: Checks the sound streams of AVI files, whose chunks need not hold whole frames.
#global #[Swag.StrictSafety]
#global private

using Core, Pixel, Audio

func addNumber(target: *Array!{u8}, value: u32, bytes = 4_u32)
    where ends target
{
    for shift in bytes
    {
        target.add(cast(u8, (value >> (8 * shift)) & 0xFF))
    }
}

func addChunk(target: *Array!{u8}, id: string, content: [..] const u8)
    where ends target
    where target apart from content
{
    target.add(cast([..] const u8, id))
    addNumber(target, cast(u32, content.count))
    target.add(content)
    if content.count & 1
    {
        target.add(0_u8)
    }
}

// Adds a chunk that names what the chunks of `content` are.
func addList(target: *Array!{u8}, id, kind: string, content: [..] const u8)
    where ends target
    where target apart from content
{
    var body: Array!{u8}
    body.add(cast([..] const u8, kind))
    body.add(content)
    addChunk(target, id, body.toSlice())
}

// Returns the format of a sound, followed by `extension`.
func soundFormat(tag, channels, sampleRate, blockBytes, sampleBits: u32, extension: [..] const u8)->Array!{u8}
{
    var result: #returntype
    addNumber(ref result, tag, 2)
    addNumber(ref result, channels, 2)
    addNumber(ref result, sampleRate)
    addNumber(ref result, sampleRate * blockBytes)
    addNumber(ref result, blockBytes, 2)
    addNumber(ref result, sampleBits, 2)
    addNumber(ref result, cast(u32, extension.count), 2)
    result.add(extension)
    return result
}

// Returns an AVI file of one uncompressed picture, whose sound is cut into chunks of `chunkBytes`. The sound
// starts after `delay` milliseconds.
func aviWithSound(format, sound: [..] const u8, chunkBytes: u64, delay: u32)->Array!{u8}
{
    const Size = 8_u32
    var main, headers, movie, content, result: Array!{u8}
    for value in [40_000_u32, 0, 0, 0x10, 1, 0, 2, 0, Size, Size, 0, 0, 0, 0]
    {
        addNumber(ref main, value)
    }

    addChunk(ref headers, "avih", main.toSlice())

    func addStream(headers: *Array!{u8}, kind: string, scale, rate, start: u32, format: [..] const u8)
        where ends headers
        where headers apart from format
    {
        var header, stream: Array!{u8}
        header.add(cast([..] const u8, kind))
        for value in [0_u32, 0, 0, 0, scale, rate, start, 1, 0, 0, 0, 0, 0]
        {
            addNumber(ref header, value)
        }

        addChunk(ref stream, "strh", header.toSlice())
        addChunk(ref stream, "strf", format)
        addList(headers, "LIST", "strl", stream.toSlice())
    }

    var bitmap: Array!{u8}
    addNumber(ref bitmap, 40)
    addNumber(ref bitmap, Size)
    addNumber(ref bitmap, Size)
    addNumber(ref bitmap, 1, 2)
    addNumber(ref bitmap, 24, 2)
    for _ in 6
    {
        addNumber(ref bitmap, 0)
    }

    addStream(ref headers, "vids", 1, 25, 0, bitmap.toSlice())
    addStream(ref headers, "auds", 1, 1000, delay, format)

    var picture: [Size * Size * 3] u8
    addChunk(ref movie, "00db", picture)
    var done = 0_u64
    while done < sound.count
    {
        let count = Math.min(chunkBytes, sound.count - done)
        addChunk(ref movie, "01wb", sound[done until done + count])
        done += count
    }

    addList(ref content, "LIST", "hdrl", headers.toSlice())
    addList(ref content, "LIST", "movi", movie.toSlice())
    addList(ref result, "RIFF", "AVI ", content.toSlice())
    return result
}

func decode(sound: *const SoundFile)->Array!{f32}
{
    var result: #returntype
    expect sound.decodeFloat32(func|ref result|(samples)
    {
        result.add(samples)
        return true
    })
    return result
}

// The sound is the one of a WAVE file with the same format and the same bytes, however the chunks cut it.
#test
{
    // The width of a sample, the speakers and the subformat of an extensible format.
    const Extensible:   [22] u8 = [16, 0, 0x0F, 0x06, 0, 0, 1, 0, 0, 0, 0, 0, 0x10, 0, 0x80, 0, 0, 0xAA, 0, 0x38, 0x9B, 0x71]
    const BlockSamples: [2] u8  = [65, 0]

    struct Case
    {
        format:   Array!{u8}
        encoding: SoundFileEncoding
        frames:   u64
    }

    const Bytes = 1440_u64
    let cases = [Case{soundFormat(0xFFFE, 6, 48_000, 12, 16, Extensible), .Pcm16, 120},
                 Case{soundFormat(3, 2, 48_000, 8, 32, []), .Float32, 180},
                 Case{soundFormat(6, 2, 8_000, 2, 8, []), .ALaw, 720},
                 Case{soundFormat(7, 1, 8_000, 1, 8, []), .MuLaw, 1440},
                 Case{soundFormat(0x11, 1, 22_050, 36, 4, BlockSamples), .AdpcmIma, 2600}]
    for ref entry in cases
    {
        var bytes: Array!{u8}
        for index in Bytes
        {
            // Small numbers in both the headers of the blocks and floating-point samples.
            bytes.add(entry.encoding == .AdpcmIma and index % 36 < 4 ? 0_u8 : cast(u8, (index * 37 + index / 7) & 0x3F))
        }

        var chunks, wave: Array!{u8}
        addChunk(ref chunks, "fmt ", entry.format.toSlice())
        addChunk(ref chunks, "data", bytes.toSlice())
        addList(ref wave, "RIFF", "WAVE", chunks.toSlice())
        let wavePath = videoTempPath("avi-sound", "wav")
        defer discard catch File.delete(wavePath)
        expect File.writeAllBytes(wavePath, wave.toSlice())
        let expected = expect SoundFile.load(wavePath)
        Swag.require(expected.sampleFrameCount() == entry.frames)

        // Blocks stay whole. The other sizes cut samples and frames.
        let isBlock = entry.encoding == .AdpcmIma
        for chunkBytes in [isBlock ? 72_u64 : 7, isBlock ? 360_u64 : 250, Bytes]
        {
            let path = videoTempPath("avi-sound", "avi")
            defer discard catch File.delete(path)
            expect File.writeAllBytes(path, aviWithSound(entry.format.toSlice(), bytes.toSlice(), chunkBytes, 0).toSlice())
            let reader = expect Reader.open(path)
            Swag.require(reader.audioTrackCount() == 1)
            let sound = unwrap reader.audioTrack(0)
            Swag.require(sound.sampleEncoding() == entry.encoding)
            Swag.require(sound.sampleRateHz() == expected.sampleRateHz() and sound.numChannels() == expected.numChannels())
            Swag.require(not expected.speakerChannelMask() or sound.speakerChannelMask() == expected.speakerChannelMask())
            Swag.require(decode(sound).toSlice() == decode(ref expected).toSlice())
        }
    }
}

// The frames of a coded sound go on from one chunk into the next, and the stream states when it starts.
#test
{
    let original = videoFixturePath("ffmpeg-mjpeg-mp3.avi")
    let source   = expect Reader.open(original)
    let expected = unwrap source.audioTrack(0)
    let bytes    = expect expected.readPayload(0, expected.payloadSize())

    // The extensible form of the format tag, with no speaker stated.
    const Extensible: [22] u8 = [0, 0, 0, 0, 0, 0, 0x55, 0, 0, 0, 0, 0, 0x10, 0, 0x80, 0, 0, 0xAA, 0, 0x38, 0x9B, 0x71]
    let format = soundFormat(0xFFFE, 1, 48_000, 1, 0, Extensible)
    let path   = videoTempPath("avi-cut-frames", "avi")
    defer discard catch File.delete(path)
    expect File.writeAllBytes(path, aviWithSound(format.toSlice(), bytes.toSlice(), 100, 250).toSlice())
    let reader = expect Reader.open(path)
    let sound  = unwrap reader.audioTrack(0)
    Swag.require(sound.packetCount() == expected.packetCount() and sound.timelineStartSeconds() == 0.25)
    Swag.require(decode(sound).toSlice() == decode(expected).toSlice())
}

// A sound without a single frame is left out, and the pictures play.
#test
{
    let format = soundFormat(0x55, 1, 48_000, 1, 0, [])
    let path   = videoTempPath("avi-no-frame", "avi")
    defer discard catch File.delete(path)
    var noise: [300] u8
    expect File.writeAllBytes(path, aviWithSound(format.toSlice(), noise, 100, 0).toSlice())
    let reader = expect Reader.open(path)
    Swag.require(reader.audioTrackCount() == 0 and reader.frameCount() == 1)
}
