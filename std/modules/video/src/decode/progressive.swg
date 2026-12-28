//! Format: Streams without an index of their own, whatever they carry.
//! Supported: Opening a long file from its beginning, and indexing the rest of it on another thread.
//! Not supported: Giving the rank of a picture far past the indexed part before the background pass gets there.
//! Role: This file owns the successive indexes of one stream and says which one answers.
//
#global internal

using Core, Core.Errors

// Reading a file this short whole costs less than indexing part of it twice.
private const DirectBytes = 32 * 1024 * 1024_u64

// How much of a longer file the first index covers, and how much farther each next one goes, up to
// half of the file. Playback runs on them while the next one is built.
private const FirstWindowBytes = 8 * 1024 * 1024_u64
private const WindowGrowth     = 8_u64

// Eight times 8 MiB again and again, up to the largest file a system stores.
private const MaxWindows = 16_u64

// Set by a test that asks what a stream still being indexed answers: the background pass of every long file waits
// while it is not zero, so that the answer does not depend on how fast that pass runs.
internal var g_HoldIndexing: u32

// What the caller asked of the reader, for the indexes built later.
struct IndexOptions
{
    program:     u32      // Program number to open, or zero for the first suitable one.
    pictureOnly: bool     // No sound track is exposed, so none is indexed.
}

// The beginning of a file, or all of it, presented as if nothing followed.
//
// Every read is refused once the reader closes, which ends the background pass.
private struct PrefixLayout
{
    count: u64
    #[Swag.View]
    cancel: maybe *u32
}

impl IByteLayout for PrefixLayout
{
    mtd const impl size()->u64 => .count

    mtd const impl read(stored: *ByteSource, offset: u64, buffer: [..] u8) fail
    {
        try checkCancelled(.cancel)
        try stored.readStored(offset, buffer)
    }
}

// Fails once the reader that owns `cancel` asked its work to stop.
func checkCancelled(cancel: maybe *u32) fail
{
    if cancel and Atomic.get(cancel)
    {
        fail BadParameterError{"video reader operation was cancelled"}
    }
}

// Describes the tracks that `T` finds in the beginning of `source`.
//
// `T` is a stream that [[ProgressiveIndex]] indexes and that keeps its description in `container`. A beginning that
// has no picture yet, and does not tell that none comes, says nothing of the rest: the whole file is read then.
func listTracks!{T}(source: *ByteSource)->Array!{TrackInfo} fail
{
    const ListedBytes = 1024 * 1024_u64
    if source.size() > ListedBytes
    {
        let layout    = PrefixLayout{ListedBytes}
        var beginning = try source.openLayout(ref layout, .ReadWrite | .Delete)
        var refusal: Swag.Error
        let window    = Memory.new!{T}()
        defer Memory.delete(window)
        catch window.build(ref beginning, isPrefix: true, options: {}, cancel: null) into refusal
        if refusal.isEmpty() and (window.info.frameCount or window.holdsSoundAlone())
        {
            return #move window.container.tracks
        }
    }

    let whole = Memory.new!{T}()
    defer Memory.delete(whole)
    try whole.build(source, isPrefix: false, options: {}, cancel: null)
    return #move whole.container.tracks
}

// Gives access to a stream while it is being indexed.
//
// `T` indexes a stream in one pass and then decodes from that index. A long file gets several:
// one of its beginning when it opens, larger ones from a background thread, and the complete one at
// last. All of them count pictures and time from the same origin, so a rank or a time means the
// same in each. Those already published stay alive with the reader, whose sound tracks belong to them.
//
// `T` provides:
//
// - `build(source, isPrefix, options, cancel)`, which leaves the pictures it cannot place yet out of a prefix
// - `estimateEnd(source)`, the time the last picture ends in seconds, or zero when nothing tells
// - `holdsSoundAlone()`, which tells that the rest of a file whose prefix gave no picture gives none either
// - `info`, `endInSeconds()`, `frameTimestamp()`, `frameAtTime()` and `syncRankAt()`
#[Swag.NoCopy]
struct ProgressiveIndex!{T}
{
    options: IndexOptions
    #[Swag.Owns]
    windows:      [MaxWindows] maybe *T
    count:        u32        // Windows published, each longer than the one before.
    isComplete:   u32        // No other window will come.
    failure:      String     // Why the last one does not reach the end, once complete.
    current:      u32        // The window that decodes.
    estimatedEnd: f64        // Until the complete index tells, in seconds.

    path:    String
    version: File.Version
    size:    u64
    cancel:  u32
    worker:  Swag.Executor
    task:    Swag.Task
}

impl ProgressiveIndex
{
    mtd opDrop()
    {
        Atomic.exchange(ref .cancel, 1)
        .worker.close()
        for window in .windows where window != null
        {
            Memory.delete(unwrap window)
        }
    }

    // Indexes `source` whole, or its beginning when it is a long file.
    mtd open(source: *ByteSource, options: IndexOptions) fail
    {
        .options = options
        .size    = source.size()
        .path    = source.path()
        if .path.count and .size > DirectBytes
        {
            .version = try source.fileVersion()
            var limit = FirstWindowBytes
            while limit < .size
            {
                // A window without a whole group of pictures is no reason to give up.
                var refusal: Swag.Error
                let window = catch .buildWindow(limit, isPrefix: true) into refusal orelse null
                if window
                {
                    if window.info.frameCount or window.holdsSoundAlone()
                    {
                        .publish(window)
                        .estimatedEnd = .estimateEnd(source, window, limit)
                        .startWorker(limit)
                        return
                    }

                    // The rest of the file can hold pictures.
                    Memory.delete(window)
                    break
                }

                limit *= WindowGrowth
            }
        }

        let window = Memory.new!{T}()
        defer #fail Memory.delete(window)
        try window.build(source, isPrefix: false, options: options, cancel: null)
        .publish(window)
        Atomic.exchange(ref .isComplete, 1)
    }

    // The times near the end of the file say when it ends. Without them, or when a break of the
    // clock makes them absurd, the average rate of the beginning does.
    private mtd estimateEnd(source: *ByteSource, window: *T, limit: u64)->f64
    {
        let proportional = window.endInSeconds() * cast(f64, .size) / cast(f64, limit)
        let stated       = catch window.estimateEnd(source) orelse 0
        let isPlausible  = stated > proportional / 8 and stated < proportional * 8
        return isPlausible ? stated : proportional
    }

    private mtd buildWindow(limit: u64, isPrefix: bool)->maybe *T fail
    {
        var layout = PrefixLayout{limit, ref .cancel}
        var source = try ByteSource.openFile(.path.toString(), .ReadWrite | .Delete, ref layout)
        if not (try source.fileVersion()).sameFile(.version)
        {
            fail InvalidFormatError{"video file was replaced while it was open"}
        }

        let window = Memory.new!{T}()
        defer #fail Memory.delete(window)
        try window.build(ref source, isPrefix, .options, ref .cancel)
        return window
    }

    private mtd publish(window: *T)
    {
        let slot = Atomic.get(ref .count)
        .windows[slot] = window
        Atomic.exchange(ref .count, slot + 1)
    }

    private mtd startWorker(first: u64)
    {
        let index: *ProgressiveIndex!{T} = me
        .worker.start(.Background)
        .task.submit(func|index, first|() { index.indexRest(first) }, executor: ref .worker)
    }

    // Publishes longer and longer windows, and the complete index at the end.
    private mtd indexRest(first: u64)
    {
        while Atomic.get(ref g_HoldIndexing) and not Atomic.get(ref .cancel)
        {
            Threading.Thread.sleep(1_ms)
        }

        var limit = first * WindowGrowth
        while limit <= .size / 2 and not Atomic.get(ref .cancel)
        {
            if let window = catch .buildWindow(limit, isPrefix: true) orelse null
            {
                .publish(window)
            }

            limit *= WindowGrowth
        }

        var refusal: Swag.Error
        let window = catch .buildWindow(.size, isPrefix: false) into refusal orelse null
        if window
        {
            .publish(window)
        }
        else
        {
            .failure = Core.Errors.message(refusal.value())
        }

        Atomic.exchange(ref .isComplete, 1)
    }

    // Returns the longest index there is.
    mtd const latest()->*T => unwrap .windows[Atomic.get(cast #unconst(*u32, ref .count)) - 1]

    // Whether another window can still come.
    mtd const isGrowing()->bool => Atomic.get(cast #unconst(*u32, ref .isComplete)) == 0

    private mtd const isWhole()->bool => Atomic.get(cast #unconst(*u32, ref .isComplete)) != 0 and .failure.isEmpty()

    // Returns the index picture `rank` is decoded with, and waits for it when none covers it yet.
    //
    // The index in use keeps its decoder while it can: another one starts at the last clean point.
    mtd select(rank: u64)->*T fail
    {
        for
        {
            // Read first: the last window is published before this says so.
            let isLast = Atomic.get(ref .isComplete) != 0
            let window = unwrap .windows[.current]
            if rank < window.info.frameCount
            {
                return window
            }

            if rank < .latest().info.frameCount
            {
                .current = Atomic.get(ref .count) - 1
                continue
            }

            if isLast
            {
                break
            }

            try checkCancelled(ref .cancel)
            Threading.Thread.sleep(1_ms)
        }

        if .failure.count
        {
            fail UnsupportedFormatError{Errors.mkString(.failure.toString())}
        }

        fail BadParameterError{"video frame index exceeds the stream frame count"}
    }

    // Returns the index that decodes the picture `select` was last asked for.
    mtd decoding()->*T => unwrap .windows[.current]

    // Reports whether the whole stream is indexed. Fails when it cannot be.
    mtd const checkComplete()->bool fail
    {
        if not Atomic.get(cast #unconst(*u32, ref .isComplete))
        {
            return false
        }

        if .failure.count
        {
            fail UnsupportedFormatError{Errors.mkString(.failure.toString())}
        }

        return true
    }

    // Returns once the background pass is over, at once when there is none.
    mtd waitForIndex()
    {
        .task.wait()
    }

    mtd requestCancel() { Atomic.exchange(ref .cancel, 1); }

    // Describes the stream as opening it reports it, without a count that is not final.
    mtd const streamInfo()->StreamInfo
    {
        var result = .latest().info
        result.frameCount = .frameCount()
        return result
    }

    // Returns the number of pictures, or zero until the whole stream is indexed.
    mtd const frameCount()->u64 => .isWhole() ? .latest().info.frameCount : 0

    mtd const frameRate()->FrameRate => .latest().info.frameRate

    mtd const durationInSeconds()->f64
    {
        let info = ref .latest().info
        if .isWhole()
        {
            return info.frameRate.isValid() ? cast(f64, info.frameCount) / info.frameRate.framesPerSecond() : .latest().endInSeconds()
        }

        return Math.max(.latest().endInSeconds(), .estimatedEnd)
    }

    // Past what is indexed, ranks and times follow the average rate.
    mtd const frameTimestamp(rank: u64)->f64
    {
        let window = .latest()
        if rank < window.info.frameCount or .isWhole()
        {
            return window.frameTimestamp(rank)
        }

        let rate = window.info.frameRate
        return window.endInSeconds() + cast(f64, rank - window.info.frameCount) / rate.framesPerSecond()
    }

    mtd const frameAtTime(seconds: f64)->u64
    {
        let window = .latest()
        let beyond = seconds - window.endInSeconds()
        if beyond < 0 or .isWhole()
        {
            return window.frameAtTime(seconds)
        }

        let frames = beyond * window.info.frameRate.framesPerSecond()
        return frames < cast(f64, Swag.U32.Max) ? window.info.frameCount + cast(u64, frames) : Swag.U64.Max
    }

    // Returns `rank` itself while the next clean point is not known.
    mtd const syncRankAt(rank: u64)->u64
    {
        let window = .latest()
        let count  = window.info.frameCount
        let sync   = rank < count ? window.syncRankAt(rank) : count
        return sync < count or .isWhole() ? sync : rank
    }
}
