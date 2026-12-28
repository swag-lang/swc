//! Format: Format-neutral sound track of a container that states a time with its packets.
//! Supported: Compressed packets and linear PCM chunks, silence where the times leave a gap, and sound that starts before the pictures.
//! Not supported: This file does not parse a container nor decode a sound format.
//! Role: This file owns how packets with approximate times become one sound without a gap or an overlap.
//
#global #[Swag.StrictSafety]
#global internal

using Core, Core.Errors, Audio

// Sound follows its own sample count until the stated times disagree by more than this. Smaller
// differences are the rounding of the times.
private const MaxDrift = 0.1_f64

// The longest silence one packet stands for, so a long gap never needs one large buffer.
private const SilenceFrames = 4096_u64

// The most silence in one track. A stated time that asks for more is damaged.
private const MaxSilencePackets = 1 << 20_u64

// The packet a stated time puts at a place of its own.
private struct SoundAnchor
{
    packet:  u64
    seconds: f64
}

#[Swag.NoCopy]
struct TimedSound
{
    encoding:     SoundFileEncoding
    config:       Array!{u8}     // Decoder configuration, empty for packets that describe themselves.
    sampleRate:   u32
    channels:     u32
    speakerMask:  u32            // WAVE speaker mask, or zero when the channel count alone decides it.
    channelOrder: Array!{u8}     // The stored channel for each one in WAVE order, or empty. For linear PCM without a layout.
    priming:      u32            // Sample frames at the start that the encoder added and that are not heard.
    language:     String

    packets:  Array!{SoundPacket}
    anchors:  Array!{SoundAnchor}
    expected: f64     // Time in seconds at which the last packet ends.
}

impl TimedSound
{
    mtd const isEmpty()->bool => .packets.isEmpty()

    // Appends a packet that the container places at `seconds`.
    mtd add(packet: SoundPacket, seconds: f64)
        where ends .anchors
        where ends .packets
    {
        if .anchors.isEmpty() or Math.abs(seconds - .expected) > MaxDrift
        {
            .anchors.add({.packets.count, seconds})
            .expected = seconds
        }

        .packets.add(packet)
        .expected += cast(f64, packet.sampleFrameCount) / cast(f64, .sampleRate)
    }

    // Opens the track in the file `path`, on the timeline that starts at `origin` seconds.
    //
    // Sound from before that is not heard. A track that ends before it is silent. `layout` maps the packets
    // onto the file when their offsets address something else, and has to outlive the result.
    mtd open(path: string, origin: f64, layout: maybe IByteLayout = null)->SoundFile fail
    {
        var packets: Array!{SoundPacket}
        packets.reserve(.packets.count)
        let start   = .anchors[0].seconds
        let slack   = cast(s64, .packets[0].sampleFrameCount) / 2
        var frames  = 0_u64
        var silence = 0_u64
        for anchor, index in .anchors
        {
            let last   = index + 1 == .anchors.count ? .packets.count : .anchors[index + 1].packet
            var target = cast(s64, Math.round((anchor.seconds - start) * cast(f64, .sampleRate)))
            var first  = anchor.packet

            // Packets that an earlier run already covers are left out.
            while first < last and target + slack < cast(s64, frames)
            {
                target += .packets[first].sampleFrameCount
                first  += 1
            }

            if first == last
            {
                continue
            }

            var gap = target > cast(s64, frames) + slack ? cast(u64, target) - frames : 0
            silence += (gap + SilenceFrames - 1) / SilenceFrames
            if silence > MaxSilencePackets
            {
                break
            }

            while gap
            {
                let count = Math.min(gap, SilenceFrames)
                packets.add({sampleFrameCount: cast(u32, count)})
                gap    -= count
                frames += count
            }

            for packet in .packets[first until last]
            {
                packets.add(packet)
                frames += packet.sampleFrameCount
            }
        }

        let early   = Math.max(Math.round((origin - start) * cast(f64, .sampleRate)), 0)
        let unheard = Math.min(Math.max(cast(u64, early), .priming), Math.max(frames, 1) - 1)
        var options = PacketStreamOptions{
            speakerMask: .speakerMask,
            channelOrder: .channelOrder.toSlice(),
            timelineStartSeconds: Math.max(start - origin + cast(f64, unheard) / cast(f64, .sampleRate), 0),
            language: .language.toString(),
            layout: layout}
        let sampleBits = Audio.pcmSampleBits(.encoding)
        if sampleBits
        {
            cutFront(ref packets, unheard, .channels * sampleBits / 8)
            return try SoundFile.openPcmPacketStream(path, .encoding, .sampleRate, .channels, packets.toSlice(), options)
        }

        options.leadingTrimFrames = unheard
        return try SoundFile.openPacketStream(path, .encoding, .sampleRate, .channels, frames, packets.toSlice(), .config.toSlice(), options)
    }
}

// Removes the first `count` sample frames of linear PCM chunks.
private func cutFront(packets: *Array!{SoundPacket}, count, bytesPerFrame: u64)
{
    var left  = count
    var whole = 0_u64
    while whole < packets.count and packets[whole].sampleFrameCount <= left
    {
        left  -= packets[whole].sampleFrameCount
        whole += 1
    }

    packets.removeAtOrdered(0, whole)
    if left and packets.count
    {
        let packet = ref packets[0]
        packet.sampleFrameCount -= cast(u32, left)
        if packet.byteSize
        {
            packet.sourceOffset += left * bytesPerFrame
            packet.byteSize     -= cast(u32, left * bytesPerFrame)
        }
    }
}
