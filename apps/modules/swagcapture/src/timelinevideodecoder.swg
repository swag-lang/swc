using Core, Video

const MinTimelineVideoSlots = 5_u32
const MinTimelineVideoBytes = 64_u64 * 1024 * 1024

func timelineVideoSlotCount(width, height: s32, frameCount: u64)->u32
{
    let frameBytes = cast(u64, width) * cast(u64, height) * 3 / 2
    let byMemory   = Hardware.freeMemoryShare(MinTimelineVideoBytes) / frameBytes
    let count      = frameCount ? Math.min(byMemory, frameCount) : byMemory
    let minimum    = frameCount ? Math.min(cast(u64, MinTimelineVideoSlots), frameCount) : cast(u64, MinTimelineVideoSlots)
    return cast(u32, Math.max(minimum, Math.min(count, cast(u64, Swag.U32.Max))))
}

// One decoded picture and the frame it shows.
struct TimelineVideoSlot
{
    index:  u64
    planes: PlanarFrame
}

// Decodes the pictures of the timeline's video ahead of its playback clock, on its own executor.
//
// The same Video.Reader used by Swag Scope decodes on one worker, which alone owns it; the
// interface thread only exchanges completed plane buffers. Every request starts a new generation,
// and a picture decoded for an older one is discarded.
struct TimelineVideoDecoder
{
    slots:            Array!{TimelineVideoSlot}
    ready:            Array!{u32}     // Decoded slots, in frame order.
    free:             Array!{u32}
    slotCount:        u32
    pendingSlotCount: u32
    lock:             Swag.Mutex
    wake:             Sync.Event
    released:         Sync.Event
    task:             Swag.Task
    executor:         Swag.Executor
    path:             String
    generation:       u32
    firstFrame:       u64     // Frame the current request starts from.
    nextFrame:        u64     // Next frame the worker decodes.
    frameCount:       u64
    active:           bool
    failed:           bool
    busy:             bool     // The worker is decoding into `busySlot`.
    busySlot:         u32
    releaseRequested: bool
}

impl TimelineVideoDecoder
{
    private mtd resizeSlots(count: u32)
    {
        .slots.resize(count)
        .ready.clear()
        .free.clear()
        .ready.reserve(count)
        .free.reserve(count)
        .slotCount = count
        for index in count
        {
            .free.add(cast(u32, index))
        }
    }

    // Starts the worker. `notifier` runs on the worker's thread once it has ended.
    mtd start(notifier: func||())
        where .task keeps notifier
    {
        .wake.init()
        .released.init()
        .executor.start()
        .task.submit(func|decoder = me|() { decoder.run() }, notifier, executor: ref .executor)
    }

    // Ends the worker and releases what it waited on.
    mtd close()
    {
        if not .task.isPending()
        {
            return
        }

        .task.cancel()
        .wake.signal()
        .task.wait()
        .executor.close()
        .wake.release()
        .released.release()
    }

    // Repositions the decoder on `frame` of the video of `capture` and discards pictures from the
    // previous passage.
    mtd request(capture: *Capture, frame: u64)
    {
        let frameCount = capture.frames!.frameCount()
        let slotCount  = timelineVideoSlotCount(capture.frames.width, capture.frames.height, frameCount)
        Sync.scopedLock(ref .lock)
        .generation += 1
        .path       = capture.mediaFile()
        .firstFrame = frame
        .nextFrame  = frame
        .frameCount = frameCount
        .active     = true
        .failed     = false
        .ready.clear()
        .free.clear()
        if .busy
        {
            .pendingSlotCount = slotCount
        }
        else
        {
            .pendingSlotCount = 0
            .resizeSlots(slotCount)
        }

        .wake.signal()
    }

    // Leaves an in-flight decode alone; its generation check discards its result.
    mtd stop()
    {
        if Swag.jit()
        {
            return
        }

        Sync.scopedLock(ref .lock)
        .generation += 1
        .active     = false
        .ready.clear()
        .free.clear()
    }

    // Returns whether the decoder was last asked for the video at `path`.
    mtd isDecoding(path: string)->bool
    {
        Sync.scopedLock(ref .lock)
        return Path.equals(.path, path)
    }

    // Has the worker close its reader, and waits until it has, so the file can be moved.
    mtd releaseReader()
    {
        if Swag.jit() or not .task.isPending()
        {
            return
        }

        scope
        {
            Sync.scopedLock(ref .lock)
            .releaseRequested = true
        }

        .wake.signal()
        .released.wait()
    }

    mtd forgetPrivateFrames()
    {
        .stop()
        .releaseReader()
        Sync.scopedLock(ref .lock)
        .path.clear()
        for ref slot in .slots
        {
            deref slot = {}
        }
    }

    // Returns whether a picture could not be decoded since the last request.
    mtd hasFailed()->bool
    {
        Sync.scopedLock(ref .lock)
        return .failed
    }

    // Returns whether enough pictures are ready to cover a decode burst, so the clock can begin.
    mtd isBuffered()->bool
    {
        Sync.scopedLock(ref .lock)
        let remaining = .frameCount - .firstFrame
        return .ready.count >= Math.min(cast(u64, Hardware.processorShare(4)), remaining)
    }

    // Shows on `capture` the newest decoded picture the clock has reached at frame `target`, and
    // hands its old plane storage back to the worker. Returns whether a picture was shown.
    mtd present(capture: *Capture, target: u64)->bool
        where .slots keeps capture
        where capture keeps me
    {
        var shown: bool
        scope
        {
            Sync.scopedLock(ref .lock)
            while .ready.count > 1 and .slots[.ready[1]].index <= target
            {
                .free.add(.ready[0])
                .ready.removeAtOrdered(0)
            }

            if not .ready.isEmpty() and .slots[.ready[0]].index <= target
            {
                let slot = .ready[0]
                .ready.removeAtOrdered(0)
                capture.presentPlaybackFrame(ref .slots[slot].planes, .slots[slot].index)
                .free.add(slot)
                shown = true
            }
        }

        if shown
        {
            .wake.signal()
        }

        return shown
    }
}

private impl TimelineVideoDecoder
{
    // Decodes the pictures asked for until none is wanted or no slot is free.
    mtd run()
    {
        var reader:     Video.Reader
        var readerPath: String
        while not Swag.isCancelled()
        {
            .wake.wait()
            while not Swag.isCancelled() and .decodeOne(ref reader, ref readerPath) {}

            var releaseRequested: bool
            scope
            {
                Sync.scopedLock(ref .lock)
                releaseRequested = .releaseRequested
            }

            if releaseRequested
            {
                if reader.isOpen()
                {
                    reader.close()
                }

                readerPath.clear()
                Sync.scopedLock(ref .lock)
                .releaseRequested = false
                .released.signal()
            }
        }

        if reader.isOpen()
        {
            reader.close()
        }
    }

    // Decodes the next picture into a free slot. Returns whether the worker can go on.
    mtd decodeOne(reader: *Video.Reader, readerPath: *String)->bool
    {
        var slot, generation: u32
        var index:  u64
        var reopen: bool
        scope
        {
            Sync.scopedLock(ref .lock)
            if not .active or .failed or .free.isEmpty() or .nextFrame >= .frameCount
            {
                return false
            }

            slot       = .free.popBack()
            index      = .nextFrame
            generation = .generation
            .nextFrame += 1
            .busy      = true
            .busySlot  = slot

            // The path only changes with a request: it is copied then, not for every picture.
            reopen = not reader.isOpen() or not Path.equals(readerPath.toString(), .path)
            if reopen
            {
                deref readerPath = String.from(.path)
            }
        }

        var failed: bool
        catch
        {
            if reopen
            {
                if reader.isOpen()
                {
                    reader.close()
                }

                deref reader = try Video.Mp4.openReader(readerPath.toString(), pictureOnly: true)
            }

            try reader.decodeFramePlanesInto(ref .slots[slot].planes, index)
        }
        {
            failed = true
        }

        Sync.scopedLock(ref .lock)
        .busy = false
        if generation != .generation
        {
            if .pendingSlotCount
            {
                .resizeSlots(.pendingSlotCount)
                .pendingSlotCount = 0
            }
            else
            {
                .free.add(slot)
            }

            return true
        }

        if failed
        {
            .failed = true
            .free.add(slot)
            return false
        }

        .slots[slot].index = index
        .ready.add(slot)
        return true
    }
}
