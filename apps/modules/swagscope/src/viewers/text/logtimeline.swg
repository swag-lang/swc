#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.PlainText

using Core

// A half-open range of event times, in milliseconds. An empty range stands for every time.
#[Swag.Operators(opEquals)]
struct LogTimeRange
{
    start: u64
    end:   u64
}

impl LogTimeRange
{
    mtd const isEmpty()->bool => .end <= .start

    mtd const contains(time: u64)->bool => time >= .start and time < .end
}

// Events of one period, by what they report.
struct LogBucket
{
    errors:   u32
    warnings: u32
    others:   u32
}

impl LogBucket
{
    mtd const total()->u32 => .errors + .warnings + .others
}

// How many events of a severity group fall in each period of a time range.
//
// The number of periods is bounded whatever the range: their width is the shortest usual duration
// that covers it. Events without a time are counted apart, never spread over the periods.
struct LogTimeline
{
    start:    u64
    width:    u64     // Milliseconds of one period, or zero without a placed event.
    buckets:  Array!{LogBucket}
    maximum:  u32
    unplaced: u64
}

impl LogTimeline
{
    const MaxBuckets = 72_u64

    // Counts the events of `group` inside `range`, in periods no shorter than `minimumWidth`.
    func build(events: [..] const LogEvent, group: LogGroup, range: LogTimeRange, minimumWidth = 1_u64)->LogTimeline
    {
        var result: #returntype
        var span = range
        if range.isEmpty()
        {
            span = {NoLogTime, 0}
            for ref event in events where event.isIn(group)
            {
                if event.time == NoLogTime
                {
                    result.unplaced += 1
                    continue
                }

                span.start = Math.min(span.start, event.time)
                span.end   = Math.max(span.end, event.time + 1)
            }

            if span.isEmpty()
            {
                return result
            }
        }

        result.width = periodFor(span, minimumWidth)
        result.start = span.start - span.start % result.width
        result.buckets.resize((span.end - result.start + result.width - 1) / result.width)
        for ref event in events where event.isIn(group) and span.contains(event.time)
        {
            let bucket = ref result.buckets[(event.time - result.start) / result.width]
            switch event.severity
            {
            case .Error, .Fatal: bucket.errors += 1
            case .Warning:       bucket.warnings += 1
            default:             bucket.others += 1
            }

            result.maximum = Math.max(result.maximum, bucket.total())
        }

        return result
    }

    // Returns the shortest usual duration that covers `span` with at most `MaxBuckets` periods.
    private func periodFor(span: LogTimeRange, minimumWidth: u64)->u64
    {
        const Second = 1000_u64
        const Minute = 60 * Second
        const Hour   = 60 * Minute
        const Day    = 24 * Hour
        const Usual  = [1_u64, 2, 5, 10, 20, 50, 100, 200, 500,
                        Second, 2 * Second, 5 * Second, 10 * Second, 15 * Second, 30 * Second,
                        Minute, 2 * Minute, 5 * Minute, 10 * Minute, 15 * Minute, 30 * Minute,
                        Hour, 2 * Hour, 3 * Hour, 6 * Hour, 12 * Hour,
                        Day, 2 * Day, 7 * Day, 14 * Day, 28 * Day]

        func covers(span: LogTimeRange, width: u64)->bool => (span.end - 1) / width - span.start / width < MaxBuckets

        for width in Usual where width >= minimumWidth and covers(span, width)
        {
            return width
        }

        var width = 56 * Day
        while not covers(span, width)
        {
            width *= 2
        }

        return width
    }

    // Returns the period that holds `time`, or `U64.Max` outside the timeline.
    mtd const indexAt(time: u64)->u64
    {
        if not .width or time < .start
        {
            return Swag.U64.Max
        }

        let index = (time - .start) / .width
        return index < .buckets.count ? index : Swag.U64.Max
    }

    mtd const rangeOf(index: u64)->LogTimeRange => {.start + index * .width, .start + (index + 1) * .width}

    // Returns the nearest period with events on one side of `index`, or `U64.Max`. An index outside
    // the timeline stands before its first period, or after its last one when going back.
    mtd const occupiedFrom(index: u64, forward: bool)->u64
    {
        if forward
        {
            for next in (index < .buckets.count ? index + 1 : 0_u64) until .buckets.count where .buckets[next].total()
            {
                return next
            }

            return Swag.U64.Max
        }

        let end = Math.min(index, .buckets.count)
        for back in 1 to end where .buckets[end - back].total()
        {
            return end - back
        }

        return Swag.U64.Max
    }
}
