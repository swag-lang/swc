#global #[Swag.StrictSafety]
#global public

using Core

private func readSize(data: [..] const u8, at: u64)->u64 => cast(u64, Math.make32(data[at], data[at + 1], data[at + 2], data[at + 3]))

// Opens a `.packets` fixture: a decoder configuration, then packets, each behind its big-endian
// 32-bit size. The packets state their
// own durations, or follow from their size for QuickTime ADPCM.
func audioOpenPackets(name: string, encoding: SoundFileEncoding, sampleRateHz, channels: u32, options: PacketStreamOptions = {})->SoundFile fail
    where result from options.layout
{
    let path  = audioGetTestFixturePath(name)
    let bytes = try File.readAllBytes(path)

    let configSize = readSize(bytes.toSlice(), 0)
    let config     = bytes.toSlice()[4 until 4 + configSize]
    var probe: PacketDurationProbe
    try probe.initialize(encoding, config)

    var packets: Array!{SoundPacket}
    var frames = 0_u64
    var at     = 4 + configSize
    while at < bytes.count
    {
        let packetSize = readSize(bytes.toSlice(), at)
        at += 4
        let packet   = bytes.toSlice()[at until at + packetSize]
        let duration = encoding == .AdpcmImaQt ? cast(u32, packetSize / (34 * channels) * 64) : try probe.frames(packet)
        packets.add({at, cast(u32, packetSize), duration})
        frames += duration
        at     += packetSize
    }

    return try SoundFile.openPacketStream(path, encoding, sampleRateHz, channels, frames, packets.toSlice(), config, options)
}
