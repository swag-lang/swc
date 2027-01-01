#global #[Swag.StrictSafety]
//! Format: Format-neutral frame threading.
//! Supported: Decoding a bounded number of pictures at once, each on the thread that owns its decoder state.
//! Not supported: Codec state, sample selection and display order, which belong to each stream.
//! Role: This file owns the lanes of frame-threaded codecs and the decode order of their pictures.
//
#global internal

using Core

// A lane index that names no lane.
const NoFrameLane = Swag.U32.Max

// How many pixels of picture one lane is worth.
//
// Lanes exist to keep a real-time consumer fed, and what a consumer needs is a rate of pixels: a
// 4K stream wants every lane the budget allows, while a 1080p one decodes several times faster
// than any clock asks for on four of them, and sixteen would only hold three times the memory to
// race further ahead of a queue that is already full. One lane per half megapixel gives four at
// 1080p and the full set at 4K.
private const PixelsPerLane = 480_000_u64
private const MinLanes      = 2_u32

// How much memory the pictures in flight may use together on any machine, and the part of the memory of a
// larger one. Past a handful of lanes a stream already decodes several times faster than any clock
// asks for, so the budget buys back the memory rather than the speed.
private const MinLaneMemory   = 640 * 1024 * 1024_u64
private const LaneMemoryShare = 32_u64

// Returns how many lanes a stream uses, from the pixels of one picture and the
// memory that a lane needs to decode it.
//
// A lane has its own thread, outside the job pool, and the thread that asked for a picture only
// waits for one. A lane that waits for rows of its reference uses no processor either, so two
// lanes more than the job workers keep every processor busy on a stream whose B pictures wait
// for the P picture after them.
func frameLaneCount(pixels, laneBytes: u64)->u32
{
    let processors = frameThreadProcessors()
    if processors <= 1
    {
        return 1
    }

    let useful     = Math.max((pixels + PixelsPerLane - 1) / PixelsPerLane, cast(u64, MinLanes))
    let affordable = laneBytes ? Math.max(Hardware.memoryShare(MinLaneMemory, LaneMemoryShare) / laneBytes, 1_u64) : Swag.U64.Max
    return cast(u32, Math.min(Math.min(useful, affordable), cast(u64, processors + 2)))
}

// One picture and its display rank.
struct RankedPicture!{F}
{
    #[Swag.View]
    frame: maybe *F
    rank:  u64
}

// One queued lane, with the display rank of its picture.
private struct QueuedLane
{
    lane: u32
    rank: u64
}

// Decodes as many pictures of type `F` at once as [[FrameLanes.resize]] sets.
//
// A stream reserves a lane, prepares a picture with the decoder of that lane, submits the rest of
// the work to [[FrameLanes.tasks]] and queues the lane. It takes the pictures back in the order it
// queued them. Lanes have their own threads, outside the job pool, so the reconstruction and
// deblocking of a picture can use every pool worker without waiting for a job that waits for them.
#[Swag.NoCopy]
struct FrameLanes!{F}
{
    tasks:     Array!{Swag.Task!{maybe *F}}     // The picture each lane decodes, or its error.
    executors: Array!{Swag.Executor}
    reserved:  Array!{bool}

    // The queued lanes in decode order, as a ring.
    queue:      Array!{QueuedLane}
    head:       u32
    queued:     u32
    maxQueued:  u32         // Most lanes ever queued at once.
    count:      u32         // How many lanes are in use, at most those of [[FrameLanes.resize]].
    latest:     u32 = NoFrameLane     // The lane queued last, which holds the newest prediction state.
    hasThreads: bool
}

impl FrameLanes
{
    // Makes room for `count` lanes and uses them all. No lane has started yet.
    mtd resize(count: u32)
        where waits
        where ends .tasks
        where ends .executors
        where ends .reserved
        where ends .queue
        where drops F
    {
        Swag.assert(not .hasThreads and not .queued)
        .tasks.resize(count)
        .executors.resize(count)
        .reserved.resize(count)
        .queue.resize(count)
        .count = count
    }

    // Starts the lane threads, the first time.
    //
    // They run below normal priority. Frame threading deliberately decodes far ahead of whatever
    // consumes the pictures, so a lane is almost always working on something that is not needed
    // yet. There are enough of them to keep a consumer that has to present on a clock off the
    // processor, and a decoder that races ahead while the picture on screen stutters has won
    // nothing.
    mtd start()
    {
        if .hasThreads
        {
            return
        }

        for lane in .count
        {
            .executors[lane].start(.Background)
        }

        .hasThreads = true
    }

    // Stops the lane threads. A picture still waiting for its lane is skipped.
    mtd shutdown()
        where waits
    {
        for lane in .count
        {
            .tasks[lane].cancel()
        }

        for lane in .count
        {
            .executors[lane].close()
        }

        .hasThreads = false
    }

    // Waits for every queued picture, in decode order.
    mtd wait()
        where waits
    {
        for index in .queued
        {
            .tasks[.queue[(.head + index) % cast(u32, .queue.count)].lane].wait()
        }
    }

    // Takes a free lane, or returns [[NoFrameLane]]. The latest lane stays out of it while there
    // are others: the next picture inherits its prediction state.
    mtd reserve()->u32
    {
        for lane in .count where not .reserved[lane] and (.count == 1 or lane != .latest)
        {
            .reserved[lane] = true
            return lane
        }

        return NoFrameLane
    }

    mtd free(lane: u32) { .reserved[lane] = false }

    // Queues the picture that a reserved lane decodes.
    mtd push(lane: u32, rank: u64)
    {
        .queue[(.head + .queued) % cast(u32, .queue.count)] = {lane, rank}
        .queued    += 1
        .maxQueued = Math.max(.maxQueued, .queued)
        .latest    = lane
    }

    // Removes the oldest queued lane and frees it, whatever becomes of its picture.
    private mtd popOldest()->QueuedLane
    {
        Swag.assert(.queued != 0)
        let oldest = .queue[.head]
        .head   = (.head + 1) % cast(u32, .queue.count)
        .queued -= 1
        .free(oldest.lane)
        return oldest
    }

    // Waits for the oldest queued picture and frees its lane. The frame is null when the access
    // unit held no picture; the error of a failed decode goes to the caller.
    mtd takeOldest()->RankedPicture!{F} fail
        where waits
    {
        let oldest = .popOldest()
        return {try .tasks[oldest.lane].take(), oldest.rank}
    }

    // Drops the oldest queued picture and frees its lane. The frame, if any, is left to release.
    mtd dropOldest()->struct { lane: u32, frame: maybe *F }
        where waits
    {
        let lane = .popOldest().lane
        var frame: maybe *F
        if .tasks[lane].isDone()
        {
            frame = catch .tasks[lane].take() orelse null
        }

        return {lane, frame}
    }

    // Forgets the prediction state of the latest lane, once no picture is queued.
    mtd reset()
    {
        Swag.assert(.queued == 0)
        .latest = NoFrameLane
    }
}
