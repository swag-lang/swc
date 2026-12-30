//! Format: Pictures of a long MPEG-2 transport stream past the part indexed so far.
//! Supported: Finding a time from the presentation times around it, counters that wrap, clock breaks, and stretches without pictures.
//! Not supported: The rank of such a picture, which only the index of everything before it tells.
//! Role: This file finds the place of a time in the file and indexes a small part around it.
//
#global #[Swag.StrictSafety]
#global namespace MpegTs
#global internal

using Core, Core.Errors

// How far one probe looks for a presentation time.
private const ProbeBytes      = 4 * 1024 * 1024_u64
private const ProbeChunkBytes = 128 * 1024_u64

// The search ends this close before the wanted time, or when so little is left to search.
private const CloseTicks = cast(s64, ClockRate)
private const CloseBytes = 512 * 1024_u64

// What the first part read around the place holds on each side of it. A part without a picture to
// start from, or without the tables, is replaced by a longer one.
private const PartMargin = 1024 * 1024_u64
private const PartGrowth = 3_u64
private const MaxPart    = 256 * 1024 * 1024_u64

// Bounds of a time that follows from another one, against what the bytes between them suggest.
private const RateTolerance = 8_s64
private const TimeTolerance = 10 * cast(s64, ClockRate)

// A place of the file, and the time of the pictures there.
private struct ClockNode
{
    position: u64
    time:     s64      // On the timeline of the reader.
    raw:      u64      // The 33-bit counter there, when `isStated`.
    isStated: bool     // A picture stated its time. Otherwise it follows from the position.
}

// The picture found for a time.
struct NearbyPicture
{
    #[Swag.View]
    part:     maybe *StreamIndex     // The part around it, which decodes it.
    rank:     u64     // In that part.
    position: u64     // A packet shortly before it in the file.
    raw:      u64     // Its 33-bit presentation time.
    time:     s64     // On the timeline of the reader, as far as the file tells.
}

// Reads a long stream around a time, before the index reaches it.
#[Swag.NoCopy]
struct NearbyIndex
{
    nodes:  Array!{ClockNode}     // In the order of the file. The first one belongs to the index, the last one to the end.
    #[Swag.Owns]
    part:   maybe *StreamIndex
    end:    u64     // Where the part ends in the file.
    origin: s64     // From the timeline of the part to that of the reader.
}

impl NearbyIndex
{
    mtd opDrop()
        where ends .part
        where drops StreamIndex
    {
        .releasePart()
    }

    private mtd releasePart()
        where ends .part
        where drops StreamIndex
    {
        if .part
        {
            Memory.delete(.part)
            .part = null
        }
    }

    // Finds the picture shown at `wanted` clock ticks. `index` covers the beginning of `source`, and
    // `duration` is what the reader states for the whole stream.
    mtd find(source: *ByteSource, index: *const StreamIndex, wanted, duration: s64, cancel: maybe *u32)->NearbyPicture fail
        where ends .nodes
        where ends .part
        where drops StreamIndex
        where result from .part
        where waits
    {
        try .placeEnds(source, index, duration)
        if not .covers(wanted, source.size())
        {
            let place = try .locate(source, index, wanted, cancel)
            try .readPart(source, index, wanted, place, cancel)
        }

        let part = unwrap .part
        let rank = Math.min(part.frameAtTime(cast(f64, wanted - .origin) / cast(f64, ClockRate)), part.info.frameCount - 1)
        let mark = part.markAt(part.video.presentationTimeAtRank(rank))
        return {part, rank, part.layout.packetBefore(mark.offset), mark.raw(), mark.time + .origin}
    }

    // Puts a node at the end of the index and one at the end of the file.
    private mtd placeEnds(source: *ByteSource, index: *const StreamIndex, duration: s64) fail
    {
        let mark     = index.marks.back()
        let position = index.layout.packetBefore(mark.offset)
        while not .nodes.isEmpty() and .nodes[0].position <= position
        {
            .nodes.removeAtOrdered(0)
        }

        .nodes.insertAt(0, {position, mark.time, mark.raw(), true})
        if .nodes.count > 1
        {
            return
        }

        let size = source.size()
        var last = ClockNode{position: size, time: Math.max(duration, mark.time)}
        let tail = size - Math.min(ProbeBytes, size - position)
        let raw  = try .lastTime(source, index, tail, size)
        if raw.isStated
        {
            let time = follow(ref .nodes[0], raw.value, last.time - mark.time)
            last = {size, time.isPlausible ? time.value : last.time, raw.value, true}
        }

        .nodes.add(last)
    }

    // Returns the time that `raw` stands for after `node`, whose distance is about `expected`.
    //
    // The counter wraps every 26.5 hours. It says nothing when the clock broke in between, which shows
    // when the distance is far from the expected one.
    private func follow(node: *const ClockNode, raw: u64, expected: s64)->struct { value: s64, isPlausible: bool }
    {
        if not node.isStated
        {
            return {0, false}
        }

        let turns    = expected / ClockModulo
        var distance = (cast(s64, raw) - cast(s64, node.raw)) + turns * ClockModulo
        while distance - expected > ClockModulo / 2
        {
            distance -= ClockModulo
        }

        while expected - distance > ClockModulo / 2
        {
            distance += ClockModulo
        }

        let size    = Math.abs(expected)
        let isClose = Math.abs(distance - expected) <= TimeTolerance
        let isUsual = (distance >= 0) == (expected >= 0) and
                      Math.abs(distance) >= size / RateTolerance and
                      Math.abs(distance) <= size * RateTolerance
        return {node.time + distance, isClose or isUsual}
    }

    private mtd const probe(source: *ByteSource, index: *const StreamIndex, position, end: u64)->struct { value: u64, position: u64, isStated: bool } fail
    {
        let framing = index.framing
        let start   = framing.start + (Math.max(position, framing.start) - framing.start) / framing.stride * framing.stride
        var packets = PacketReader{framing: framing, storedSize: Math.min(end, start + ProbeBytes), position: start, chunkBytes: ProbeChunkBytes}
        var payload: PayloadReader
        let pid = index.layout.lastPid()
        for
        {
            let next = try packets.next(source)
            if not next.hasPacket
            {
                break
            }

            let packet = next.packet
            var span: PayloadSpan
            if packet.pid == pid and
               payload.accept(ref packet, packets.resyncs, ref span) and
               span.startsUnit and
               span.hasTime
            {
                return {span.time, packet.position, true}
            }
        }

        return {0, start, false}
    }

    private mtd const lastTime(source: *ByteSource, index: *const StreamIndex, start, end: u64)->struct { value: u64, isStated: bool } fail
    {
        var result: #returntype
        var place = start
        while place < end
        {
            let found = try .probe(source, index, place, end)
            if not found.isStated
            {
                break
            }

            // The packets of one picture are left behind at once: only the last time matters.
            result = {found.value, true}
            place  = Math.max(found.position + index.framing.stride, place + (end - place) / 4)
        }

        return result
    }

    // Returns the last place known to come at or before `wanted`, close to it.
    private mtd locate(source: *ByteSource, index: *const StreamIndex, wanted: s64, cancel: maybe *u32)->u64 fail
    {
        const MaxProbes = 40_u32

        var at = 0_u64
        while at + 2 < .nodes.count and .nodes[at + 1].time <= wanted
        {
            at += 1
        }

        for step in MaxProbes
        {
            try checkCancelled(cancel)
            let low  = .nodes[at]
            let high = .nodes[at + 1]
            let gap  = high.position - low.position
            if gap <= CloseBytes or (low.isStated and wanted - low.time <= CloseTicks)
            {
                break
            }

            // The bytes between two places are spread evenly over their time, or nearly so.
            // Halving makes up for a stream that is not.
            let span  = Math.max(high.time - low.time, 1)
            let share = step % 3 == 2 ? 0.5 : Math.clamp(cast(f64, wanted - low.time - CloseTicks / 2) / cast(f64, span), 0.02, 0.98)
            let place = low.position + cast(u64, cast(f64, gap) * share)
            let found = try .probe(source, index, place, high.position)
            if found.isStated and found.position >= high.position
            {
                break
            }

            let node = .placeProbe(at, Math.max(found.position, low.position + 1), found.value, found.isStated)
            .nodes.insertAt(at + 1, node)
            .orderAround(at + 1)
            if node.time <= wanted
            {
                at += 1
            }
        }

        return .nodes[at].position
    }

    // Returns the node of a probe between the ones at `at` and `at + 1`. Its time continues the nearest
    // stated ones when it can, for the times of the others are only as good as the byte rate is even.
    private mtd const placeProbe(at, position, raw: u64, isStated: bool)->ClockNode
    {
        let low      = .nodes[at]
        let high     = .nodes[at + 1]
        let share    = cast(f64, position - low.position) / cast(f64, high.position - low.position)
        let expected = cast(s64, cast(f64, high.time - low.time) * share)
        var result   = ClockNode{position, low.time + expected, raw, isStated}
        if not isStated
        {
            return result
        }

        var first = at
        var last  = at + 1
        while first and not .nodes[first].isStated
        {
            first -= 1
        }

        while last + 1 < .nodes.count and not .nodes[last].isStated
        {
            last += 1
        }

        // Around a clock break, only one of the two neighbors tells the time.
        let after  = follow(ref .nodes[first], raw, result.time - .nodes[first].time)
        let before = follow(ref .nodes[last], raw, result.time - .nodes[last].time)
        if after.isPlausible and (not before.isPlausible or Math.abs(after.value - result.time) <= Math.abs(before.value - result.time))
        {
            result.time = after.value
        }
        else if before.isPlausible
        {
            result.time = before.value
        }

        result.time = Math.clamp(result.time, .nodes[first].time, .nodes[last].time)
        return result
    }

    // Moves the estimated times around a stated one, which come after it or before it otherwise.
    private mtd orderAround(at: u64)
    {
        let time = .nodes[at].time
        for index in at where not .nodes[index].isStated
        {
            .nodes[index].time = Math.min(.nodes[index].time, time)
        }

        for index in at + 1 until .nodes.count where not .nodes[index].isStated
        {
            .nodes[index].time = Math.max(.nodes[index].time, time)
        }
    }

    private mtd const covers(wanted: s64, size: u64)->bool
    {
        if not .part
        {
            return false
        }

        // The pictures around the end can lack some that are stored after it.
        let margin = .end == size ? 0_s64 : CloseTicks
        return wanted >= .origin + .part.video.presentationTimeAtRank(0) and
               (.end == size or wanted < .origin + .part.duration - margin)
    }

    // Indexes the part of the file around `place` that shows `wanted`.
    private mtd readPart(source: *ByteSource, index: *const StreamIndex, wanted: s64, place: u64, cancel: maybe *u32) fail
    {
        let size  = source.size()
        let first = ref .nodes[0]
        let last  = ref .nodes[.nodes.count - 1]
        let rate  = cast(f64, last.position - first.position) / cast(f64, Math.max(last.time - first.time, 1))
        let pace  = Math.min(cast(u64, rate * cast(f64, 2 * CloseTicks)), MaxPart / 16)

        var before = pace + PartMargin
        var after  = 2 * pace + PartMargin
        var problem: Swag.Error
        for
        {
            try checkCancelled(cancel)
            let start = place - Math.min(before, place)
            let end   = size - place > after ? place + after : size
            problem.reset()
            catch .indexPart(source, index, start, end, cancel) into problem
            if problem.isEmpty() and .covers(wanted, size)
            {
                return
            }

            let isLate = problem.isEmpty() and wanted >= .origin + .part!.video.presentationTimeAtRank(0)
            let isAll  = not start and end == size
            if isAll or before + after > MaxPart
            {
                break
            }

            // Pictures shown before the time are missing in front, or the ones around it behind.
            if not isLate
            {
                before *= PartGrowth
            }

            if isLate or not problem.isEmpty()
            {
                after *= PartGrowth
            }
        }

        // The nearest picture is better than none.
        try problem.raise()
    }

    private mtd indexPart(source: *ByteSource, index: *const StreamIndex, start, end: u64, cancel: maybe *u32) fail
    {
        .releasePart()
        let part = Memory.new!{StreamIndex}()
        defer #fail Memory.delete(part)
        part.begin = start
        part.limit = end
        try part.build(source, isPrefix: true, options: {program: index.number, pictureOnly: true}, cancel: cancel)

        // The part has a timeline of its own, which starts at its first picture.
        let mark     = part.marks[0]
        let position = part.layout.packetBefore(mark.offset)
        var at       = 0_u64
        while at + 2 < .nodes.count and .nodes[at + 1].position <= position
        {
            at += 1
        }

        let node = .placeProbe(at, Math.clamp(position, .nodes[at].position, .nodes[at + 1].position), mark.raw(), true)
        .origin = node.time - mark.time
        .part   = part
        .end    = end
    }
}
