//! Format: Linear PCM of the 8-channel AES3 element, SMPTE ST 331 clause 7.1.
//! Supported: Samples of up to 24 bits from the channels asked for, converted to interleaved PCM16 or Float32.
//! Not supported: Compressed sound and data inside the AES3 channels, and the validity, user and status bits.
//! Role: This file owns the layout of these elements, which D-10 recordings keep their sound in.
//
#global #[Swag.StrictSafety]

using Core, Core.Errors

private const Aes3HeaderBytes = 4_u64

// An element always stores eight channels, each sample in a word of 32 bits.
private const Aes3Channels   = 8_u64
private const Aes3FrameBytes = Aes3Channels * 4

// Describes one 8-channel AES3 element.
public struct Aes3Element
{
    public
    {
        sampleFrames: u32     // Samples of each channel.
        channelMask:  u8      // One bit for each channel that holds sound, the lowest one for the first.
    }
}

// Reads the header of an 8-channel AES3 element from its first four bytes.
//
// Fails when `bytes` is shorter. It does not check that the samples are there.
public func aes3Element(bytes: [..] const u8)->Aes3Element fail
{
    if bytes.count < Aes3HeaderBytes
    {
        fail InvalidFormatError{"AES3 element is shorter than its header"}
    }

    return {Math.make16(bytes[2], bytes[1]), bytes[3]}
}

#[Swag.ReflectPublic]
struct Aes3Codec
{
    using base: Codec
    channels:   [Aes3Channels] u8     // The stored channel of each decoded one.
    count:      u64
}

impl IPacketCodec for Aes3Codec
{
    mtd impl canDecode(encoding: SoundFileEncoding)->bool => encoding == .PcmAes3

    // The configuration is the mask of the channels to decode.
    mtd impl initialize(config: [..] const u8, _: u32, channels: u32) fail
    {
        if config.count != 1
        {
            fail BadParameterError{"AES3 sound needs a configuration of one byte"}
        }

        .count = 0
        for channel in Aes3Channels where (config[0] >> cast(u32, channel)) & 1
        {
            .channels[.count] = cast(u8, channel)
            .count += 1
        }

        if not .count or .count != channels
        {
            fail InvalidFormatError{"AES3 configuration differs from its track channel count"}
        }
    }

    // Every element stands on its own.
    mtd impl reset()
        where ends me {}

    mtd impl decodePacket(destination: [..] u8, packet: [..] const u8)->u64 fail
    {
        let frames = cast(u64, (try aes3Element(packet)).sampleFrames)
        let size   = frames * .count * .base.sampleBytes()
        if packet.count - Aes3HeaderBytes < frames * Aes3FrameBytes
        {
            fail InvalidFormatError{"AES3 element is truncated"}
        }

        if destination.count < size
        {
            fail BadParameterError{"AES3 destination is too small"}
        }

        // A word holds the channel number, the start of a block, the 24 bits of the sample from the lowest one
        // on, and four bits about it, figure 2.
        let output  = samplesOf!{s16}(destination)
        let precise = samplesOf!{f32}(destination)
        for frame in frames
        {
            let words = packet[Aes3HeaderBytes + frame * Aes3FrameBytes to]
            for index in .count
            {
                let at     = cast(u64, .channels[index]) * 4
                let sample = cast #bit(s32, (Math.make32(words[at + 3], words[at + 2], words[at + 1], words[at]) & 0x0FFF_FFF0) << 4)
                let place  = frame * .count + index
                if .base.writesFloat32()
                {
                    precise[place] = cast(f32, sample) * sampleStep(32)
                }
                else
                {
                    output[place] = cast(s16, sample >> 16)
                }
            }
        }

        return size
    }
}

internal func aes3PacketCodec()->PacketCodecDesc => describePacketCodec!{Aes3Codec}(independentFrames: true, canWriteFloat32: true)
