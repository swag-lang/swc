using Core, Core.Errors, Pixel, Video

struct VideoCaptureFrame
{
    picture:  Image
    slot:     FrameSlot
    repeated: bool
}

// A memory-budgeted handoff lets screen readback overlap encoding without retaining a growing movie.
// The screen reader produces slots; this worker alone owns the video encoder until it is joined.
#[Swag.NoCopy]
struct VideoCaptureEncoder
{
    late recording:     *Mp4.SoftwareRecording
    worker:             Threading.Thread
    mutex:              Swag.Mutex
    available:          Sync.Event
    room:               Sync.Event
    error:              Swag.Error
    frames:             Array!{VideoCaptureFrame}
    head, count:        u32
    busy:               bool
    enabled:            bool
    encodeMicroseconds: u64
    repeatMicroseconds: u64
}

impl VideoCaptureEncoder
{
    mtd start(recording: *Mp4.SoftwareRecording) fail
        where .recording keeps recording
        where ends .worker
    {
        .recording = recording
        .available.init(false)
        .room.init(false)
        try .worker.init(func|encoder = me|(thread) { encoder.run(thread) })
        expect .worker.start()
        .enabled = true
    }

    // Swap reusable storage rather than copying an entire desktop picture into the queue.
    mtd add(picture: *Image, slot: FrameSlot, repeated: bool) fail
        where .recording keeps picture
        where picture keeps me
    {
        for
        {
            scope
            {
                .mutex.lock()
                defer .mutex.unlock()
                try .error.raise()
                if not .worker.isValid()
                {
                    fail BadParameterError{"video capture encoder has stopped"}
                }

                if .frames.isEmpty()
                {
                    let frameBytes = Math.max(picture.byteCount, 1_u64)
                    let byteBudget = Hardware.freeMemoryShare(frameBytes * 2)
                    let frameCount = Math.max(2_u64, Math.min(byteBudget / frameBytes, cast(u64, Swag.U32.Max)))
                    .frames.resize(frameCount)
                }

                if cast(u64, .count) < .frames.count
                {
                    let frameIndex = (cast(u64, .head) + cast(u64, .count)) % .frames.count
                    let frame = ref .frames[frameIndex]
                    frame.slot     = slot
                    frame.repeated = repeated
                    if not repeated
                    {
                        Core.swap(picture, ref frame.picture)
                    }

                    .count += 1
                    .available.signal()
                    return
                }
            }

            .room.wait()
        }
    }

    private mtd run(thread: *const Threading.Thread)
    {
        var frame: VideoCaptureFrame
        catch
        {
            for
            {
                var received = false
                scope
                {
                    .mutex.lock()
                    defer .mutex.unlock()
                    if .count
                    {
                        let queued = ref .frames[cast(u64, .head)]
                        frame.slot     = queued.slot
                        frame.repeated = queued.repeated
                        if not frame.repeated
                        {
                            Core.swap(ref frame.picture, ref queued.picture)
                        }

                        .head    = cast(u32, (cast(u64, .head) + 1) % .frames.count)
                        .count   -= 1
                        .busy    = true
                        received = true
                    }
                    else if thread.requestEnd.isRaised()
                    {
                        return
                    }
                }

                if not received
                {
                    .available.wait()
                    continue
                }

                .room.signal()
                let start = Time.monotonicMicroseconds()
                if frame.repeated
                {
                    try .recording.repeatLastFrame(frame.slot)
                    Atomic.add(ref .repeatMicroseconds, Time.monotonicMicroseconds() - start)
                }
                else
                {
                    try .recording.addFrame(ref frame.picture, frame.slot)
                    Atomic.add(ref .encodeMicroseconds, Time.monotonicMicroseconds() - start)
                }

                .mutex.lock()
                .busy = false
                .mutex.unlock()
                .room.signal()
            }
        } as e
        {
            .mutex.lock()
            .error.capture(e)
            .busy = false
            .mutex.unlock()
            .room.signal()
        }
    }

    mtd waitIdle() fail
    {
        if not .enabled
        {
            return
        }

        for
        {
            scope
            {
                .mutex.lock()
                defer .mutex.unlock()
                try .error.raise()
                if not .count and not .busy
                {
                    return
                }
            }

            .room.wait()
        }
    }

    mtd close()
        where ends .worker
    {
        if .worker.isValid()
        {
            .worker.safeForceEnd()
            .available.signal()
            .worker.wait()
        }
    }

    mtd finish() fail
        where ends .worker
    {
        .close()
        try .error.raise()
    }

    mtd opDrop() => .close()
}
