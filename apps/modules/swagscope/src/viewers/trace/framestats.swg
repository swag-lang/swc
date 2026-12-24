#global internal
#global namespace Viewers.Trace

using Core

enum FrameGpuClock
{
    Unknown
    Calibrated
    Estimated
}

struct FrameClock
{
    kind:         FrameGpuClock
    deviationNs:  u64
    hasDeviation: bool
}

struct FrameTiming
{
    frameIndex:                      s64 = -1
    location:                        Location
    startUs, periodUs, durationUs:   f64
    submissionEnd:                   bool
    gpuStartUs, gpuEndUs, gpuBusyUs: f64
    gpuFirst, gpuCount, waitFirst, waitCount: u32
    clock:                           FrameClock
}

struct FrameLink
{
    sample:   u32
    location: Location
    startUs:  f64
}

struct UnlinkedWait
{
    location: Location
    startUs, endUs, coveredUntilUs: f64
}

struct FrameStatsIndex
{
    samples:       Array!{FrameTiming}
    byFrame:       HashTable!{s64, u32}
    ranked:        Array!{u32}
    gpu, waits:    Array!{FrameLink}
    unlinkedWaits: Array!{UnlinkedWait}
    peaks:         [OverviewBins] u32     // One-based sample index, so a zero bin has no period.
    periodCount:   u32
}

impl FrameStatsIndex
{
    mtd const quantile(fraction: f64)->maybe *const FrameTiming
    {
        if not .periodCount
        {
            return null
        }

        // Nearest rank uses a real frame for every summary, allowing it to be opened.
        let rank = cast(u32, Math.ceil(cast(f64, .periodCount) * fraction))
        return ref .samples[.ranked[.periodCount - rank]]
    }

    mtd const firstWaitAfter(startUs: f64)->u64
    {
        var low  = 0_u64
        var high = .unlinkedWaits.count
        while low < high
        {
            let middle = low + (high - low) / 2
            if .unlinkedWaits[middle].coveredUntilUs <= startUs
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

    mtd const overBudget(budgetUs: f64)->u32
    {
        var low: u32
        var high = .periodCount
        while low < high
        {
            let middle = low + (high - low) / 2
            if .samples[.ranked[middle]].periodUs > budgetUs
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
}

private func compareFrameLinks(a, b: FrameLink)->s32
{
    if a.sample != b.sample
    {
        return a.sample <=> b.sample
    }

    if a.startUs != b.startUs
    {
        return a.startUs <=> b.startUs
    }

    return a.location.track == b.location.track ? a.location.event <=> b.location.event : a.location.track <=> b.location.track
}

impl Document
{
    mtd const timing(frame: s64)->maybe *const FrameTiming
    {
        if let index = .frameStats.byFrame.tryFind(frame) where index.value != NoIndex
        {
            return ref .frameStats.samples[index.value]
        }

        return null
    }

    mtd const timingAt(location: Location)->maybe *const FrameTiming
    {
        // Samples retain track and event order independently of the period ranking.
        let samples = ref .frameStats.samples
        var low     = 0_u64
        var high    = samples.count
        while low < high
        {
            let middle = low + (high - low) / 2
            let entry  = ref samples[middle]
            if entry.location.track < location.track or
               (entry.location.track == location.track and entry.location.event < location.event)
            {
                low = middle + 1
            }
            else
            {
                high = middle
            }
        }

        if low < samples.count and
           samples[low].location.track == location.track and
           samples[low].location.event == location.event
        {
            return ref samples[low]
        }

        return null
    }

    mtd indexFrameStats() fail
    {
        let stats = ref .frameStats
        for ref track, trackIndex in .tracks where track.hasFrames
        {
            var previous = NoIndex
            for ref event, index in track.events
            {
                if not (index & 1023)
                {
                    try checkCancelled()
                }

                if not event.isFrame
                {
                    continue
                }

                let sample = cast(u32, stats.samples.count)
                if previous != NoIndex
                {
                    let prior       = ref stats.samples[previous]
                    let consecutive = event.frame < 0 or
                                      prior.frameIndex < 0 or
                                      (event.frame > prior.frameIndex and event.frame - prior.frameIndex == 1)
                    if consecutive and event.start > prior.startUs
                    {
                        prior.periodUs    = event.start - prior.startUs
                        stats.periodCount += 1
                        let bin  = Math.min(OverviewBins - 1, cast(u32, prior.startUs / .duration * OverviewBins))
                        let peak = stats.peaks[bin]
                        if not peak or stats.samples[peak - 1].periodUs < prior.periodUs
                        {
                            stats.peaks[bin] = previous + 1
                        }
                    }
                }

                if event.frame >= 0
                {
                    // Frame IDs reused by several lanes cannot identify a linked event globally.
                    if let known = stats.byFrame.tryFind(event.frame)
                    {
                        known.value = NoIndex
                    }
                    else
                    {
                        stats.byFrame[event.frame] = sample
                    }
                }

                let clock = event.clockIndex != NoIndex ? .frameClocks[event.clockIndex] : FrameClock{}
                stats.ranked.add(sample)
                stats.samples.add({frameIndex: event.frame, location: {cast(u32, trackIndex), cast(u32, index)},
                                   startUs: event.start, durationUs: event.end - event.start,
                                   submissionEnd: event.submissionEnd, clock: clock})
                previous = sample
            }
        }

        if stats.samples.isEmpty()
        {
            return
        }

        stats.ranked.sort(func|stats|(a, b)
        {
            let left  = ref stats.samples[a]
            let right = ref stats.samples[b]
            if left.periodUs != right.periodUs
            {
                return right.periodUs <=> left.periodUs
            }

            return left.startUs == right.startUs ? a <=> b : left.startUs <=> right.startUs
        })

        for ref track, trackIndex in .tracks
        {
            for ref event, index in track.events
            {
                if not (index & 1023)
                {
                    try checkCancelled()
                }

                if event.isFrame or event.end <= event.start or (not event.gpuWork and not event.wait)
                {
                    continue
                }

                if let sample = stats.byFrame.tryFind(event.frame) where sample.value != NoIndex
                {
                    let link = FrameLink{sample.value, {cast(u32, trackIndex), cast(u32, index)}, event.start}
                    if event.gpuWork
                    {
                        stats.gpu.add(link)
                    }
                    else
                    {
                        stats.waits.add(link)
                    }
                }
                else if event.wait and event.frame < 0
                {
                    stats.unlinkedWaits.add({{cast(u32, trackIndex), cast(u32, index)}, event.start, event.end, event.end})
                }
            }
        }

        stats.unlinkedWaits.sort(func(a, b)
        {
            return a.startUs == b.startUs ? a.endUs <=> b.endUs : a.startUs <=> b.startUs
        })
        var coveredUntil = Swag.F64.NegInf
        for ref wait, index in stats.unlinkedWaits
        {
            if not (index & 1023)
            {
                try checkCancelled()
            }

            coveredUntil        = Math.max(coveredUntil, wait.endUs)
            wait.coveredUntilUs = coveredUntil
        }

        stats.gpu.sort(ref compareFrameLinks)
        stats.waits.sort(ref compareFrameLinks)
        for ref link, index in stats.gpu
        {
            if not (index & 1023)
            {
                try checkCancelled()
            }

            let timing = ref stats.samples[link.sample]
            let pass   = .event(link.location)
            if not timing.gpuCount
            {
                timing.gpuFirst   = cast(u32, index)
                timing.gpuStartUs = pass.start
                timing.gpuEndUs   = pass.start
            }

            // Union of concurrent work across queues. Gaps contribute to extent only.
            timing.gpuBusyUs += Math.max(0.0, pass.end - Math.max(timing.gpuEndUs, pass.start))
            timing.gpuEndUs  = Math.max(timing.gpuEndUs, pass.end)
            timing.gpuCount  += 1
        }

        for ref link, index in stats.waits
        {
            if not (index & 1023)
            {
                try checkCancelled()
            }

            let timing = ref stats.samples[link.sample]
            if not timing.waitCount
            {
                timing.waitFirst = cast(u32, index)
            }

            timing.waitCount += 1
        }
    }
}
