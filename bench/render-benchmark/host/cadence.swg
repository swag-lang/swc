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
const RecoveryBurstWakes = 4_u32

enum CadenceMode
{
    FullRate
    Cadence
    ContendedOrder
    ContendedExpiry
    ContendedLateBurst
    ContendedAlignedBurst
    ContendedEarlyRecovery
    ContendedLateRecovery
}

enum CadenceComparison
{
    Default
    BurstAlignment
    BurstRecovery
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

func contended(mode: CadenceMode)->bool => mode != .FullRate and mode != .Cadence

func secondaryAllowance(mode: CadenceMode, tick, budgetResume: u32)->u32
{
    switch mode
    {
    case .ContendedLateBurst:    return 2 * (tick % 2)
    case .ContendedAlignedBurst: return 2 * ((tick + 1) % 2)
    case .ContendedEarlyRecovery, .ContendedLateRecovery:
        if tick >= budgetResume and tick - budgetResume < 2 * RecoveryBurstWakes
        {
            let early = tick - budgetResume < RecoveryBurstWakes
            return early == (mode == .ContendedEarlyRecovery) ? 2 : 0
        }

        return 1
    case .ContendedOrder, .ContendedExpiry: return 1
    default: return 2
    }
}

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
        let slots = budgetPaused ? 0 : secondaryAllowance(mode, tick, budgetResume)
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

func reportCadence(runs: [..] const CadenceStats, modes: [..] const string, recording, gaps, contention, showRecovery: bool,
                   comparison: CadenceComparison = .Default)
{
    let first  = runs[0].feeds
    let second = runs[1].feeds
    let labels: [FeedCount] string = ["Main", "Monitor 1", "Monitor 2", "Monitor 3", "Monitor 4", "Map"]
    for ref run in runs
    {
        Swag.require(run.feeds[0].unavailable < ReplayTicks)
        if comparison == .BurstRecovery
        {
            Swag.require(run.secondarySlots == runs[0].secondarySlots)
            for counts, index in run.feeds where index
            {
                Swag.require(counts.recoveryDelay != NoSample)
            }
        }
    }
    if recording
    {
        let skipped = gaps ? GapTicks + ResumeGap : 0
        let wakes   = ReplayTicks - skipped
        let oldest  = gaps ? GapTicks + 1 : 1
        for ref run, modeIndex in runs
        {
            let main = run.feeds[0]
            Swag.require(main.draws == wakes and main.missed == skipped and main.oldest == oldest)
            if showRecovery
            {
                Swag.require(main.drawsDuringPause == LongBudgetPause)
                for counts, index in run.feeds where modeIndex and index
                {
                    Swag.require(counts.recoveryDelay != NoSample)
                }
            }
        }

        if comparison == .BurstAlignment
        {
            let extra = gaps ? 1 : 0
            Swag.require(runs[1].secondarySlots == runs[0].secondarySlots + extra)
            Swag.require(runs[2].secondarySlots + extra == runs[0].secondarySlots)
            var lateMisses, alignedMisses: u32
            for index in 1 until FeedCount
            {
                lateMisses    += second[index].missed
                alignedMisses += runs[2].feeds[index].missed
            }
            Swag.require(alignedMisses < lateMisses)
        }
        else if comparison == .Default and contention
        {
            let map = FeedCount - 1
            Swag.require(second[map].draws > first[map].draws and second[map].unavailable < first[map].unavailable)
            Swag.require(second[map].oldest < first[map].oldest and second[map].stale < first[map].stale)
        }
        else if comparison == .Default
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
        if recording and not contention and comparison == .Default
        {
            if not gaps
            {
                Swag.require(first[index].stale == 0)
            }

            Swag.require(index == 0 or second[index].draws < first[index].draws)
        }

        for ref run, modeIndex in runs
        {
            let counts = run.feeds[index]
            Console.printf("| % | % | % | % | % | % | % |\n", modes[modeIndex], labels[index], counts.draws, counts.missed, counts.unavailable, counts.stale, counts.oldest)
        }
    }

    if showRecovery
    {
        Console.printf("\n| Mode | Feed | Draws during pause window | First fresh sample (ticks after resume) |\n")
        Console.printf("| --- | --- | ---: | ---: |\n")
        for index in FeedCount
        {
            for ref run, modeIndex in runs
            {
                let counts = run.feeds[index]
                let delay  = counts.recoveryDelay == NoSample ? String.from("-") : Format.toString("%", counts.recoveryDelay)
                Console.printf("| % | % | % | % |\n", modes[modeIndex], labels[index], counts.drawsDuringPause, delay)
            }
        }
    }

    if comparison != .Default
    {
        Console.printf("\n| Mode | Secondary slots offered | Secondary views admitted |\n")
        Console.printf("| --- | ---: | ---: |\n")
        for ref run, modeIndex in runs
        {
            var draws: u32
            for counts, index in run.feeds where index
            {
                draws += counts.draws
            }
            Swag.require(draws <= run.secondarySlots)
            Console.printf("| % | % | % |\n", modes[modeIndex], run.secondarySlots, draws)
        }
    }
}

func runCadence(gpu: IDevice, recording: maybe *RecordingDevice, gaps, contention, longPause: bool, comparison: CadenceComparison) fail
{
    let recovery     = comparison == .BurstRecovery
    let showRecovery = longPause or recovery
    let budgetResume = BudgetPauseStart + (showRecovery ? LongBudgetPause : 2)
    if comparison != .Default
    {
        let modes: [3] string = recovery ? ["One slot per wake", "Burst in last four wakes", "Burst in first four wakes"] :
                                           ["One slot per wake", "Two slots on alternate wakes", "Two slots on aligned wakes"]
        let lateMode  = recovery ? CadenceMode.ContendedLateRecovery : .ContendedLateBurst
        let earlyMode = recovery ? CadenceMode.ContendedEarlyRecovery : .ContendedAlignedBurst
        let fixed = try replayCadence(gpu, recording, .ContendedExpiry, gaps, budgetResume)
        let later = try replayCadence(gpu, recording, lateMode, gaps, budgetResume)
        let earlier = try replayCadence(gpu, recording, earlyMode, gaps, budgetResume)
        let runs: [3] CadenceStats = [fixed, later, earlier]
        reportCadence(runs, modes, recording != null, gaps, contention, showRecovery, comparison)
        return
    }

    let firstMode  = contention ? CadenceMode.ContendedOrder : .FullRate
    let secondMode = contention ? CadenceMode.ContendedExpiry : .Cadence
    let first      = try replayCadence(gpu, recording, firstMode, gaps, budgetResume)
    let second     = try replayCadence(gpu, recording, secondMode, gaps, budgetResume)
    let modes: [2] string = [contention ? "Declaration order" : "Full rate", contention ? "Earliest expiry" : "Cadence"]
    let runs:  [2] CadenceStats = [first, second]
    reportCadence(runs, modes, recording != null, gaps, contention, showRecovery)
}

#test
{
    let gaps       = Env.variable("PRISM_HOST_CADENCE_GAPS") == "1"
    let contention = Env.variable("PRISM_HOST_CADENCE_CONTENTION") == "1"
    let longPause  = Env.variable("PRISM_HOST_CADENCE_BUDGET_PAUSE") == "1"
    let budgetBursts = Env.variable("PRISM_HOST_CADENCE_BUDGET_BURSTS") == "1"
    let recoveryBursts = Env.variable("PRISM_HOST_CADENCE_RECOVERY_BURSTS") == "1"
    let comparison = recoveryBursts ? CadenceComparison.BurstRecovery : (budgetBursts ? .BurstAlignment : .Default)
    if Env.variable("PRISM_HOST_NATIVE_CADENCE") == "1"
    {
        let device = expect openVulkanDevice({validation: true, shaderFallbacks: false})
        defer VulkanDevice.close(device)
        let gpu: IDevice = device
        expect runCadence(gpu, null, gaps, contention, longPause, comparison)
        Swag.require(not device.stats().validationMessages and not device.stats().stateMismatches)
    }
    else
    {
        var device: RecordingDevice
        let gpu:    IDevice = ref device
        expect runCadence(gpu, ref device, gaps, contention, longPause, comparison)
    }
}
