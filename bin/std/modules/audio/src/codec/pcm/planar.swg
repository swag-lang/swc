//! Format: Linear PCM whose packets hold the samples of each channel apart.
//! Supported: Every fixed-width encoding, converted to interleaved PCM16.
//! Not supported: Channels of different encodings.
//! Role: This file owns the interleaving of channels that a container stores in tracks of their own.
//
using Core, Core.Errors

#[Swag.ReflectPublic]
struct PlanarCodec
{
    using base:  Codec
    converter:   CodecPcmToPcm16
    apart:       Array!{s16}     // The converted samples of one channel.
    sampleBytes: u64
    channels:    u64
}

impl IPacketCodec for PlanarCodec
{
    mtd impl canDecode(encoding: SoundFileEncoding)->bool => encoding == .PcmPlanar

    // The configuration is the encoding of the samples.
    mtd impl initialize(config: [..] const u8, _: u32, channels: u32) fail
    {
        var stored = SoundFileEncoding.Unknown
        for value in SoundFileEncoding where config.count == 1 and cast(u32, value) == config[0]
        {
            stored = value
        }

        .converter.configure(stored, .Pcm16, #typeof(CodecPcmToPcm16), unwrap Swag.getContext().allocator)
        .sampleBytes = pcmSampleBits(stored) / 8
        .channels    = channels
        if not .sampleBytes or not channels
        {
            fail BadParameterError{"planar PCM needs channels and the encoding of their samples"}
        }
    }

    // Every packet stands on its own.
    mtd impl reset() {}

    mtd impl decodePacket(destination: [*] void, destinationSize: u64, packet: [..] const u8)->u64 fail
    {
        let frameBytes = .sampleBytes * .channels
        if packet.count % frameBytes
        {
            fail InvalidFormatError{"planar PCM packet does not hold the same samples of every channel"}
        }

        let frames = packet.count / frameBytes
        let size   = frames * .channels * #sizeof(s16)
        if destinationSize < size
        {
            fail BadParameterError{"planar PCM destination is too small"}
        }

        .apart.resize(frames)
        let output    = cast([*] s16, destination)
        let converter = cast(ICodec, ref .converter)
        for channel in .channels where frames != 0
        {
            let stored = packet[channel * frames * .sampleBytes to]
            discard try converter.decode(.apart.storage(), frames * #sizeof(s16), stored.buffer, frames * .sampleBytes)
            for frame in frames
            {
                output[frame * .channels + channel] = .apart[frame]
            }
        }

        return size
    }
}

internal func planarPacketCodec()->PacketCodecDesc => describePacketCodec!{PlanarCodec}(independentFrames: true)
