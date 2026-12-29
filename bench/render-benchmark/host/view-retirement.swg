#global private

using Core

const WarmupSteps = 240_u32
const SampleSteps = 1200_u32
const BurstPeriod = 24_u32
const Width       = 16_u32
const Height      = 16_u32

enum FrameFate
{
    Pending
    ReplacedRequest
    SkippedReadback
    ReplacedUnread
    Presented
}

struct ReplayFrame
{
    step:        u32
    requestedAt: u64
    fate:        FrameFate
}

struct RetirementReplay
{
    frames:       Array!{ReplayFrame}
    counts:       [5] u32
    lastTaken:    u64
    heldWakes:    u32
    longestDelay: u32
}

impl RetirementReplay
{
    mtd request(view: *View, step: u32)
    {
        let serial = view.request({}, Width, Height, {})
        Swag.require(serial == .frames.count)
        .frames.add({step, requestedAt: view.wanted.requestedAt})
    }

    mtd retire(serial: u64, fate: FrameFate)
    {
        Swag.require(serial > 0 and serial < .frames.count and .frames[serial].fate == .Pending)
        let frame  = ref .frames[serial]
        frame.fate = fate
        if frame.step >= WarmupSteps
        {
            .counts[cast(u32, fate)] += 1
        }
    }

    mtd observeLoss(count, previous, serial: u64, fate: FrameFate)
    {
        if count != previous
        {
            // This schedule introduces at most one loss at each stage per host wake.
            Swag.require(count == previous + 1)
            .retire(serial, fate)
        }
    }

    mtd present(view: *View, status: ViewStatus, step: u32)
    {
        var serial: u64
        let frame = view.takeFrame(ref serial)
        if not serial
        {
            Swag.require(frame.width == 0)
            if step >= WarmupSteps
            {
                .heldWakes += 1
            }

            return
        }

        Swag.require(serial > .lastTaken and serial == status.completedFrame and frame.width == Width and frame.height == Height)
        .retire(serial, .Presented)
        let requested = ref .frames[serial]
        Swag.require(status.completedTiming.requestedAt == requested.requestedAt)
        Swag.require(status.completedTiming.publishedAt >= requested.requestedAt)
        if step >= WarmupSteps
        {
            .longestDelay = Math.max(.longestDelay, step - requested.step)
        }

        .lastTaken = serial
        view.setPresentedFrame(serial)
    }
}

func replayRetirement(hz: u32, bursts: bool) fail
{
    var recording: RecordingDevice
    recording.holdQueues = true
    let device: IDevice = ref recording
    let target = try device.createTarget({width: Width, height: Height})
    defer device.destroyTarget(target)

    var view: View
    view.wake.init()
    view.ready.init()
    var output: ViewOutput
    let publisher = ref output.published
    defer publisher.readback.release(device)
    var profiler: FrameProfiler
    var replay:   RetirementReplay
    replay.frames.add({}) // Serial zero never names a request.
    var previous = view.status()

    // Each half-tick drives a 60 Hz simulation and the selected presentation cadence.
    // Copy completion is controlled by the recording device so each serial can be checked.
    for step in WarmupSteps + SampleSteps
    {
        let phase = step % BurstPeriod
        if step % 2 == 0
        {
            if bursts and phase == 12
            {
                replay.request(ref view, step)
            }

            replay.request(ref view, step)
            publisher.publishReady(ref view, device, ref profiler)
            Swag.require(view.requested and publisher.hasReadbackRoom())
            view.requested = false
            publisher.reserveReadback()
            publisher.current.request = view.wanted
            publisher.startReadback(ref view, device, target)
        }
        else if not bursts or phase != 15
        {
            // Holding the completion at phase 15 lets two copies become visible at phase 17.
            recording.completeAll()
            publisher.publishReady(ref view, device, ref profiler)
        }

        let status = view.status()
        Swag.require(status.failure.isEmpty() and not status.deviceLost)
        replay.observeLoss(status.replacedRequests, previous.replacedRequests, status.lastReplacedFrame, .ReplacedRequest)
        replay.observeLoss(status.skippedReadbacks, previous.skippedReadbacks, status.lastSkippedReadbackFrame, .SkippedReadback)
        replay.observeLoss(status.replacedUnreadFrames, previous.replacedUnreadFrames, status.lastReplacedUnreadFrame, .ReplacedUnread)
        previous = status
        if (step + 1) % (120 / hz) == 0
        {
            replay.present(ref view, status, step)
        }
    }

    Swag.require(publisher.reserved == 0 and recording.waited == 0 and view.takeFrame().width == 0)
    for frame, index in replay.frames where index != 0
    {
        Swag.require(frame.fate != .Pending)
        if frame.fate == .ReplacedRequest or frame.fate == .SkippedReadback
        {
            let phase = frame.fate == .ReplacedRequest ? 12 : 14
            Swag.require(bursts and frame.step % BurstPeriod == phase)
        }
    }

    let samples   = SampleSteps / 2
    let delayed   = bursts ? SampleSteps / BurstPeriod : 0
    let replaced  = replay.counts[cast(u32, FrameFate.ReplacedRequest)]
    let skipped   = replay.counts[cast(u32, FrameFate.SkippedReadback)]
    let unread    = replay.counts[cast(u32, FrameFate.ReplacedUnread)]
    let presented = replay.counts[cast(u32, FrameFate.Presented)]
    Swag.require(replaced == delayed and skipped == delayed)
    Swag.require(unread == (hz == 30 ? samples / 2 - delayed : 0))
    Swag.require(presented == samples - skipped - unread and presented + replay.heldWakes == SampleSteps * hz / 120)
    Swag.require(replay.longestDelay == (bursts and hz == 30 ? 3 : 1))
    Console.printf("| % | % | % | % | % | % | % | % | % |\n", hz, bursts ? "Bursts" : "Steady", samples + delayed,
                   replaced, skipped, unread, presented, replay.heldWakes, replay.longestDelay)
}

#test
{
    Console.printf("| Hz | Inputs | Requests | Replaced requests | Skipped copies | Unread images replaced | Presented | Wakes without a new image | Max delay (half-ticks) |\n")
    Console.printf("| ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |\n")
    for hz in [30_u32, 60, 120]
    {
        expect replayRetirement(hz, false)
        expect replayRetirement(hz, true)
    }
}
