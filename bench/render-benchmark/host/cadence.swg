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

const BudgetPauseStart = 240_u32
const LongBudgetPause  = 24_u32

enum CadenceMode
{
    FullRate
    Cadence
    ContendedOrder
    ContendedExpiry
    ContendedBurst
}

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
    drawsDuringPause: u32
    recoveryDelay:    u32 = NoSample
}

struct CadenceStats
{
    feeds:          [FeedCount] FeedCounts
    secondarySlots: u32
}

func visible(index: u64, tick: u32)->bool => index != PausedFeed or tick < PauseStart or tick >= ResumeTick

func contended(mode: CadenceMode)->bool => mode == .ContendedOrder or mode == .ContendedExpiry or mode == .ContendedBurst

// The main view always draws. Secondary slots go to due feeds whose current sample expires first.
func admit(feeds: [..] const Feed, tick: u32, mode: CadenceMode, slots: u32)->[FeedCount] bool
{
    var selected: #returntype
    selected[0] = true
    if mode == .FullRate
    {
        for index in 1 until FeedCount
        {
            selected[index] = visible(index, tick)
        }

        return selected
    }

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

            if mode == .ContendedOrder
            {
                best = index
                break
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

func replayCadence(gpu: IDevice, recording: maybe *RecordingDevice, mode: CadenceMode, gaps: bool, budgetResume: u32)->CadenceStats fail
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
        feed.phase       = contended(mode) ? 0 : Phases[index]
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
                result.feeds[index].missed += 1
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
        var count        = 0_u32
        var views:   [FeedCount] RenderView
        var timings: [FeedCount] RenderViewTiming
        let budgetPaused = tick >= BudgetPauseStart and tick < budgetResume
        let allowance = mode == .ContendedBurst ? 2 * (tick % 2) : (contended(mode) ? 1 : 2)
        let slots = budgetPaused ? 0 : allowance
        let selected = admit(feeds, tick, mode, slots)
        result.secondarySlots += mode == .FullRate ? FeedCount - 1 : slots
        for ref feed, index in feeds where visible(index, tick)
        {
            let stats = ref result.feeds[index]
            if feed.sampledAt == NoSample
            {
                stats.unavailable += 1
            }
            else
            {
                let age = tick - feed.sampledAt
                stats.oldest = max(stats.oldest, age)
                stats.stale  += age > feed.maximumAge ? 1 : 0
                if stats.recoveryDelay == NoSample and feed.sampledAt >= budgetResume
                {
                    stats.recoveryDelay = tick - budgetResume
                }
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
            if budgetPaused
            {
                stats.drawsDuringPause += 1
            }
        }

        if mode != .FullRate
        {
            Swag.require(count <= slots + 1 and (slots or not count or indices[0] == 0))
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
        let resumeDelay = contended(mode) ? feeds[PausedFeed].period + 2 : (gaps ? 3 : 1)
        Swag.require(cutSampledAt <= resumedAt + resumeDelay)
    }

    return result
}

func reportCadence(firstRun, secondRun: CadenceStats, recording, gaps, contention, showRecovery, budgetBursts: bool)
{
    let first  = firstRun.feeds
    let second = secondRun.feeds
    let labels: [FeedCount] string = ["Main", "Monitor 1", "Monitor 2", "Monitor 3", "Monitor 4", "Map"]
    let firstMode  = budgetBursts ? "One slot per wake" : (contention ? "Declaration order" : "Full rate")
    let secondMode = budgetBursts ? "Two slots on alternate wakes" : (contention ? "Earliest expiry" : "Cadence")
    Swag.require(first[0].unavailable < ReplayTicks and second[0].unavailable < ReplayTicks)
    if recording
    {
        let skipped = gaps ? GapTicks + ResumeGap : 0
        let wakes   = ReplayTicks - skipped
        let oldest  = gaps ? GapTicks + 1 : 1
        Swag.require(first[0].draws == wakes and second[0].draws == wakes)
        Swag.require(first[0].missed == skipped and second[0].missed == skipped)
        Swag.require(first[0].oldest == oldest and second[0].oldest == oldest)
        if showRecovery
        {
            Swag.require(first[0].drawsDuringPause == LongBudgetPause and second[0].drawsDuringPause == LongBudgetPause)
            for counts, index in second where index
            {
                Swag.require(counts.recoveryDelay != NoSample)
            }
        }

        if budgetBursts
        {
            Swag.require(secondRun.secondarySlots == firstRun.secondarySlots + (gaps ? 1 : 0))
        }
        else if contention
        {
            let map = FeedCount - 1
            Swag.require(second[map].draws > first[map].draws and second[map].unavailable < first[map].unavailable)
            Swag.require(second[map].oldest < first[map].oldest and second[map].stale < first[map].stale)
        }
        else
        {
            Swag.require(first[PausedFeed].draws == wakes - (ResumeTick - PauseStart))
            let unavailable = second[PausedFeed].unavailable
            Swag.require(unavailable >= Phases[PausedFeed] + 2 and unavailable <= Phases[PausedFeed] + (gaps ? 4 : 2))
            Swag.require(second[1].missed > 0 and second[1].stale > 0)
        }
    }

    Console.printf("| Mode | Feed | Draws | Missed refreshes | Unavailable ticks | Stale ticks | Oldest sample (ticks) |\n")
    Console.printf("| --- | --- | ---: | ---: | ---: | ---: | ---: |\n")
    for index in FeedCount
    {
        if recording and not contention and not budgetBursts
        {
            if not gaps
            {
                Swag.require(first[index].stale == 0)
            }

            Swag.require(index == 0 or second[index].draws < first[index].draws)
        }

        let a = first[index]
        let b = second[index]
        Console.printf("| % | % | % | % | % | % | % |\n", firstMode, labels[index], a.draws, a.missed, a.unavailable, a.stale, a.oldest)
        Console.printf("| % | % | % | % | % | % | % |\n", secondMode, labels[index], b.draws, b.missed, b.unavailable, b.stale, b.oldest)
    }

    if showRecovery
    {
        Console.printf("\n| Mode | Feed | Draws during pause window | First fresh sample (ticks after resume) |\n")
        Console.printf("| --- | --- | ---: | ---: |\n")
        for index in FeedCount
        {
            let a      = first[index]
            let b      = second[index]
            let delayA = a.recoveryDelay == NoSample ? String.from("-") : Format.toString("%", a.recoveryDelay)
            let delayB = b.recoveryDelay == NoSample ? String.from("-") : Format.toString("%", b.recoveryDelay)
            Console.printf("| % | % | % | % |\n", firstMode, labels[index], a.drawsDuringPause, delayA)
            Console.printf("| % | % | % | % |\n", secondMode, labels[index], b.drawsDuringPause, delayB)
        }
    }

    if budgetBursts
    {
        var firstDraws, secondDraws: u32
        for index in 1 until FeedCount
        {
            firstDraws  += first[index].draws
            secondDraws += second[index].draws
        }
        Swag.require(firstDraws <= firstRun.secondarySlots and secondDraws <= secondRun.secondarySlots)
        Console.printf("\n| Mode | Secondary slots offered | Secondary views admitted |\n")
        Console.printf("| --- | ---: | ---: |\n")
        Console.printf("| % | % | % |\n", firstMode, firstRun.secondarySlots, firstDraws)
        Console.printf("| % | % | % |\n", secondMode, secondRun.secondarySlots, secondDraws)
    }
}

func runCadence(gpu: IDevice, recording: maybe *RecordingDevice, gaps, contention, longPause, budgetBursts: bool) fail
{
    let budgetResume = BudgetPauseStart + (longPause ? LongBudgetPause : 2)
    let firstMode    = budgetBursts ? CadenceMode.ContendedExpiry : (contention ? .ContendedOrder : .FullRate)
    let secondMode   = budgetBursts ? CadenceMode.ContendedBurst : (contention ? .ContendedExpiry : .Cadence)
    let first        = try replayCadence(gpu, recording, firstMode, gaps, budgetResume)
    let second       = try replayCadence(gpu, recording, secondMode, gaps, budgetResume)
    reportCadence(first, second, recording != null, gaps, contention, longPause, budgetBursts)
}

#test
{
    let gaps       = Env.variable("PRISM_HOST_CADENCE_GAPS") == "1"
    let contention = Env.variable("PRISM_HOST_CADENCE_CONTENTION") == "1"
    let longPause  = Env.variable("PRISM_HOST_CADENCE_BUDGET_PAUSE") == "1"
    let budgetBursts = Env.variable("PRISM_HOST_CADENCE_BUDGET_BURSTS") == "1"
    if Env.variable("PRISM_HOST_NATIVE_CADENCE") == "1"
    {
        let device = expect openVulkanDevice({validation: true, shaderFallbacks: false})
        defer VulkanDevice.close(device)
        let gpu: IDevice = device
        expect runCadence(gpu, null, gaps, contention, longPause, budgetBursts)
        Swag.require(not device.stats().validationMessages and not device.stats().stateMismatches)
    }
    else
    {
        var device: RecordingDevice
        let gpu:    IDevice = ref device
        expect runCadence(gpu, ref device, gaps, contention, longPause, budgetBursts)
    }
}
