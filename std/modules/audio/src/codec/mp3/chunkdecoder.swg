//! MPEG Layer III audio ranges with independent, reservoir-seeded decode lanes.
#global #[Swag.StrictSafety]

#global namespace Mp3
#global internal

using Core, Core.Errors

// At most 32 packets of PCM per lane are staged before delivering the next callback.
private const ChunkPackets = 32_u64

// MPEG-1 at 320 kb/s and 32 kHz reaches this bound with padding.
private const MaxFrameBytes   = 1441_u64
private const MaxFrameSamples = 1152_u64

private struct Reservoir
{
    size:  u64
    bytes: [ReservoirBytes] u8
}

// A delayed frame carries the unused reservoir that existed immediately before it.
private struct PrerollFrame
{
    preceding: Reservoir
    frame:     PreparedFrame
    size:      u64
    payload:   [MaxFrameBytes] u8
}

private struct ChunkEntry
{
    frame:  PreparedFrame
    offset: u64
    size:   u64
    frames: u32
}

private struct ChunkDecoder!{T}
{
    codec:      FrameDecoder
    entries:    Array!{ChunkEntry}
    mainData:   Array!{u8}
    samples:    Array!{T}
    warmCount:  u64
    outputSize: u64
}

private impl ChunkDecoder
{
    mtd reset(channels: u32)
    {
        .codec.resetState()
        .codec.channels = channels
        .codec.mainData.reserve(MaxFrameBytes + ReservoirBytes)
        .entries.clear()
        .entries.reserve(ChunkPackets + 2)
        .mainData.clear()
        .mainData.reserve((ChunkPackets + 2) * MaxFrameBytes)
        .samples.reserve(ChunkPackets * MaxFrameSamples * channels)
        .warmCount  = 0
        .outputSize = 0
    }

    mtd append(frame: *const PreparedFrame, payload: [..] const u8)
    {
        .entries.add(ChunkEntry{deref frame, .mainData.count, payload.count, frame.header.frameSamples})
        .mainData.add(payload)
    }

    mtd decode()
    {
        var at = 0_u64
        for index in .entries.count
        {
            let entry = ref .entries[index]
            if not entry.frame.header.frameSamples
            {
                continue
            }

            let payload = .mainData.toSlice()[entry.offset until entry.offset + entry.size]
            .codec.decodeFrame(ref entry.frame, payload)
            if index >= .warmCount
            {
                writeSamples!{T}(.codec.output, .codec.channels, .samples[at to], entry.frames)
                at += cast(u64, entry.frames) * .codec.channels
            }
        }
    }

    // Only the caller delivers PCM, in packet order and with the serial callback boundaries.
    mtd const deliver(discardFrames, remaining: *u64, gap: *Array!{T}, consumer: func||([..] const T)->bool)->bool
    {
        let channels = cast(u64, .codec.channels)
        var at       = 0_u64
        for index in .warmCount until .entries.count
        {
            let entry  = ref .entries[index]
            let frames = cast(u64, entry.frames)
            let skip   = Math.min(deref discardFrames, frames)
            deref discardFrames -= skip
            let count = Math.min(deref remaining, frames - skip)
            if count
            {
                var pcm: [..] const T
                if entry.frame.header.frameSamples
                {
                    let from = at + skip * channels
                    pcm = .samples.toSlice()[from until from + count * channels]
                }
                else
                {
                    // There is no codec frame or history update for a timestamp gap.
                    gap.resize(count * channels)
                    pcm = gap.toSlice()
                }

                deref remaining -= count
                if not consumer(pcm) or not deref remaining
                {
                    return false
                }
            }

            if entry.frame.header.frameSamples
            {
                at += frames * channels
            }
        }

        return true
    }
}

private struct ChunkPlanner
{
    reservoir: Reservoir
    history:   [2] PrerollFrame
    next:      u64
    saved:     u64
}

private impl ChunkPlanner
{
    mtd const startChunk!{T}(chunk: *ChunkDecoder!{T}, sampleRate, channels: u32)
    {
        chunk.reset(channels)

        // One granule restores MDCT overlap. The following granule replaces all sixteen
        // synthesis slots. MPEG-1 carries both granules in one packet, LSF needs two.
        let wanted = sampleRate >= 32_000 ? 1_u64 : 2
        let count  = Math.min(wanted, .saved)
        if not count
        {
            return
        }

        let first = (.next + 2 - count) & 1
        let seed  = ref .history[first].preceding
        chunk.codec.mainData.add(seed.bytes[until seed.size])
        chunk.codec.reservoirSize = seed.size

        for i in count
        {
            let entry = ref .history[(first + i) & 1]
            chunk.append(ref entry.frame, entry.payload[until entry.size])
        }

        chunk.warmCount = count
    }

    // Adds the packet that [[read]] took last to the end of a chunk.
    mtd const appendLast!{T}(chunk: *ChunkDecoder!{T}, packet: SoundPacket, channels: u32)
    {
        if not packet.byteSize
        {
            var gap: ChunkEntry
            gap.frames = packet.sampleFrameCount
            chunk.entries.add(gap)
            return
        }

        let entry = ref .history[(.next + 1) & 1]
        chunk.append(ref entry.frame, entry.payload[until entry.size])
        chunk.outputSize += cast(u64, packet.sampleFrameCount) * channels
    }

    // Reads one packet, and keeps what the decoders that start after it need.
    mtd read(source: *ByteSource, packet: SoundPacket, sampleRate, channels: u32) fail
    {
        if not packet.byteSize
        {
            return
        }

        try source.seek(packet.sourceOffset)
        let window = try source.peek(packet.byteSize)
        let bytes  = window[until packet.byteSize]

        let samples = cast(u64, packet.sampleFrameCount) * channels
        let frame   = try prepareFrame(bytes, samples * #sizeof(s16), sampleRate, channels)
        if frame.header.frameSamples != packet.sampleFrameCount
        {
            fail InvalidFormatError{"compressed sound packet decoded to an unexpected size"}
        }

        let payload = bytes[frame.payloadOffset until frame.header.frameBytes]
        let history = ref .history[.next]
        history.preceding = .reservoir
        history.frame     = frame
        history.size      = payload.count
        Slice.copy(history.payload[until payload.count], payload)

        .next  = (.next + 1) & 1
        .saved = Math.min(.saved + 1, 2)

        // The decoder always seeks to the declared end of each granule's main data.
        // Its next reservoir is therefore the unconsumed suffix, even for a malformed
        // spectral code. When history is missing it consumes no bits and resets synthesis.
        let available = Math.min(frame.mainDataBegin, .reservoir.size)
        var bits      = 0_u64
        if available == frame.mainDataBegin
        {
            for granule in frame.header.granules
            {
                for channel in channels
                {
                    bits += frame.granules[granule, channel].part23Length
                }
            }
        }

        let total       = available + payload.count
        let consumed    = Math.min(total, (bits + 7) / 8)
        let kept        = Math.min(total - consumed, ReservoirBytes)
        let fromPayload = Math.min(kept, payload.count)
        let fromHistory = kept - fromPayload
        if fromHistory
        {
            Slice.copyOverlapping(.reservoir.bytes[until fromHistory],
                                  .reservoir.bytes[.reservoir.size - fromHistory until .reservoir.size])
        }

        if fromPayload
        {
            Slice.copy(.reservoir.bytes[fromHistory until kept], payload[payload.count - fromPayload to])
        }

        .reservoir.size = kept
    }
}

// Handles a large audible range with independent decoder states. False leaves the
// range untouched for the sequential path.
func decodeParallel!{T}(sound: *const SoundFile, firstFrame, frameCount: u64, consumer: func||([..] const T)->bool)->bool fail
{
    if not frameCount
    {
        return false
    }

    let decodedTarget = sound.leadingTrim + firstFrame
    let firstPacket   = sound.packetAtDecodedFrame(decodedTarget)
    let endPacket     = sound.packetAtDecodedFrame(decodedTarget + frameCount - 1) + 1
    if endPacket - firstPacket < 2 * ChunkPackets
    {
        return false
    }

    let lanes = Math.min(cast(u64, Swag.workerCount()), (endPacket - firstPacket) / ChunkPackets)
    if lanes < 2
    {
        return false
    }

    // Arbitrary packet streams may include padding, omitted samples, or long timestamp gaps. Leave those
    // to the serial path so every parallel lane stays within the MPEG frame bounds.
    for i in endPacket
    {
        let packet = sound.packets[i]
        if packet.byteSize > MaxFrameBytes or
           packet.sampleFrameCount > MaxFrameSamples or
           packet.isTrimmed()
        {
            return false
        }
    }

    try decodeChunks!{T}(sound, firstFrame, frameCount, lanes, consumer)
    return true
}

// Decodes each planned chunk in a task of its own, the last one in the caller.
private func decodeLanes!{T}(chunks: [..] ChunkDecoder!{T})
    where ends chunks
    where lends chunks
{
    var lanes = Swag.lanesOf(chunks, 1, chunks.count)
    var group: Swag.TaskGroup
    for _ in chunks.count - 1
    {
        let lane = lanes.take()
        group.spawn(func|lane|() => lane[0].decode())
    }

    lanes.take()[0].decode()
    group.wait()
}

// Decodes a validated range of bounded packets. Each lane owns all state it mutates.
func decodeChunks!{T}(sound: *const SoundFile, firstFrame, frameCount, lanes: u64, consumer: func||([..] const T)->bool) fail
{
    let decodedTarget = sound.leadingTrim + firstFrame
    let firstPacket   = sound.packetAtDecodedFrame(decodedTarget)
    let endPacket     = sound.packetAtDecodedFrame(decodedTarget + frameCount - 1) + 1
    var planner: ChunkPlanner
    var source        = try sound.openSource(.ReadWrite)
    let sampleRate    = sound.sampleRate
    let channels      = sound.channelCount
    for index in firstPacket
    {
        try planner.read(ref source, sound.packets[index], sampleRate, channels)
    }

    var chunks: Array!{ChunkDecoder!{T}}
    var gap:    Array!{T}
    chunks.resize(lanes)
    var index         = firstPacket
    var discardFrames = decodedTarget - sound.packetStarts[firstPacket]
    var remaining     = frameCount
    while index < endPacket
    {
        var count = 0_u64
        var pending: Swag.Error
        for lane in lanes
        {
            if index == endPacket or not pending.isEmpty()
            {
                break
            }

            let chunk = ref chunks[lane]
            planner.startChunk!{T}(chunk, sampleRate, channels)
            for _ in Math.min(ChunkPackets, endPacket - index)
            {
                // Keep a later packet's error until all earlier available PCM has been
                // delivered. Cancellation can leave that error unobservable, as in serial.
                catch planner.read(ref source, sound.packets[index], sampleRate, channels) as e
                {
                    pending.capture(e)
                    break
                }

                planner.appendLast!{T}(chunk, sound.packets[index], channels)
                index += 1
            }

            if chunk.entries.count > chunk.warmCount
            {
                chunk.samples.resize(chunk.outputSize)
                count += 1
            }
        }

        if count
        {
            decodeLanes!{T}(chunks[until count])
        }

        for lane in count
        {
            if not chunks[lane].deliver(ref discardFrames, ref remaining, ref gap, consumer)
            {
                return
            }
        }

        try pending.raise()
    }
}
