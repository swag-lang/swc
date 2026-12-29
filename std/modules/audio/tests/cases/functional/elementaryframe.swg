#global #[Swag.StrictSafety]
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
        for _ in Gap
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
    let directPath = audioGetTestFixturePath(fileName)
    let direct = expect SoundFile.load(directPath)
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
        Swag.require(Slice.equals(actual.toSlice(), expected.toSlice()))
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
    let packet: [1] SoundPacket = [SoundPacket{400, 101, 1152}]
    requireError(try SoundFile.openPacketStream(path, .Mp3, 44_100, 2, 1152, packet, [], PacketStreamOptions{layout: ref layout}))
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

    var noise: [18] u8
    for encoding in [SoundFileEncoding.AacLc, .Mp3, .Ac3, .Eac3, .Dts]
    {
        requireError(try elementaryFrame(encoding, noise), Errors.InvalidFormatError)
        requireError(try elementaryFrame(encoding, noise[0 until 0]), Errors.InvalidFormatError)
    }

    requireError(try elementaryFrame(.Vorbis, noise), Errors.UnsupportedFormatError)
}

// The header of a DTS packet supplies the 5.1 speaker mask that the channel count of a container cannot
// express, in every packing. A packet without a readable header, and any other encoding, state none.
#test
{
    const Header16: [16] u8 = [0xFE, 0x7F, 0x01, 0x80, 0x3C, 0xFC, 0xB2, 0x7D, 0x00, 0x77, 0x38, 0x05, 0x09, 0x00, 0x7B, 0xEF]
    const Header14: [16] u8 = [0x1F, 0xFF, 0xE8, 0x00, 0x07, 0xF0, 0x3C, 0x7D, 0x30, 0x9D, 0x30, 0x00, 0x14, 0xE0, 0x00, 0x09]
    Swag.require(packetSpeakerMask(.Dts, Header16) == 0x3F)
    Swag.require(packetSpeakerMask(.Dts, Header14) == 0x3F)
    Swag.require(packetSpeakerMask(.Dts, Header16[until 8]) == 0 and packetSpeakerMask(.Flac, Header16) == 0)
}

// The surround pair of a 5.1 Dolby packet gets the speakers a 5.1 sound without a stated mask has.
#test
{
    const Ac3Header:  [12] u8 = [0x0B, 0x77, 0x6C, 0x56, 0x1C, 0x40, 0xEB, 0xF8, 0x40, 0x3E, 0xFF, 0x74]
    const Eac3Header: [12] u8 = [0x0B, 0x77, 0x02, 0xFF, 0x3F, 0x87, 0xC0, 0x00, 0x20, 0x84, 0x21, 0x08]
    Swag.require(packetSpeakerMask(.Ac3, Ac3Header) == 0x3F)
    Swag.require(packetSpeakerMask(.Eac3, Eac3Header) == 0x3F)
}
