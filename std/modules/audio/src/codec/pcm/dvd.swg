//! Format: Linear PCM of DVD video.
//! Supported: One to eight channels of 16, 20, or 24-bit samples, converted to interleaved PCM16 or Float32.
//! Not supported: The dynamic range control and the emphasis a disc can ask for.
//! Role: This file owns the sample layout of DVD video, which separates the low bits of deep samples from their high ones.
//
#global #[Swag.StrictSafety]

using Core, Core.Errors

// Describes the samples of a DVD video linear PCM stream.
public struct DvdPcmFormat
{
    public
    {
        bitsPerSample: u32     // Stored bits of one channel sample: 16, 20, or 24.
        sampleRate:    u32     // Sample frames per second, in hertz.
        channels:      u32     // Number of interleaved channels.
    }
}

public impl DvdPcmFormat
{
    // Returns the bytes of the smallest piece that holds complete frames: four frames.
    mtd const groupBytes()->u64 => cast(u64, .channels) * .bitsPerSample / 2
}

// Sample frames of the smallest piece of a DVD video linear PCM stream that stands on its own.
//
// Deep samples come in groups of four, whose low bits follow the four high halves. A packet for
// [[Audio.SoundFileEncoding.PcmDvd]] holds a multiple of this many frames.
public const DvdPcmGroupFrames = 4_u32

// Reads the byte that describes the samples in the header of a DVD video linear PCM packet.
//
// It is the sixth byte of the packet payload, after the substream number, the frame count, the
// position of the first frame, and the emphasis and mute flags. The same byte alone is the decoder
// configuration of [[Audio.SoundFileEncoding.PcmDvd]].
public func dvdPcmFormat(description: u8)->DvdPcmFormat fail
{
    const Rates: [4] u32 = [48_000, 96_000, 44_100, 32_000]
    let depth = description >> 6
    if depth == 3
    {
        fail InvalidFormatError{"DVD linear PCM states the reserved sample depth"}
    }

    return {16 + cast(u32, depth) * 4, Rates[(description >> 4) & 3], cast(u32, description & 7) + 1}
}

#[Swag.ReflectPublic]
struct DvdPcmCodec
{
    using base: Codec
    format:     DvdPcmFormat
}

private impl DvdPcmCodec
{
    mtd const writeFloat32(output: [..] f32, packet: [..] const u8)
    {
        let bits    = cast(u64, .format.bitsPerSample)
        let quarter = bits / 2
        for index in output.count
        {
            let group  = index / 4 * quarter
            let sample = index % 4
            var low    = 0_u8
            if bits == 24
            {
                low = packet[group + 8 + sample]
            }
            else if bits == 20
            {
                let pair = packet[group + 8 + sample / 2]
                low = sample & 1 ? (pair & 15) << 4 : pair & 0xF0
            }

            let value = Math.make32(packet[group + sample * 2], packet[group + sample * 2 + 1], low, 0)
            output[index] = cast(f32, cast #bit(s32, value)) * sampleStep(32)
        }
    }
}

impl IPacketCodec for DvdPcmCodec
{
    mtd impl canDecode(encoding: SoundFileEncoding)->bool => encoding == .PcmDvd

    mtd impl initialize(config: [..] const u8, sampleRateHz, channels: u32) fail
    {
        if config.count != 1
        {
            fail BadParameterError{"DVD linear PCM needs a configuration of one byte"}
        }

        .format = try dvdPcmFormat(config[0])
        if .format.sampleRate != sampleRateHz or .format.channels != channels
        {
            fail InvalidFormatError{"DVD linear PCM configuration differs from its track sample rate or channel count"}
        }
    }

    // Every packet stands on its own.
    mtd impl reset()
        where ends me {}

    mtd impl decodePacket(destination: [..] u8, packet: [..] const u8)->u64 fail
    {
        let groupBytes = .format.groupBytes()
        if not packet.count or packet.count % groupBytes
        {
            fail InvalidFormatError{"DVD linear PCM packet does not hold complete sample groups"}
        }

        let samples = packet.count / groupBytes * DvdPcmGroupFrames * .format.channels
        let size    = samples * .base.sampleBytes()
        if destination.count < size
        {
            fail BadParameterError{"DVD linear PCM destination is too small"}
        }

        if .base.writesFloat32()
        {
            .writeFloat32(samplesOf!{f32}(destination)[until samples], packet)
            return size
        }

        // The low bits do not fit the output, and are left behind the high halves they follow.
        let output  = samplesOf!{s16}(destination)
        let quarter = 4 * cast(u64, .format.bitsPerSample) / 8
        for index in samples
        {
            let at = index / 4 * quarter + index % 4 * 2
            output[index] = cast #bit(s16, Math.make16(packet[at], packet[at + 1]))
        }

        return size
    }
}

internal func dvdPcmPacketCodec()->PacketCodecDesc => describePacketCodec!{DvdPcmCodec}(independentFrames: true, canWriteFloat32: true)
