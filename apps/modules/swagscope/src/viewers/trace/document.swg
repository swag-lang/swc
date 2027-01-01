#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Trace

using Core, Core.Errors

const NoIndex        = Swag.U32.Max
const OverviewBins   = 512_u32
const NameColorCount = 4_u32

struct Event
{
    start, end: f64     // Microseconds on the trace clock, then relative to Document.origin.
    name:       u32
    frame:      s64 = -1
    own:        f64
    covered:    f64
    value:      f64 = Swag.F64.NaN     // Counter samples carry a value. Other events have none.
    row:        u32
    parent:     u32 = NoIndex
    child:      u32 = NoIndex
    sibling:    u32 = NoIndex
    argsOffset, argsSize: u32
    clockIndex: u32 = NoIndex
    flowNode:   u32 = NoIndex
    wait, isFrame, gpuWork, submissionEnd: bool
}

func eventLimit()->u64 => Hardware.itemShare(5_000_000_u64, #sizeof(Event))

impl Event
{
    mtd shiftOrigin(origin: f64)
    {
        .start   -= origin
        .end     -= origin
        .own     = .end - .start
        .covered = .start
    }
}

struct EventArgument
{
    name, value: String
}

struct Location
{
    track: u32 = NoIndex
    event: u32 = NoIndex
}

struct Row
{
    events: Array!{u32}
}

enum TrackRole
{
    Opening
    Frame
    Queue
    Thread
    Named
    Counter
}

struct Track
{
    label, group, id:   String
    sourceKey:          u64
    process:            u32
    isFrame, hasFrames: bool
    role:               TrackRole = .Thread
    palette:            u32
    events:             Array!{Event}
    rows:               Array!{Row}
    frameEnds:          Array!{f64}
    counter:            CounterSeries
}

struct Document
{
    names:       Array!{String}
    tracks:      Array!{Track}
    nameColors:  Array!{u32}
    frameClocks: Array!{FrameClock}
    frameStats:  FrameStatsIndex
    flows:       FlowIndex
    arguments:   Array!{u8}
    overview:    [OverviewBins] f32
    count:       u64
    origin:      f64
    duration:    f64
}

private struct OccupiedRow
{
    end: f64
    row: u32
}

impl Track
{
    mtd const displayDetail()->String
    {
        if .role == .Counter
        {
            return .counter.unit.isEmpty() ? String.from(texts().ui_CounterSeries) : .counter.unit
        }

        if .id.isEmpty()
        {
            return {}
        }

        switch .role
        {
        case .Thread: return Format.toString(texts().ui_TrackId, .id)
        case .Queue:  return Format.toString(texts().ui_QueueId, .id)
        default:      return {}
        }
    }

    private mtd const canIndexInOneRow()->bool fail
    {
        var previousStart = Swag.F64.NegInf
        var previousEnd   = Swag.F64.NegInf
        for ref event, index in .events
        {
            if not (index & 4095)
            {
                try checkCancelled()
            }

            // Equal starts may reorder by duration, even when one event is instantaneous.
            if event.start <= previousStart or event.start < previousEnd
            {
                return false
            }

            previousStart = event.start
            previousEnd   = event.end
        }

        return true
    }

    mtd index(origin: f64) fail
        where ends .rows
        where ends .frameEnds
    {
        if not .isFrame and try .canIndexInOneRow()
        {
            // Ordered disjoint spans never need a heap or parent links.
            var row: Row
            row.events.resize(.events.count)
            for ref event, index in .events
            {
                if not (index & 4095)
                {
                    try checkCancelled()
                }

                event.shiftOrigin(origin)
                event.row         = 0
                row.events[index] = cast(u32, index)
            }

            .rows.add(#move row)
            return
        }

        .events.sort(func(a, b)
        {
            if a.start != b.start
            {
                return a.start < b.start ? -1 : 1
            }

            if a.end != b.end
            {
                return a.end > b.end ? -1 : 1
            }

            return 0
        })

        if .isFrame
        {
            .rows.add(Row{})
            .frameEnds.reserve(.events.count)
        }

        var frameEnd: f64
        var occupied = PriorityQueue!{OccupiedRow}.create(func(a, b) => a.end < b.end ? -1 : a.end > b.end ? 1 : 0)
        var free     = PriorityQueue!{u32}.create(func(a, b) => deref a < deref b ? -1 : deref a > deref b ? 1 : 0)
        var parents, lastChild: Array!{u32}
        lastChild.resize(.events.count)
        for ref event, index in .events
        {
            if not (index & 4095)
            {
                try checkCancelled()
            }

            event.shiftOrigin(origin)

            if .isFrame
            {
                // Frame spans share one row even when they overlap. Search their running maximum.
                event.row = 0
                .rows[0].events.add(cast(u32, index))
                frameEnd = Math.max(frameEnd, event.end)
                .frameEnds.add(frameEnd)
            }
            else
            {
                // Other rows never overlap themselves, so their ending times can be searched directly.
                while occupied.count and occupied.peekPtr().end <= event.start
                {
                    free.push(occupied.pop().row)
                }

                let row = free.count ? free.pop() : cast(u32, .rows.count)
                if row == .rows.count
                {
                    .rows.add(Row{})
                }

                event.row = row
                .rows[row].events.add(cast(u32, index))
                occupied.push({end: event.end, row: row})
            }

            while parents.count
            {
                let parent = ref .events[parents.back()]
                if parent.end >= event.end and
                   parent.end > event.start and
                   (parent.start < event.start or parent.end > event.end)
                {
                    event.parent   = parents.back()
                    parent.own     -= Math.max(0.0, event.end - Math.max(parent.covered, event.start))
                    parent.covered = Math.max(parent.covered, event.end)
                    if parent.child == NoIndex
                    {
                        parent.child = cast(u32, index)
                    }
                    else
                    {
                        .events[lastChild[event.parent]].sibling = cast(u32, index)
                    }

                    lastChild[event.parent] = cast(u32, index)
                    break
                }

                parents.removeBack()
            }

            if event.end > event.start
            {
                parents.add(cast(u32, index))
            }
        }
    }

    mtd const firstEndingAt(row: u32, time: f64, first = 0_u64)->u64
    {
        let indexes = ref .rows[row].events
        var low     = first
        var high    = indexes.count
        while low < high
        {
            let middle = low + (high - low) / 2
            let end    = .isFrame ? .frameEnds[middle] : .events[indexes[middle]].end
            if end < time
            {
                low = middle + 1
            }
            else
            {
                high = middle
            }
        }

        return low
    }

    mtd const selfTime(index: u32)->f64 => Math.max(0.0, .events[index].own)
}

impl Document
{
    mtd const contains(location: Location)->bool
    {
        return location.track < .tracks.count and location.event < .tracks[location.track].events.count
    }

    mtd const event(location: Location)->*const Event => ref .tracks[location.track].events[location.event]

    mtd const eventName(location: Location)->string => .names[.event(location).name]

    mtd const eventArguments(location: Location)->Array!{EventArgument} fail
    {
        var result: #returntype
        let event = .event(location)
        if not event.argsSize
        {
            return result
        }

        let start = cast(u64, event.argsOffset)
        let bytes = .arguments[start until start + event.argsSize]
        var reader: Serialization.Read.Json
        let nodes = try reader.indexValues(bytes, 4096)
        for node in nodes where node.parent == 0
        {
            try reader.startRead(bytes[node.keyStart until node.keyEnd])
            let name = try reader.readNative!{String}()
            let raw  = bytes[node.start until node.end]
            var value: String
            if node.kind == .String
            {
                try reader.startRead(raw)
                value = try reader.readNative!{String}()
            }
            else
            {
                value = cast(string, raw)
            }

            result.add({name: name, value: value})
        }

        return result
    }

    mtd finish() fail
        where ends .tracks
    {
        try checkCancelled()
        if not .count
        {
            return
        }

        var first = Swag.F64.Inf
        var last  = Swag.F64.NegInf
        for ref track in .tracks
        {
            var frameCount: u64
            for ref event in track.events
            {
                first      = Math.min(first, event.start)
                last       = Math.max(last, event.end)
                frameCount += event.isFrame ? 1 : 0
            }

            track.hasFrames = frameCount != 0
            track.isFrame   = track.hasFrames and frameCount == track.events.count
            if track.isFrame
            {
                track.role = .Frame
            }
        }

        .origin   = first
        .duration = Math.max(0.001, last - first)
        var ranks: HashTable!{u32, TrackRole}
        var index = .tracks.count
        while index
        {
            index -= 1
            let track = ref .tracks[index]
            if not track.events.count
            {
                .tracks.removeAt(index)
                continue
            }

            if let rank = ranks.tryFind(track.process)
            {
                if cast(u32, track.role) < cast(u32, rank.value)
                {
                    rank.value = track.role
                }
            }
            else
            {
                ranks.add(track.process, track.role)
            }
        }

        .tracks.sort(func|ranks = ref ranks|(a, b)
        {
            let rank = cast(u32, ranks[a.process]) <=> cast(u32, ranks[b.process])
            if rank
            {
                return rank
            }

            if a.process != b.process
            {
                return a.process < b.process ? -1 : 1
            }

            if a.role != b.role
            {
                return cast(u32, a.role) <=> cast(u32, b.role)
            }

            if a.label.isEmpty() != b.label.isEmpty()
            {
                return a.label.isEmpty() ? 1 : -1
            }

            let name = Utf8.compare(a.label, b.label, .Latin1NoCase)
            if name
            {
                return name
            }

            if a.role == .Thread
            {
                let left  = catch StrConv.toU64(a.id) orelse Swag.U64.Max
                let right = catch StrConv.toU64(b.id) orelse Swag.U64.Max
                if left != right
                {
                    return left <=> right
                }
            }

            return Utf8.compare(a.id, b.id)
        })

        var difference: [OverviewBins + 1] s32
        var samples:    [OverviewBins] u32
        let scale           = cast(f64, OverviewBins) / .duration
        var previousProcess = NoIndex
        var palette         = 3_u32
        for ref track in .tracks
        {
            try checkCancelled()
            try track.index(first)
            if track.role == .Counter
            {
                try track.indexCounter()
            }

            if track.label.isEmpty()
            {
                track.label = Format.toString(texts().ui_Track, track.id)
            }

            if track.process != previousProcess
            {
                if track.role == .Thread or track.role == .Named
                {
                    palette = palette % 3 + 1
                }

                previousProcess = track.process
            }

            switch track.role
            {
            case .Opening: track.palette = 0
            case .Frame:   track.palette = 2
            case .Queue:   track.palette = 3
            case .Counter: track.palette = Hash.hash32(track.label) % NameColorCount
            default:       track.palette = palette
            }

            for ref event in track.events
            {
                let startBin = Math.min(OverviewBins - 1, cast(u32, event.start * scale))
                if track.role == .Counter
                {
                    if Math.isFinite(event.value)
                    {
                        samples[startBin] += 1
                    }
                }
                else if not event.wait
                {
                    let endBin = Math.min(OverviewBins - 1, cast(u32, event.end * scale))
                    difference[startBin]   += 1
                    difference[endBin + 1] -= 1
                }
            }
        }

        try .indexFrameStats()

        var active: s32
        var peak:   f32
        for index in OverviewBins
        {
            active += difference[index]
            .overview[index] = Math.sqrt(cast(f32, active))
            peak   = Math.max(peak, .overview[index])
        }

        // Counter-only files show the density of recorded samples in the overview.
        if not peak
        {
            for count, index in samples
            {
                .overview[index] = Math.sqrt(cast(f32, count))
                peak = Math.max(peak, .overview[index])
            }
        }

        for ref height in .overview where peak > 0
        {
            deref height /= peak
        }
    }
}

struct Builder
{
    document:   Document
    dictionary: HashTable!{String, u32}
    trackIds:   HashTable!{u64, u32}
}

impl Builder
{
    mtd intern(name: string)->u32
        where ends .document.nameColors
        where ends .document.names
        where ends .dictionary
    {
        let key = String.from(name)
        if let prior = .dictionary.tryFind(key)
        {
            return prior.value
        }

        let index = cast(u32, .document.names.count)
        .dictionary.add(key, index)
        .document.names.add(key)
        .document.nameColors.add(Hash.hash32(name) % NameColorCount)
        return index
    }

    mtd track(key: u64, process: u32, trackId: string)->u32
        where ends .document.tracks
        where ends .trackIds
    {
        if let prior = .trackIds.tryFind(key)
        {
            return prior.value
        }

        let index = cast(u32, .document.tracks.count)
        .trackIds.add(key, index)
        .document.tracks.add(Track{id: String.from(trackId), sourceKey: key, process: process})
        return index
    }

    mtd add(track: u32, event: Event) fail
        where ends .document.tracks
    {
        if .document.count >= eventLimit()
        {
            fail UnsupportedFormatError{texts().err_TooManyEvents}
        }

        .document.tracks[track].events.add(event)
        .document.count += 1
    }
}

func checkCancelled() fail
{
    if Swag.isCancelled()
    {
        fail File.SnapshotCopyCancelledError{}
    }
}
