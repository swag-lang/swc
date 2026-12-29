#global private

using Core, Core.Math, Core.Threading

const FeedCount   = 6
const ReplayTicks = 360_u32
const PausedFeed  = 4
const PauseStart  = 96_u32
const ResumeTick  = 216_u32
const FirstGap    = 48_u32
const GapTicks    = 4_u32
const ResumeGap   = 3_u32
const NoSample    = Swag.U32.Max
const Phases: [FeedCount] u32 = [0, 0, 1, 2, 3, 0]

struct Feed
{
    view:        RenderView
    previous:    TargetHandle     // The presenter keeps the last completed output here.
    pending:     ViewSubmission
    period:      u32
    phase:       u32
    maximumAge:  u32
    nextRefresh: u32
    drawnAt:     u32 = NoSample
    sampledAt:   u32 = NoSample
}

struct FeedCounts
{
    draws, missed, unavailable, stale, oldest: u32
}

func visible(index: u64, tick: u32)->bool => index != PausedFeed or tick < PauseStart or tick >= ResumeTick

// The main view always draws. Secondary slots go to due feeds whose current sample expires first.
func admit(feeds: [..] const Feed, tick: u32, fullRate: bool)->[FeedCount] bool
{
    var selected: #returntype
    selected[0] = true
    if fullRate
    {
        for index in 1 until FeedCount
        {
            selected[index] = visible(index, tick)
        }

        return selected
    }

    let slots = tick >= 240 and tick < 242 ? 0 : 2
    for _ in slots
    {
        var best: u64
        var deadline = NoSample
        for index in 1 until FeedCount where visible(index, tick) and not selected[index]
        {
            let feed = ref feeds[index]
            if tick < feed.nextRefresh or feed.pending.serial
            {
                continue
            }

            let expires = feed.sampledAt == NoSample ? feed.nextRefresh : feed.sampledAt + feed.maximumAge
            if expires < deadline
            {
                best     = index
                deadline = expires
            }
        }

        if not best
        {
            break
        }

        selected[best] = true
    }

    return selected
}

func replayCadence(gpu: IDevice, recording: maybe *RecordingDevice, fullRate, gaps: bool)->[FeedCount] FeedCounts fail
{
    var renderer = try Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    var world:   RenderWorld
    let periods: [FeedCount] u32 = [1, 4, 4, 4, 4, 12]
    var feeds:   [FeedCount] Feed
    var reports: [FeedCount] ViewSubmission
    defer
    {
        recording?.completeAll()
        for report in reports
        {
            discard catch report.waitForUses(gpu)
        }

        for ref feed in feeds where feed.view.target.isValid()
        {
            discard catch feed.pending.waitForUses(gpu)
            gpu.destroyTarget(feed.view.target)
            if feed.previous.isValid()
            {
                gpu.destroyTarget(feed.previous)
            }
        }
    }

    for ref feed, index in feeds
    {
        feed.period      = periods[index]
        feed.phase       = Phases[index]
        feed.maximumAge  = feed.period
        feed.nextRefresh = feed.phase
        feed.view        = {view: renderer.createView(),
                            camera: {distance: 4, halfHeight: 2, sceneRadius: 2},
                            target: try gpu.createTarget({width: 16, height: 16}),
                            settings: {neutralLighting: true, samples: 1}}
        feed.previous = try gpu.createTarget({width: 16, height: 16})
    }

    if recording
    {
        recording.holdQueues = true
    }
    else
    {
        // Warm the graphics pipelines outside the presentation timing.
        var warmup: [FeedCount] RenderView
        for feed, index in feeds
        {
            warmup[index] = feed.view
        }

        try renderer.renderViews(ref world, warmup, reports)
        for report in reports
        {
            try report.waitForUses(gpu)
        }
    }

    var result:  #returntype
    var graph:   TaskGraph
    var indices: [FeedCount] u64
    var resumedAt    = NoSample
    var cutSampledAt = NoSample
    var serial:  u64
    let start        = Time.monotonicTicks()
    let frequency    = Time.monotonicFrequency()
    for tick in ReplayTicks
    {
        if gaps and
           ((tick >= FirstGap and tick < FirstGap + GapTicks) or
            (tick >= ResumeTick and tick < ResumeTick + ResumeGap))
        {
            for feed, index in feeds where visible(index, tick) and tick % feed.period == feed.phase
            {
                result[index].missed += 1
            }

            continue
        }

        if recording
        {
            recording.completeAll()
            recording.batches.clear()
            recording.submissions.clear()
        }
        else
        {
            let due = start + cast(u64, tick) * frequency / 60
            let now = Time.monotonicTicks()
            if now < due
            {
                Threading.Thread.sleep(Time.Duration.fromSeconds(cast(f64, due - now) / frequency))
            }
        }

        // Promote the ticket's exact output and keep the last completed image while another draws.
        for ref feed, index in feeds where feed.pending.serial and try feed.pending.pollReady(gpu)
        {
            swap(ref feed.view.target, ref feed.previous)
            if visible(index, tick)
            {
                let stamp = feed.pending.simulationTick
                Swag.require(stamp.known and stamp.value < tick)
                feed.sampledAt = cast(u32, stamp.value)
            }

            feed.pending = {}
        }

        if tick == PauseStart
        {
            feeds[PausedFeed].sampledAt = NoSample
        }

        if tick >= ResumeTick and resumedAt == NoSample and not feeds[PausedFeed].pending.serial
        {
            resumedAt = tick
            let feed = ref feeds[PausedFeed]
            try renderer.resetView(feed.view.view)
            feed.view.camera.yaw      = Angle.fromDegrees(90)
            feed.view.camera.target.x += 32
            feed.drawnAt              = NoSample
            feed.sampledAt            = NoSample
            feed.nextRefresh          = tick
        }

        graph.reset()
        var count    = 0_u32
        var views:   [FeedCount] RenderView
        var timings: [FeedCount] RenderViewTiming
        let selected = admit(feeds, tick, fullRate)
        for ref feed, index in feeds where visible(index, tick)
        {
            let stats = ref result[index]
            if feed.sampledAt == NoSample
            {
                stats.unavailable += 1
            }
            else
            {
                let age = tick - feed.sampledAt
                stats.oldest = max(stats.oldest, age)
                stats.stale  += age > feed.maximumAge ? 1 : 0
            }

            let offset = (tick + feed.period - feed.phase) % feed.period
            if not selected[index] or feed.pending.serial
            {
                stats.missed += offset == 0 ? 1 : 0
                continue
            }

            let sinceDraw = feed.drawnAt == NoSample ? 0 : tick - feed.drawnAt
            let seconds   = cast(f32, sinceDraw) / 60
            timings[count]              = {seconds, seconds}
            views[count]                = feed.view
            views[count].timing         = ref timings[count]
            views[count].simulationTick = {tick, true}
            indices[count]              = index
            count                       += 1
            feed.drawnAt                = tick
            feed.nextRefresh            = tick + feed.period - offset
            stats.draws                 += 1
        }

        if count
        {
            discard try renderer.scheduleViews(ref graph, ref world, views[until count], reports[until count])
            try graph.run()
            for report, index in reports[until count]
            {
                Swag.require(report.status == .Submitted and report.serial > serial)
                feeds[indices[index]].pending = report
                serial = report.serial
            }
        }

        let sampled = feeds[PausedFeed].sampledAt
        if resumedAt != NoSample and cutSampledAt == NoSample and sampled != NoSample
        {
            Swag.require(sampled >= resumedAt)
            if recording
            {
                Swag.require(sampled == tick - 1)
            }

            cutSampledAt = tick
        }
    }

    Swag.require(resumedAt != NoSample and cutSampledAt != NoSample)
    if recording
    {
        Swag.require(resumedAt == ResumeTick + (gaps ? ResumeGap : 0))
        Swag.require(cutSampledAt <= resumedAt + (gaps ? 3 : 1))
    }

    return result
}

func reportCadence(full, cadence: [FeedCount] FeedCounts, recording, gaps: bool)
{
    let labels: [FeedCount] string = ["Main", "Monitor 1", "Monitor 2", "Monitor 3", "Monitor 4", "Map"]
    Swag.require(full[0].unavailable < ReplayTicks and cadence[0].unavailable < ReplayTicks)
    if recording
    {
        let skipped = gaps ? GapTicks + ResumeGap : 0
        let wakes   = ReplayTicks - skipped
        let oldest  = gaps ? GapTicks + 1 : 1
        Swag.require(full[0].draws == wakes and cadence[0].draws == wakes)
        Swag.require(full[0].missed == skipped and cadence[0].missed == skipped)
        Swag.require(full[0].oldest == oldest and cadence[0].oldest == oldest)
        Swag.require(full[PausedFeed].draws == wakes - (ResumeTick - PauseStart))
        let unavailable = cadence[PausedFeed].unavailable
        Swag.require(unavailable >= Phases[PausedFeed] + 2 and unavailable <= Phases[PausedFeed] + (gaps ? 4 : 2))
        Swag.require(cadence[1].missed > 0 and cadence[1].stale > 0)
    }

    Console.printf("| Mode | Feed | Draws | Missed refreshes | Unavailable ticks | Stale ticks | Oldest sample (ticks) |\n")
    Console.printf("| --- | --- | ---: | ---: | ---: | ---: | ---: |\n")
    for index in FeedCount
    {
        if recording
        {
            if not gaps
            {
                Swag.require(full[index].stale == 0)
            }

            Swag.require(index == 0 or cadence[index].draws < full[index].draws)
        }

        let direct = full[index]
        let budget = cadence[index]
        Console.printf("| Full rate | % | % | % | % | % | % |\n", labels[index], direct.draws, direct.missed, direct.unavailable, direct.stale, direct.oldest)
        Console.printf("| Cadence | % | % | % | % | % | % |\n", labels[index], budget.draws, budget.missed, budget.unavailable, budget.stale, budget.oldest)
    }
}

#test
{
    let gaps = Env.variable("PRISM_HOST_CADENCE_GAPS") == "1"
    if Env.variable("PRISM_HOST_NATIVE_CADENCE") == "1"
    {
        let device = expect openVulkanDevice({validation: true, shaderFallbacks: false})
        defer VulkanDevice.close(device)
        let gpu: IDevice = device
        let full         = expect replayCadence(gpu, null, true, gaps)
        let cadence      = expect replayCadence(gpu, null, false, gaps)
        reportCadence(full, cadence, false, gaps)
        Swag.require(not device.stats().validationMessages and not device.stats().stateMismatches)
    }
    else
    {
        var device: RecordingDevice
        let gpu:    IDevice = ref device
        let full            = expect replayCadence(gpu, ref device, true, gaps)
        let cadence         = expect replayCadence(gpu, ref device, false, gaps)
        reportCadence(full, cadence, true, gaps)
    }
}
