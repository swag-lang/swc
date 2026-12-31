#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Trace

using Core

enum RangeColumn: u32
{
    Event
    Track
    Occurrences
    Inclusive
    Self
}

const RangeColumns = [RangeColumn.Event, RangeColumn.Track, RangeColumn.Occurrences, RangeColumn.Inclusive, RangeColumn.Self]

struct RangeSort
{
    column:     RangeColumn = .Self
    descending: bool        = true
}

struct RangeAnalysisTrack
{
    track: u32
    label, group, id: String
}

struct RangeAnalysisRow
{
    first:               Location
    name:                String
    occurrences:         u64
    inclusiveUs, selfUs: f64
}

struct RangeAnalysisReport
{
    interval:            TraceInterval
    allVisible:          bool
    ready:               bool
    failed:              bool
    tracks:              Array!{RangeAnalysisTrack}
    rows:                Array!{RangeAnalysisRow}
    occurrences:         u64
    inclusiveUs, selfUs: f64
}

struct RangeAnalysisRequest
{
    interval:   TraceInterval
    allVisible: bool
    tracks:     Array!{u32}
    sort:       RangeSort
}

private func clippedSelf(track: *const Track, first: u32, start, end: f64)->f64 fail
{
    // The sibling chain is ordered by start. The next child can only add coverage to the right of edge.
    var edge  = start
    var child = first
    var time  = end - start
    var visited: u64
    while child != NoIndex and edge < end
    {
        if not (visited & 1023)
        {
            try checkCancelled()
        }

        let event = ref track.events[child]
        if event.start >= end
        {
            break
        }

        let left  = Math.max(edge, event.start)
        let right = Math.min(end, event.end)
        if right > left
        {
            time -= right - left
            edge = right
        }

        child   = event.sibling
        visited += 1
    }

    return Math.max(0.0, time)
}

func analyzeRange(document: *const Document, request: *const RangeAnalysisRequest)->RangeAnalysisReport fail
{
    var report = RangeAnalysisReport{interval: request.interval, allVisible: request.allVisible}
    for trackIndex in request.tracks
    {
        let track = ref document.tracks[trackIndex]
        report.tracks.add({trackIndex, track.label, track.group, track.id})
        var byName: HashTable!{u32, u32}
        for ref event, index in track.events
        {
            if not (index & 1023)
            {
                try checkCancelled()
            }

            // Track order is chronological. The end of the range is exclusive for instants.
            if event.start >= request.interval.endUs
            {
                break
            }

            let start = Math.max(event.start, request.interval.startUs)
            let end   = Math.min(event.end, request.interval.endUs)
            let span  = end > start
            if not span and (event.start != event.end or event.start < start)
            {
                continue
            }

            let inclusive = span ? end - start : 0.0
            let selfTime  = not span or event.child == NoIndex ? inclusive : try clippedSelf(track, event.child, start, end)
            var rowIndex: u32
            if let match = byName.tryFind(event.name)
            {
                rowIndex = match.value
            }
            else
            {
                rowIndex = cast(u32, report.rows.count)
                byName[event.name] = rowIndex
                report.rows.add({first: {trackIndex, cast(u32, index)}, name: document.names[event.name]})
            }

            let row = ref report.rows[rowIndex]
            row.occurrences    += 1
            row.inclusiveUs    += inclusive
            row.selfUs         += selfTime
            report.occurrences += 1
            report.inclusiveUs += inclusive
            report.selfUs      += selfTime
        }
    }

    try checkCancelled()
    let order = request.sort
    report.rows.sort(func|order, document|(a, b)
    {
        var comparison: s32
        switch order.column
        {
        case .Event:       comparison = Utf8.compare(a.name, b.name, .UnicodeNoCase)
        case .Track:       comparison = Utf8.compare(document.tracks[a.first.track].label, document.tracks[b.first.track].label, .UnicodeNoCase)
        case .Occurrences: comparison = a.occurrences <=> b.occurrences
        case .Inclusive:   comparison = a.inclusiveUs <=> b.inclusiveUs
        case .Self:        comparison = a.selfUs <=> b.selfUs
        }

        if comparison
        {
            return order.descending ? -comparison : comparison
        }

        return a.first.track == b.first.track ? a.first.event <=> b.first.event : a.first.track <=> b.first.track
    })

    try checkCancelled()
    report.ready = true
    return report
}
