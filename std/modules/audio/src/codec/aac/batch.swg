//! Format: MPEG-4 AAC packets decoded at the same time.
//! Supported: Packets that need only the overlap of the one before, 16-bit integer or 32-bit floating-point PCM.
//! Not supported: HE-AAC, coupling channels, prediction, and frames of 960 samples, which decode in order.
//! Role: This file owns the parallel decoding of several access units, whose overlap is added afterwards.
//
#global #[Swag.StrictSafety]
#global namespace Aac

using Core, Core.Errors, Core.Math

internal const MaxPacketBatchSize  = 512_u64

// Packets decoded together on any machine, and for each lane.
private const MinBatchStates  = 64_u64
private const BatchLaneStates = 8_u64

// Reads the access units of a lane, whose first one is packet `first`.
private func parseLane(states: [..] PacketDecoder, packets: [..] const ([..] const u8), first: u64) fail
    where ends states
{
    for ref worker, index in states
    {
        try worker.parseRaw(packets[first + index])
    }
}

// Makes the first half of the window of a packet, `FrameSamples` for each channel, and keeps the other half in its overlap.
private func synthesizePacket(worker: *PacketDecoder, head: [..] f32)
{
    for channel in worker.channels
    {
        Slice.clear(worker.overlap[channel][until FrameSamples])
    }

    worker.prepareSpectrum()
    for channel in worker.channels
    {
        worker.synthesizeChannel(channel, head[channel * FrameSamples to])
    }
}

private func synthesizeLane(states: [..] PacketDecoder, heads: [..] f32, stride: u64)
{
    for ref worker, index in states
    {
        synthesizePacket(worker, heads[index * stride to])
    }
}

#[Swag.NoInline]
private func mergeMonoPcm16(head, tail: [..] const f32, packetOutput: [..] s16)
{
    for group in FrameSamples / 8
    {
        let index = 8 * group
        let low   = roundPcm32(Slice.loadAt!{Simd.F32x4}(head, index) + Slice.loadAt!{Simd.F32x4}(tail, index))
        let high  = roundPcm32(Slice.loadAt!{Simd.F32x4}(head, index + 4) + Slice.loadAt!{Simd.F32x4}(tail, index + 4))
        Slice.storeAt(packetOutput, index, Simd.packSigned(low, high))
    }
}

#[Swag.NoInline]
private func mergeSurroundPcm16(worker: *const PacketDecoder, head: [..] const f32, prev: *const ([MaxChannels, FrameSamples] f32), packetOutput: [..] s16)
{
    let channel0 = worker.sourceChannel(0)
    let channel1 = worker.sourceChannel(1)
    let channel2 = worker.sourceChannel(2)
    let channel3 = worker.sourceChannel(3)
    let channel4 = worker.sourceChannel(4)
    let channel5 = worker.sourceChannel(5)
    let inputs: [6] [..] const f32 = [head[channel0 * FrameSamples to], head[channel1 * FrameSamples to],
                                      head[channel2 * FrameSamples to], head[channel3 * FrameSamples to],
                                      head[channel4 * FrameSamples to], head[channel5 * FrameSamples to]]
    let history: [6] [..] const f32 = [(deref prev)[channel0][to], (deref prev)[channel1][to], (deref prev)[channel2][to],
                                       (deref prev)[channel3][to], (deref prev)[channel4][to], (deref prev)[channel5][to]]

    for group in FrameSamples / 4
    {
        let frame = 4 * group
        let a     = Slice.loadAt!{Simd.F32x4}(inputs[0], frame) + Slice.loadAt!{Simd.F32x4}(history[0], frame)
        let b     = Slice.loadAt!{Simd.F32x4}(inputs[1], frame) + Slice.loadAt!{Simd.F32x4}(history[1], frame)
        let c     = Slice.loadAt!{Simd.F32x4}(inputs[2], frame) + Slice.loadAt!{Simd.F32x4}(history[2], frame)
        let d     = Slice.loadAt!{Simd.F32x4}(inputs[3], frame) + Slice.loadAt!{Simd.F32x4}(history[3], frame)
        let e     = Slice.loadAt!{Simd.F32x4}(inputs[4], frame) + Slice.loadAt!{Simd.F32x4}(history[4], frame)
        let f     = Slice.loadAt!{Simd.F32x4}(inputs[5], frame) + Slice.loadAt!{Simd.F32x4}(history[5], frame)
        storeSurroundPcm16(packetOutput[6 * frame to], packPcm16Pair(a, b), packPcm16Pair(c, d), packPcm16Pair(e, f))
    }
}

// Adds the overlap of the packet before to the first half of a packet, and writes its samples.
private func mergePacket!{T}(worker: *const PacketDecoder, head: [..] const f32, prev: *const ([MaxChannels, FrameSamples] f32), packetOutput: [..] T)
{
    #static if #typeof(T) == f32
    {
        let channels = worker.channels
        if channels == 2
        {
            let right     = head[FrameSamples to]
            let leftTail  = (deref prev)[0][to]
            let rightTail = (deref prev)[1][to]
            let step      = Simd.splat(Float32Step)
            for group in FrameSamples / 4
            {
                let frame     = 4 * group
                let l         = (Slice.loadAt!{Simd.F32x4}(head, frame) + Slice.loadAt!{Simd.F32x4}(leftTail, frame)) * step
                let r         = (Slice.loadAt!{Simd.F32x4}(right, frame) + Slice.loadAt!{Simd.F32x4}(rightTail, frame)) * step
                let leftBits  = cast #bit(Simd.U32x4, l)
                let rightBits = cast #bit(Simd.U32x4, r)
                Slice.storeAt(packetOutput, 2 * frame, cast #bit(Simd.F32x4, Simd.interleaveLow(leftBits, rightBits)))
                Slice.storeAt(packetOutput, 2 * frame + 4, cast #bit(Simd.F32x4, Simd.interleaveHigh(leftBits, rightBits)))
            }

            return
        }

        for channel in channels
        {
            let source  = worker.sourceChannel(channel)
            let current = head[source * FrameSamples to]
            let tail    = (deref prev)[source][to]
            for frame in FrameSamples
            {
                packetOutput[frame * channels + channel] = (current[frame] + tail[frame]) * Float32Step
            }
        }
    }
    else
    {
        if worker.channels == 2
        {
            let left      = head
            let right     = head[FrameSamples to]
            let leftTail  = (deref prev)[0][to]
            let rightTail = (deref prev)[1][to]
            for group in FrameSamples / 4
            {
                let frame = 4 * group
                let l     = Slice.loadAt!{Simd.F32x4}(left, frame) + Slice.loadAt!{Simd.F32x4}(leftTail, frame)
                let r     = Slice.loadAt!{Simd.F32x4}(right, frame) + Slice.loadAt!{Simd.F32x4}(rightTail, frame)
                Slice.storeAt(packetOutput, 2 * frame, packPcm16Pair(l, r))
            }
        }
        else if worker.channels == 1
        {
            mergeMonoPcm16(head, (deref prev)[0], packetOutput)
        }
        else if worker.channels == 6
        {
            mergeSurroundPcm16(worker, head, prev, packetOutput)
        }
        else
        {
            for channel in worker.channels
            {
                let source  = worker.sourceChannel(channel)
                let current = head[source * FrameSamples to]
                let tail    = (deref prev)[source][to]
                for frame in FrameSamples
                {
                    packetOutput[frame * worker.channels + channel] = roundPcm16(current[frame] + tail[frame])
                }
            }
        }
    }
}

// Converts each packet of a lane while its head and the overlap before it are at hand. The first one needs the overlap of another lane.
private func synthesizeMergeLane!{T}(states: [..] PacketDecoder, heads: [..] f32, output: [..] T, stride: u64)
{
    for index in states.count
    {
        let head = heads[index * stride to]
        synthesizePacket(ref states[index], head)
        if index
        {
            mergePacket(ref states[index], head, ref states[index - 1].overlap, output[index * stride to])
        }
    }
}

// Decodes a group of packets at the same time, each one with a decoder of its own. `overlap` and `previousShape` are the ones of the packet before the first.
private func decodeGroup!{T}(states: [..] PacketDecoder,
                             heads: [..] f32,
                             packets: [..] const ([..] const u8),
                             output: [..] T,
                             overlap: *const ([MaxChannels, FrameSamples] f32),
                             previousShape: [..] const s32,
                             laneCount: u64) fail
    where ends states
    where states apart from heads, packets, output, overlap, previousShape
    where lends states
    where lends heads
    where lends output
    where lends packets
{
    let count  = states.count
    let stride = heads.count / count

    // Entropy parsing does not depend on the other packets.
    var parsed = Swag.lanesOf(states, 1, laneCount)
    let lanes  = parsed.count()
    let own    = parsed.take()
    var parsing: Swag.TaskGroup
    for lane in 1 until lanes
    {
        let first = parsed.firstRow(lane)
        let part  = parsed.take()
        parsing.spawn(func|part, packets, first|() fail { try parseLane(part, packets, first) })
    }

    try parseLane(own, packets, 0)
    try parsing.join()

    // Adjacent window shapes are now known.
    for index in count
    {
        for channel in states[index].channels
        {
            states[index].previousShape[channel] = index ? states[index - 1].ics[channel].windowShape : previousShape[channel]
        }
    }

    var stateLanes = Swag.lanesOf(states, 1, lanes)
    var headLanes  = Swag.lanesOf(heads, stride, lanes)
    let ownStates  = stateLanes.take()
    let ownHeads   = headLanes.take()
    if states[0].channels == 6 and lanes > 1
    {
        var outputLanes = Swag.lanesOf(output, stride, lanes)
        let ownOutput   = outputLanes.take()
        var group: Swag.TaskGroup
        for _ in lanes - 1
        {
            let part     = stateLanes.take()
            let partHead = headLanes.take()
            let samples  = outputLanes.take()
            group.spawn(func|part, partHead, samples, stride|() { synthesizeMergeLane(part, partHead, samples, stride) })
        }

        synthesizeMergeLane(ownStates, ownHeads, ownOutput, stride)
        try group.join()

        for lane in 1 until lanes
        {
            let index = stateLanes.firstRow(lane)
            mergePacket(ref states[index], heads[index * stride to], ref states[index - 1].overlap, output[index * stride to])
        }
    }
    else
    {
        var group: Swag.TaskGroup
        for _ in lanes - 1
        {
            let part     = stateLanes.take()
            let partHead = headLanes.take()
            group.spawn(func|part, partHead, stride|() { synthesizeLane(part, partHead, stride) })
        }

        synthesizeLane(ownStates, ownHeads, stride)
        try group.join()
        for index in 1 until count
        {
            mergePacket(ref states[index], heads[index * stride to], ref states[index - 1].overlap, output[index * stride to])
        }
    }

    mergePacket(ref states[0], heads, overlap, output)
}

// Returns whether packets decode independently but for their overlap, as those of HE-AAC do not.
internal func canDecodePacketBatch(decoder: IPacketCodec)->bool
{
    let codec = catch cast(*AacCodec, decoder) { return false }
    return codec.replications.isEmpty() and
           codec.couplings.isEmpty() and
           not codec.isShortFrame() and
           not codec.isPredicted()
}

// Synthesizes bounded batches in packet order and publishes the decoder's history
// only when every packet succeeds. Discard partial PCM before replaying a failed batch.
internal func decodePacketBatch!{T}(decoder: IPacketCodec, packets: [..] const ([..] const u8), output: [..] T, laneCount: u64) fail
    where lends output
{
    let initial = try cast(*AacCodec, decoder)
    let stride  = cast(u64, initial.channels) * FrameSamples
    if packets.count > MaxPacketBatchSize or
       output.count != packets.count * stride or
       not laneCount
    {
        fail BadParameterError{"AAC packet batch dimensions are invalid"}
    }

    if not packets.count
    {
        return
    }

    let capacity = Math.min(packets.count, Math.max(laneCount * BatchLaneStates, MinBatchStates))
    var states: Array!{PacketDecoder}
    var heads:  Array!{f32}
    states.resize(capacity)
    #[Swag.Trusted("'synthesizePacket' writes the samples of every channel of a packet before 'mergePacket' reads them")]
    {
        heads.resizeUninitialized(capacity * stride)
    }

    for ref state in states
    {
        state.configure(ref initial.config)
        state.isBatched = true
    }

    var overlap       = initial.overlap
    var previousShape = initial.previousShape
    var position: u64
    while position < packets.count
    {
        let count = Math.min(capacity, packets.count - position)
        try decodeGroup!{T}(states.toSlice()[until count],
                            heads.toSlice()[until count * stride],
                            packets[position until position + count],
                            output[stride * position until stride * (position + count)],
                            ref overlap,
                            previousShape,
                            laneCount)

        let final = ref states[count - 1]
        overlap = final.overlap
        for channel in initial.channels
        {
            previousShape[channel] = final.ics[channel].windowShape
        }

        position += count
    }

    initial.previousShape = previousShape
    initial.overlap       = overlap
}
