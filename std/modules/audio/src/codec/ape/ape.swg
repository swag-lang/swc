//! Format: Monkey's Audio sound.
//! Supported: Version 3.99 and later at every compression level, mono and stereo, 8, 16 and 24 bits a sample, with the checksum of every frame verified.
//! Not supported: Files of earlier versions, more than two channels, and 32-bit and floating-point samples. 24-bit samples are reduced to PCM16.
//! Role: This file owns the frame syntax, the state that lasts for one frame, and the PCM output.
//
#global #[Swag.StrictSafety]
#global namespace Ape
#global internal

using Core, Core.Errors

// A frame holds up to 27 seconds of sound. The packet index cuts it into pieces, so a player gets the
// first ones early: the first piece carries the whole frame, and the others go on with the same
// decoder. Their payload is a marker of one byte, or two for the last piece, read from the frame.
const PieceMarkerBytes     = 1_u32
const LastPieceMarkerBytes = 2_u32

private const ConfigSize = 14_u64

// What a file states about all its frames.
struct StreamConfig
{
    level:       u32     // Compression level, from 1000 to 5000.
    sampleBits:  u32
    channels:    u32
    frameBlocks: u32     // Sample frames of every frame but the last.
    lastBlocks:  u32     // Sample frames of the last one.
}

impl StreamConfig
{
    mtd const write()->Array!{u8}
    {
        var result: #returntype
        result.add(cast(u8, .level / 1000))
        result.add(cast(u8, .sampleBits / 8))
        for value in [.channels, .frameBlocks, .lastBlocks]
        {
            for index in 4_u32
            {
                result.add(cast(u8, (value >> (index * 8)) & 0xFF))
            }
        }

        return result
    }

    func read(config: [..] const u8)->StreamConfig fail
    {
        if config.count != ConfigSize
        {
            fail InvalidFormatError{"Monkey's Audio configuration has an invalid size"}
        }

        var values: [3] u32
        for index in 12_u32
        {
            values[index / 4] |= cast(u32, config[index + 2]) << ((index & 3) * 8)
        }

        let result = StreamConfig{cast(u32, config[0]) * 1000, cast(u32, config[1]) * 8, values[0], values[1], values[2]}
        try result.check()
        return result
    }

    mtd const check() fail
    {
        if .level % 1000 or .level < 1000 or .level > 5000
        {
            fail UnsupportedFormatError{"Monkey's Audio file uses an unknown compression level"}
        }

        if .sampleBits != 8 and .sampleBits != 16 and .sampleBits != 24
        {
            fail UnsupportedFormatError{"Monkey's Audio sound needs 8, 16 or 24 bits a sample"}
        }

        if .channels != 1 and .channels != 2
        {
            fail UnsupportedFormatError{"Monkey's Audio sound needs one or two channels"}
        }
    }
}

private const FrameIsSilent     = 0x1_u32     // The left or only channel holds nothing.
private const FrameRightSilent  = 0x2_u32
private const FramePseudoStereo = 0x4_u32     // Both channels are the same.

// The state of one frame.
private struct FrameDecoder
{
    config:     StreamConfig
    coder:      RangeDecoder
    magnitudes: [2] Magnitude
    predictors: [2] Predictor
    flags:      u32
    storedCrc:  u32
    crc:        Hash.Crc32
    lastX:      s32
    isWide:     bool     // See `Predictor.restore`.
    overflows:  bool     // The frame depends on `isWide` from here on.
    packed:     Array!{u8}
}

private impl FrameDecoder
{
    // Starts on a frame. Its words are aligned on those of the first frame, and `payload` begins with
    // as many bytes to leave out, twice over, as its size is past a multiple of four.
    mtd open(config: StreamConfig, payload: [..] const u8, isWide: bool)
    {
        let skipped = payload.count & 3
        .config     = config
        .coder      = RangeDecoder{bytes: payload[skipped until payload.count], position: skipped}
        .magnitudes = [Magnitude{}, Magnitude{}]
        .lastX      = 0
        .isWide     = isWide
        .overflows  = false
        .crc.reset()
        for ref predictor in .predictors
        {
            predictor.open(config.level)
        }

        // The highest bit of the checksum announces flags.
        .storedCrc = .coder.readWord()
        .flags     = .storedCrc & 0x8000_0000 ? .coder.readWord() : 0
        .storedCrc &= 0x7FFF_FFFF
        .coder.start()
    }

    // Decodes the next `count` sample frames into interleaved `samples`, or stops where `overflows` is
    // set when `stopsAtOverflow`.
    #[Swag.Safety(.Overflow, false)]
    mtd decode(samples: [..] s32, count: u64, stopsAtOverflow: bool)->bool fail
    {
        let channels = .config.channels
        let isStereo = channels == 2
        let silence  = isStereo ? FrameIsSilent | FrameRightSilent : FrameIsSilent
        if (.flags & silence) == silence
        {
            Slice.clear(samples[until count * channels])
        }
        else if not isStereo or (.flags & FramePseudoStereo) != 0
        {
            for index in count
            {
                let value = .predictors[0].restore(.coder.next(ref .magnitudes[0]), 0, .isWide, ref .overflows)
                for channel in channels
                {
                    samples[index * channels + channel] = value
                }

                if .overflows and stopsAtOverflow
                {
                    return false
                }
            }
        }
        else
        {
            for index in count
            {
                let codedY = .coder.next(ref .magnitudes[1])
                let codedX = .coder.next(ref .magnitudes[0])
                let side   = .predictors[1].restore(codedY, .lastX, .isWide, ref .overflows)
                .lastX = .predictors[0].restore(codedX, side, .isWide, ref .overflows)
                let left = .lastX - side / 2
                samples[index * 2]     = left
                samples[index * 2 + 1] = left + side
                if .overflows and stopsAtOverflow
                {
                    return false
                }
            }
        }

        if .coder.isBroken
        {
            fail InvalidFormatError{"Monkey's Audio frame holds an invalid code"}
        }

        // The checksum is that of the samples as a WAVE file stores them.
        let total = count * channels
        let width = cast(u64, .config.sampleBits / 8)
        .packed.resize(total * width)
        let bytes = .packed.toSlice()
        for index in total
        {
            var value = cast #bit(u32, samples[index])
            if width == 1
            {
                value += 128
            }

            for byte in width
            {
                bytes[index * width + byte] = cast(u8, value & 0xFF)
                value >>= 8
            }
        }

        .crc.update(.packed.toSlice())
        return true
    }

    // Whether the sample frames decoded so far match the checksum of the frame.
    mtd matchesCrc()->bool => .crc.value() >> 1 == .storedCrc
}

private struct Codec
{
    // Every registered codec starts with the registry's own header: a voice destroys one through
    // this, reading back the concrete type and the allocator the instance was made with.
    using base: Audio.Codec

    config:    StreamConfig
    frame:     FrameDecoder
    payload:   Array!{u8}     // The frame being decoded, which outlives the packet that brought it.
    samples:   Array!{s32}
    done:      u64     // Sample frames of the frame already decoded.
    isWide:    bool
    knowsWide: bool     // `isWide` was found from a checksum.
}

private impl Codec
{
    // Finds how the writer computed the predictions, from the first frame where it matters.
    mtd findWidth() fail
    {
        const TrialFrames = 4096_u64
        var trial:   FrameDecoder
        var samples: Array!{s32}
        samples.resize(TrialFrames * .config.channels)
        trial.open(.config, .payload.toSlice(), false)
        .isWide    = true
        .knowsWide = true
        var count: u64
        while count < .config.frameBlocks
        {
            // The frame can be the last one, which is shorter.
            let end  = count < .config.lastBlocks ? .config.lastBlocks : .config.frameBlocks
            let part = Math.min(TrialFrames, end - count)
            discard catch trial.decode(samples.toSlice(), part, false)
            {
                return
            }
            count += part
            if count == end and trial.matchesCrc()
            {
                .isWide = false
                return
            }
        }
    }

    // Decodes the next piece of the frame into `.samples`.
    mtd decodePiece(count: u64) fail
    {
        .samples.resize(count * .config.channels)
        if try .frame.decode(.samples.toSlice(), count, .config.sampleBits > 16 and not .knowsWide)
        {
            return
        }

        try .findWidth()
        .frame.open(.config, .payload.toSlice(), .isWide)
        var left = .done
        while left
        {
            let part = Math.min(left, count)
            discard try .frame.decode(.samples.toSlice(), part, false)
            left -= part
        }

        discard try .frame.decode(.samples.toSlice(), count, false)
    }
}

private impl IPacketCodec for Codec
{
    mtd impl canDecode(encoding: SoundFileEncoding)->bool => encoding == .Ape

    mtd impl initialize(config: [..] const u8, _: u32, channels: u32) fail
    {
        .config = try StreamConfig.read(config)
        if .config.channels != channels
        {
            fail InvalidFormatError{"Monkey's Audio configuration does not match its stream"}
        }
    }

    mtd impl reset()
        where ends me
    {
        .frame.coder.bytes = []
        .payload.clear()
        .done = 0
    }

    mtd impl decodePacket(destination: [..] u8, packet: [..] const u8)->u64 fail
        where ends .payload
        where ends .frame
        where ends .samples
    {
        let total = .config.channels
        let count = destination.count / (total * .base.sampleBytes())
        if packet.count > LastPieceMarkerBytes
        {
            .frame.coder.bytes = []
            .payload.clear()
            .payload.add(packet)
            .done = 0
            .frame.open(.config, .payload.toSlice(), .isWide)
        }
        else if .payload.isEmpty()
        {
            fail InvalidFormatError{"Monkey's Audio frame does not start with its first piece"}
        }

        try .decodePiece(count)
        .done += count
        if packet.count == LastPieceMarkerBytes and not .frame.matchesCrc()
        {
            fail InvalidFormatError{"Monkey's Audio frame does not match its checksum"}
        }

        let source = .samples.toSlice()
        if .base.writesFloat32()
        {
            let precise = samplesOf!{f32}(destination)
            let step    = sampleStep(.config.sampleBits)
            for index in count * total
            {
                precise[index] = cast(f32, source[index]) * step
            }

            return count * total * #sizeof(f32)
        }

        let output = samplesOf!{s16}(destination)
        for index in count * total
        {
            switch .config.sampleBits
            {
            case 8:  output[index] = cast #wrap(s16, source[index] << 8)
            case 16: output[index] = cast #wrap(s16, source[index])
            default: output[index] = cast #wrap(s16, source[index] >> 8)
            }
        }

        return count * total * .base.sampleBytes()
    }
}

func packetCodec()->PacketCodecDesc => describePacketCodec!{Codec}(independentFrames: true, canWriteFloat32: true)
