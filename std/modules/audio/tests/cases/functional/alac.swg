#global #[Swag.StrictSafety]
#global private

using Core, Core.Errors

private struct AlacCase
{
    name:       string
    sampleRate: u32
    channels:   u32
    frames:     u64
}

private const AlacCases: [6] AlacCase = [
    {"alac-stereo16", 44_100, 2, 5_000},
    {"alac-quiet16",  44_100, 2, 5_000},
    {"alac-noise16",  44_100, 1, 4_500},
    {"alac-stereo24", 48_000, 2, 4_500},
    {"alac-6ch",      48_000, 6, 1_200},
    {"alac-8ch",      48_000, 8, 1_000}]

private func openAlac(item: AlacCase)->SoundFile fail
    => try audioOpenPackets(Format.toString("%.packets", item.name), .Alac, item.sampleRate, item.channels)

// Lossless packets give back the samples they were made from: predicted, silent, and verbatim ones,
// low bits sent apart, more than two channels, and a last packet shorter than the others.
#test
{
    for item in AlacCases
    {
        let sound  = expect openAlac(item)
        let wanted = expect File.readAllBytes(audioGetTestFixturePath(Format.toString("%.pcm", item.name)))
        Swag.require(sound.sampleFrameCount() == item.frames)
        let decoded = expect audioDecodeSoundPcm16(ref sound)
        Swag.require(Slice.equals(Slice.asBytes(decoded.toSlice()), wanted.toSlice()))
    }
}

// Every packet stands alone, so a range starts at the packet that holds it.
#test
{
    let sound  = expect openAlac(AlacCases[0])
    let wanted = expect File.readAllBytes(audioGetTestFixturePath("alac-stereo16.pcm"))
    var range: [200] s16
    expect sound.decodePcm16(4_060, range)
    Swag.require(Slice.equals(Slice.asBytes(range), wanted.toSlice()[4_060 * 4 until 4_160 * 4]))
}

// A packet cut anywhere fails, and never reads past its bytes.
#test
{
    for item in AlacCases
    {
        let sound   = expect openAlac(item)
        let packet  = expect sound.packet(sound.packetCount() - 1)
        let bytes   = expect sound.readPayload(sound.payloadSize() - packet.byteSize, packet.byteSize)
        let codec   = findPacketCodec(.Alac)
        let decoder = codec.create(.Alac, unwrap Swag.getContext().allocator)
        defer
        {
            #[Swag.Trusted("'create' made this object for the ALAC codec, and nothing else releases it")]
            {
                Memory.delete(cast(maybe *Codec, decoder.buffer))
            }
        }

        expect decoder.initialize(sound.decoderConfig.toSlice(), item.sampleRate, item.channels)

        var samples: Array!{s16}
        samples.resize(cast(u64, packet.sampleFrameCount) * item.channels)
        let outputBytes = samples.count * #sizeof(s16)
        for divisor in 1_u64 to 16
        {
            var outcome: Swag.Error
            let kept = bytes.count - bytes.count / divisor
            discard catch decoder.decodePacket(Slice.asMutableBytes(samples.toSlice()), bytes.toSlice()[until kept]) into outcome
            Swag.require(outcome.value() is InvalidFormatError)
        }

        // Damaged packets decode to something else or fail, within their buffers.
        var random: Random.Generator!{Random.MersenneTwister64}
        random.seedU64(29)
        for _ in 40
        {
            var damaged: Array!{u8}
            damaged.add(bytes.toSlice())
            for _ in 3
            {
                damaged[random.nextU64() % damaged.count] ^= cast(u8, 1 + random.nextU64() % 255)
            }

            var outcome: Swag.Error
            let written = catch decoder.decodePacket(Slice.asMutableBytes(samples.toSlice()), damaged.toSlice()) into outcome orelse 0
            Swag.require(written <= outputBytes)
        }
    }
}

// A configuration the decoder cannot follow is refused before any packet is read.
#test
{
    var sound  = expect openAlac(AlacCases[0])
    let refuse = func|ref sound|(at: u64, value: u8, count = 24_u64)->bool
    {
        var config: Array!{u8}
        config.add(sound.decoderConfig.toSlice())
        config[at] = value
        var probe:   PacketDurationProbe
        var outcome: Swag.Error
        discard catch probe.initialize(.Alac, config.toSlice()[until count]) into outcome
        return not outcome.isEmpty()
    }

    Swag.require(not refuse(5, 16))
    Swag.require(refuse(5, 16, 23))     // Truncated.
    Swag.require(refuse(4, 1))          // Later version.
    Swag.require(refuse(5, 17))         // Sample width.
    Swag.require(refuse(8, 0))          // Rice limit.
    Swag.require(refuse(9, 9))          // Channels.
    Swag.require(refuse(0, 0xFF))       // Packet duration.
}
