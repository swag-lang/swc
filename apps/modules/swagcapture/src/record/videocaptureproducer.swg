using Core, Video

// Reads desktop frames on one native thread, independently of interface rendering. The
// encoder has its own bounded worker; this producer owns the screen source and frame pacer.
#[Swag.NoCopy]
struct VideoCaptureProducer
{
    late session:  *VideoCaptureSession
    rate:          u32
    worker:        Threading.Thread
    positionMutex: Swag.Mutex
    x, y:          s32
    paused:        u32
    ready:         u32
    failed:        u32
    missedSlots:   u64
    error:         Swag.Error
}

impl VideoCaptureProducer
{
    mtd start(session: *VideoCaptureSession, rate: u32) fail
        where .session keeps session
        where ends .worker
    {
        .session = session
        .rate    = rate
        .x       = session.source.x
        .y       = session.source.y
        try .worker.init(func|producer = me|(thread) { producer.run(thread) })
        try .worker.start()
    }

    private mtd run(thread: *const Threading.Thread)
    {
        var waiter: CaptureFrameWaiter
        waiter.open()
        catch
        {
            .session.primeSource()
            while not thread.requestEnd.isRaised()
            {
                if Atomic.get(ref .paused)
                {
                    Threading.Thread.sleep(1_ms)
                    continue
                }

                scope
                {
                    Sync.scopedLock(ref .positionMutex)
                    .session.source.x = .x
                    .session.source.y = .y
                }

                let fresh = try .session.captureAt(Time.monotonicMicroseconds())
                Atomic.exchange(ref .missedSlots, .session.missedFrameSlotCount())
                if .session.hasCaptureOrigin()
                {
                    Atomic.exchange(ref .ready, 1)
                }

                if not fresh
                {
                    let nextTick = .session.captureOriginTick() +
                                   .session.frameCount() * 1_000_000 / .rate
                    waiter.waitUntil(nextTick)
                }
            }
        } as e
        {
            .error.capture(e)
            Atomic.exchange(ref .failed, 1)
        }
    }

    mtd setPosition(x, y: s32)
    {
        Sync.scopedLock(ref .positionMutex)
        .x = x
        .y = y
    }

    mtd setPaused(paused: bool)
    {
        discard Atomic.exchange(ref .paused, paused ? 1_u32 : 0_u32)
    }

    mtd const hasOrigin()->bool => Atomic.get(ref .ready) != 0
    mtd const hasFailed()->bool => Atomic.get(ref .failed) != 0
    mtd const missedFrameSlotCount()->u64 => Atomic.get(ref .missedSlots)

    mtd close()
        where ends .worker
    {
        if .worker.isValid()
        {
            .worker.safeForceEnd()
            .worker.wait()
        }
    }

    mtd raiseError() fail => try .error.raise()
    mtd opDrop() => .close()
}
