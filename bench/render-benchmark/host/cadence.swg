#global private

using Core, Core.Math, Core.Threading

const FeedCount   = 6
const ReplayTicks = 360_u32
const PausedFeed  = 4
const PauseStart  = 96_u32
const ResumeTick  = 216_u32
const NoSample    = Swag.U32.Max
const Phases: [FeedCount] u32 = [0, 0, 1, 2, 3, 0]

struct Feed
{
    view:        RenderView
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
            if tick < feed.nextRefresh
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

func replayCadence(fullRate: bool)->[FeedCount] FeedCounts fail
{
    var device:  RecordingDevice
    let gpu:     IDevice         = ref device
    var renderer                 = try Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    var world:   RenderWorld
    let periods: [FeedCount] u32 = [1, 4, 4, 4, 4, 12]
    var feeds:   [FeedCount] Feed
    defer
    {
        device.completeAll()
        for ref feed in feeds where feed.view.target.isValid()
        {
            gpu.destroyTarget(feed.view.target)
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
    }

    device.holdQueues = true
    var result:  #returntype
    var graph:   TaskGraph
    var reports: [FeedCount] ViewSubmission
    var indices: [FeedCount] u64
    var count:   u32
    var serial:  u64
    for tick in ReplayTicks
    {
        // The simulated presenter samples completed output one host tick after submission.
        device.completeAll()
        for slot in count
        {
            Swag.require(try reports[slot].pollReady(gpu))
            feeds[indices[slot]].sampledAt = tick - 1
        }

        if tick == ResumeTick
        {
            let feed = ref feeds[PausedFeed]
            try renderer.resetView(feed.view.view)
            feed.view.camera.yaw      = Angle.fromDegrees(90)
            feed.view.camera.target.x += 32
            feed.drawnAt              = NoSample
            feed.sampledAt            = NoSample
            feed.nextRefresh          = tick
        }

        device.batches.clear()
        device.submissions.clear()
        graph.reset()
        count = 0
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
            if not selected[index]
            {
                stats.missed += offset == 0 ? 1 : 0
                continue
            }

            let sinceDraw = feed.drawnAt == NoSample ? 0 : tick - feed.drawnAt
            let seconds   = cast(f32, sinceDraw) / 60
            timings[count]      = {seconds, seconds}
            views[count]        = feed.view
            views[count].timing = ref timings[count]
            indices[count]      = index
            count               += 1
            feed.drawnAt        = tick
            feed.nextRefresh    = tick + feed.period - offset
            stats.draws         += 1
        }

        discard try renderer.scheduleViews(ref graph, ref world, views[until count], reports[until count])
        try graph.run()
        for report in reports[until count]
        {
            Swag.require(report.status == .Submitted and report.serial > serial)
            serial = report.serial
        }

        if tick == ResumeTick or tick == ResumeTick + 1
        {
            let cutFeed = ref feeds[PausedFeed]
            let sample  = tick == ResumeTick ? NoSample : ResumeTick
            Swag.require(cutFeed.drawnAt >= ResumeTick and cutFeed.sampledAt == sample)
        }
    }

    return result
}

#test
{
    let full    = expect replayCadence(true)
    let cadence = expect replayCadence(false)
    let labels: [FeedCount] string = ["Main", "Monitor 1", "Monitor 2", "Monitor 3", "Monitor 4", "Map"]
    Swag.require(full[0].draws == ReplayTicks and
                 cadence[0].draws == ReplayTicks and
                 cadence[0].missed == 0 and
                 cadence[0].oldest == 1)
    Swag.require(full[PausedFeed].draws == ReplayTicks - (ResumeTick - PauseStart))
    Swag.require(cadence[PausedFeed].unavailable == Phases[PausedFeed] + 2)
    Swag.require(cadence[1].missed > 0 and cadence[1].stale > 0)
    Console.printf("| Mode | Feed | Draws | Missed refreshes | Unavailable ticks | Stale ticks | Oldest sample (ticks) |\n")
    Console.printf("| --- | --- | ---: | ---: | ---: | ---: | ---: |\n")
    for index in FeedCount
    {
        Swag.require(full[index].stale == 0)
        Swag.require(index == 0 or cadence[index].draws < full[index].draws)
        let direct = full[index]
        let budget = cadence[index]
        Console.printf("| Full rate | % | % | % | % | % | % |\n", labels[index], direct.draws, direct.missed, direct.unavailable, direct.stale, direct.oldest)
        Console.printf("| Cadence | % | % | % | % | % | % |\n", labels[index], budget.draws, budget.missed, budget.unavailable, budget.stale, budget.oldest)
    }
}
