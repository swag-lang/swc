#global private

using Core

const Run = 100_u64
const Gap = 28_u64

// Presents a stream stored in runs of `Run` bytes, with `Gap` foreign bytes before each one.
struct ScatteredBytes
{
    count: u64
}

impl IByteLayout for ScatteredBytes
{
    mtd const impl size()->u64 => .count

    mtd const impl read(stored: *ByteSource, offset: u64, buffer: [..] u8) fail
    {
        var done = 0_u64
        while done < buffer.count
        {
            let at    = offset + done
            let count = Math.min(Run - at % Run, buffer.count - done)
            try stored.readStored(at + (at / Run + 1) * Gap, buffer[done until done + count])
            done += count
        }
    }
}

func scatter(bytes: [..] const u8)->Array!{u8}
{
    var result: #returntype
    var offset = 0_u64
    while offset < bytes.count
    {
        for Gap
        {
            result.add(0xFF)
        }

        let count = Math.min(Run, bytes.count - offset)
        result.add(bytes[offset until offset + count])
        offset += count
    }

    return result
}

// Walks the frames of an elementary stream, stores it in pieces, and plays it through a layout.
func requireLayoutPlayback(fileName: string, encoding: SoundFileEncoding)
{
    let bytes = expect File.readAllBytes(audioGetTestFixturePath(fileName))
    var packets: Array!{SoundPacket}
    var first:   ElementaryFrame
    var frames, offset = 0_u64
    while offset < bytes.count
    {
        let frame = expect elementaryFrame(encoding, bytes.toSlice()[offset until bytes.count])
        if packets.isEmpty()
        {
            first = frame
        }

        Swag.require(frame.sampleRate == first.sampleRate and frame.channels == first.channels)
        packets.add({offset + frame.headerSize, frame.byteSize - frame.headerSize, frame.sampleFrames})
        frames += frame.sampleFrames
        offset += frame.byteSize
    }

    Swag.require(offset == bytes.count)

    let path = audioTempPath("layout", "bin")
    defer discard catch File.delete(path)
    expect File.writeAllBytes(path, scatter(bytes.toSlice()).toSlice())
    var layout = ScatteredBytes{bytes.count}
    let config = expect elementaryDecoderConfig(encoding, bytes.toSlice())
    let sound  = expect SoundFile.openPacketStream(path,
                                                   encoding,
                                                   first.sampleRate,
                                                   first.channels,
                                                   frames,
                                                   packets.toSlice(),
                                                   config.toSlice(),
                                                   PacketStreamOptions{layout: ref layout})
    let direct = expect SoundFile.load(audioGetTestFixturePath(fileName))
    Swag.require(direct.sampleRateHz() == first.sampleRate and direct.numChannels() == first.channels)

    let count = Math.min(sound.sampleFrameCount(), direct.sampleFrameCount())
    Swag.require(count > 4096)
    var actual, expected: Array!{s16}
    for start in [0_u64, count / 2]
    {
        let samples = (count - start) * first.channels
        actual.resize(samples)
        expected.resize(samples)
        expect sound.decodePcm16(start, actual.toSlice())
        expect direct.decodePcm16(start, expected.toSlice())
        Swag.require(Memory.compare(actual.storage(), expected.storage(), samples * #sizeof(s16)) == 0)
    }
}

#test
{
    requireLayoutPlayback("aac-lc-mono-44100-fdk.aac", .AacLc)
    requireLayoutPlayback("ac3-3.1-48000.ac3", .Ac3)
    requireLayoutPlayback("eac3-mixed-blocks-48000.eac3", .Eac3)
    requireLayoutPlayback("dts-stereo-44100.dts", .Dts)
}

// Packet offsets are checked against the presented stream, which is shorter than the file.
#test
{
    let path = audioTempPath("layout-range", "bin")
    defer discard catch File.delete(path)
    var bytes: Array!{u8}
    bytes.resize(1000)
    expect File.writeAllBytes(path, bytes.toSlice())
    var layout = ScatteredBytes{500}
    let packet:   [1] SoundPacket = [SoundPacket{400, 101, 1152}]
    var rejected: Swag.Error
    discard catch SoundFile.openPacketStream(path, .Mp3, 44_100, 2, 1152, packet, [], PacketStreamOptions{layout: ref layout}) into rejected
    Swag.require(rejected.value() != null)
    discard expect SoundFile.openPacketStream(path, .Mp3, 44_100, 2, 1152, packet, [])
}

// The header alone describes a frame, and anything else is refused.
#test
{
    let mp3   = expect File.readAllBytes(audioGetTestFixturePath("mp3-mono-8000.mp3"))
    var start = 0_u64
    if mp3[0] == 'I'
    {
        start = 10 + ((cast(u64, mp3[6]) << 21) | (cast(u64, mp3[7]) << 14) | (cast(u64, mp3[8]) << 7) | mp3[9])
    }

    let frame = expect elementaryFrame(.Mp3, mp3.toSlice()[start until start + ElementaryFrameHeaderBytes])
    Swag.require(frame.sampleRate == 8000 and
                 frame.channels == 1 and
                 frame.sampleFrames == 576 and
                 not frame.headerSize)
    Swag.require((expect elementaryDecoderConfig(.Mp3, mp3.toSlice())).isEmpty())

    // A dependent E-AC-3 substream extends the frame before it instead of following it.
    var eac3  = expect File.readAllBytes(audioGetTestFixturePath("eac3-stereo-48000.eac3"))
    let whole = expect elementaryFrame(.Eac3, eac3.toSlice())
    Swag.require(whole.sampleFrames == 1536 and whole.channels == 2)
    eac3[2] |= 0x40
    let extension = expect elementaryFrame(.Eac3, eac3.toSlice())
    Swag.require(extension.byteSize == whole.byteSize and not extension.sampleFrames)

    var rejected: Swag.Error
    var noise:    [18] u8
    for encoding in [SoundFileEncoding.AacLc, .Mp3, .Ac3, .Eac3, .Dts]
    {
        discard catch elementaryFrame(encoding, noise) into rejected
        Swag.require(rejected.value() is Errors.InvalidFormatError)
        discard catch elementaryFrame(encoding, noise[0 until 0]) into rejected
        Swag.require(rejected.value() is Errors.InvalidFormatError)
    }

    discard catch elementaryFrame(.Vorbis, noise) into rejected
    Swag.require(rejected.value() is Errors.UnsupportedFormatError)
}
