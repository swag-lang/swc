//! Format: Linear PCM whose packets hold the samples of each channel apart.
//! Supported: Every fixed-width encoding, converted to interleaved PCM16 or Float32.
//! Not supported: Channels of different encodings.
//! Role: This file owns the interleaving of channels that a container stores in tracks of their own.
//
using Core, Core.Errors

#[Swag.ReflectPublic]
struct PlanarCodec
{
    using base:  Codec
    toPcm16:     CodecPcmToPcm16
    toFloat32:   CodecPcmToFloat32
    apart:       Array!{u8}     // The converted samples of one channel.
    sampleBytes: u64
    channels:    u64
}

// Puts the samples of one channel between those of the others.
private func interleave!{T}(destination: [*] void, apart: [*] const u8, channel, channels, frames: u64)
{
    let output  = cast([*] T, destination)
    let samples = cast([*] const T, apart)
    for frame in frames
    {
        output[frame * channels + channel] = samples[frame]
    }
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

        let allocator = unwrap Swag.getContext().allocator
        .toPcm16.configure(stored, .Pcm16, #typeof(CodecPcmToPcm16), allocator)
        .toFloat32.configure(stored, .Float32, #typeof(CodecPcmToFloat32), allocator)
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

        let outputBytes = .base.sampleBytes()
        let frames      = packet.count / frameBytes
        let size        = frames * .channels * outputBytes
        if destinationSize < size
        {
            fail BadParameterError{"planar PCM destination is too small"}
        }

        .apart.resize(frames * outputBytes)
        let toPcm16:   ICodec = ref .toPcm16
        let toFloat32: ICodec = ref .toFloat32
        let converter         = .base.writesFloat32() ? toFloat32 : toPcm16
        for channel in .channels where frames != 0
        {
            let stored = packet[channel * frames * .sampleBytes to]
            discard try converter.decode(.apart.storage(), .apart.count, stored.buffer, frames * .sampleBytes)
            if .base.writesFloat32()
            {
                interleave!{f32}(destination, .apart.storage(), channel, .channels, frames)
            }
            else
            {
                interleave!{s16}(destination, .apart.storage(), channel, .channels, frames)
            }
        }

        return size
    }
}

internal func planarPacketCodec()->PacketCodecDesc => describePacketCodec!{PlanarCodec}(independentFrames: true, canWriteFloat32: true)
