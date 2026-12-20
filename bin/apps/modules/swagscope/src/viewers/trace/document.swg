#global internal
#global namespace Viewers.Trace

using Core, Core.Errors

const NoIndex      = Swag.U32.Max
const EventLimit   = 5_000_000_u64
const OverviewBins = 512_u32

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
    wait:       bool
}

struct EventArgument
{
    name, value: String
}

struct FrameBounds
{
    start, end: f64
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
}

struct Track
{
    label, group, id: String
    process:          u32
    firstRow:         u32
    isFrame:          bool
    role:             TrackRole = .Thread
    palette:          u32
    events:           Array!{Event}
    rows:             Array!{Row}
}

struct DisplayRow
{
    track, row: u32     // NoIndex identifies the group heading before a track.
    top, units: u32     // Offset and height in layout units, independent of the window scale.
}

struct Document
{
    names:    Array!{String}
    tracks:   Array!{Track}
    frames:   HashTable!{s64, Location}
    gpuBounds: HashTable!{s64, FrameBounds}
    arguments: Array!{u8}
    rows:     Array!{DisplayRow}
    overview: [OverviewBins] f32
    count:    u64
    origin:   f64
    duration: f64
    contentUnits: u32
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

    mtd index(origin: f64)
    {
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

        var occupied = PriorityQueue!{OccupiedRow}.create(func(a, b) => a.end < b.end ? -1 : a.end > b.end ? 1 : 0)
        var free     = PriorityQueue!{u32}.create(func(a, b) => deref a < deref b ? -1 : deref a > deref b ? 1 : 0)
        var parents, lastChild: Array!{u32}
        lastChild.resize(.events.count)
        for ref event, index in .events
        {
            event.start   -= origin
            event.end     -= origin
            event.own     = event.end - event.start
            event.covered = event.start

            // A row never overlaps itself, so its ending times can be searched directly.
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

    mtd const firstEndingAt(row: u32, time: f64)->u64
    {
        let indexes = ref .rows[row].events
        var low     = 0_u64
        var high    = indexes.count
        while low < high
        {
            let middle = low + (high - low) / 2
            if .events[indexes[middle]].end < time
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
            let raw = bytes[node.start until node.end]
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

    mtd const rowAt(position: f32)->u64
    {
        var low = 0_u64
        var high = .rows.count
        while low < high
        {
            let middle = low + (high - low) / 2
            let row = ref .rows[middle]
            if cast(f32, row.top + row.units) <= position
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

    mtd finish() fail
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
            for ref event in track.events
            {
                first = Math.min(first, event.start)
                last  = Math.max(last, event.end)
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

        var difference:    [OverviewBins + 1] s32
        let scale = cast(f64, OverviewBins) / .duration
        var previousProcess = NoIndex
        var palette = 3_u32
        for ref track, trackIndex in .tracks
        {
            try checkCancelled()
            track.index(first)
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

                if not track.group.isEmpty() and track.group != track.label
                {
                    .rows.add({cast(u32, trackIndex), NoIndex, .contentUnits, 2})
                    .contentUnits += 2
                }

                previousProcess = track.process
            }

            switch track.role
            {
            case .Opening: track.palette = 0
            case .Frame:   track.palette = 2
            case .Queue:   track.palette = 3
            default:       track.palette = palette
            }
            track.firstRow = cast(u32, .rows.count)
            for row in track.rows.count
            {
                let units = row ? 2_u32 : 4_u32
                .rows.add({cast(u32, trackIndex), cast(u32, row), .contentUnits, units})
                .contentUnits += units
            }

            for ref event, index in track.events
            {
                let startBin = Math.min(OverviewBins - 1, cast(u32, event.start * scale))
                let endBin   = Math.min(OverviewBins - 1, cast(u32, event.end * scale))
                if not event.wait
                {
                    difference[startBin]   += 1
                    difference[endBin + 1] -= 1
                }
                if event.frame >= 0 and track.isFrame and not .frames.tryFind(event.frame)
                {
                    .frames.add(event.frame, {cast(u32, trackIndex), cast(u32, index)})
                }
                else if event.frame >= 0 and track.role == .Queue
                {
                    if let bounds = .gpuBounds.tryFind(event.frame)
                    {
                        bounds.value.start = Math.min(bounds.value.start, event.start)
                        bounds.value.end   = Math.max(bounds.value.end, event.end)
                    }
                    else
                    {
                        .gpuBounds.add(event.frame, {event.start, event.end})
                    }
                }
            }
        }

        var active: s32
        var peak:   f32
        for index in OverviewBins
        {
            active += difference[index]
            .overview[index] = Math.sqrt(cast(f32, active))
            peak   = Math.max(peak, .overview[index])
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
    {
        let key = String.from(name)
        if let prior = .dictionary.tryFind(key)
        {
            return prior.value
        }

        let index = cast(u32, .document.names.count)
        .dictionary.add(key, index)
        .document.names.add(key)
        return index
    }

    mtd track(key: u64, process: u32, trackId: string)->u32
    {
        if let prior = .trackIds.tryFind(key)
        {
            return prior.value
        }

        let index = cast(u32, .document.tracks.count)
        .trackIds.add(key, index)
        .document.tracks.add(Track{id: String.from(trackId), process: process})
        return index
    }

    mtd add(track: u32, event: Event) fail
    {
        if .document.count >= EventLimit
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
