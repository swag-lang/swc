#global namespace Swag

// Selects where a portable computation may run.
public enum ComputePlacement
{
    Auto    // Selects an available implementation. CPU execution needs no device.
    Cpu     // Runs natively without probing for a GPU.
    Gpu     // Requires a compatible hardware GPU.
}

// A rectangular domain whose cells are ordered by column within each row.
public struct Grid2
{
    public readonly
    {
        width:  u32
        height: u32
    }
}

// Builds a two-dimensional domain for `parallel for`. A zero extent contains no cells.
public func grid2(width, height: u32)->Grid2 => {width, height}

// The logical coordinates of an iteration of a two-dimensional `parallel for`.
public struct GridIndex2
{
    public readonly
    {
        x:      u32     // Zero-based column.
        y:      u32     // Zero-based row.
        index:  u64     // Row-major index, which is y times the width plus x.
        width:  u32     // Number of columns in this domain.
        height: u32     // Number of rows in this domain.
    }
}

impl GridIndex2
{
    // Returns a neighbor's row-major index, repeating the closest edge outside the grid.
    public mtd const clampedIndex(dx, dy: s32)->u64
    {
        Swag.require(.width != 0 and .height != 0, "a neighbor requires a nonempty grid")
        let column = Swag.min(Swag.max(cast(s64, .x) + dx, 0_s64), cast(s64, .width) - 1)
        let row    = Swag.min(Swag.max(cast(s64, .y) + dy, 0_s64), cast(s64, .height) - 1)
        return cast(u64, row) * .width + cast(u64, column)
    }

    // Returns a neighbor's row-major index, continuing at the opposite edge.
    public mtd const wrappedIndex(dx, dy: s32)->u64
    {
        Swag.require(.width != 0 and .height != 0, "a neighbor requires a nonempty grid")
        let column = wrapGridCoordinate(cast(s64, .x) + dx, .width)
        let row    = wrapGridCoordinate(cast(s64, .y) + dy, .height)
        return cast(u64, row) * .width + cast(u64, column)
    }

    // Returns a neighbor's row-major index, reflecting within the edges without repeating them.
    public mtd const mirroredIndex(dx, dy: s32)->u64
    {
        Swag.require(.width != 0 and .height != 0, "a neighbor requires a nonempty grid")
        let column = mirrorGridCoordinate(cast(s64, .x) + dx, .width)
        let row    = mirrorGridCoordinate(cast(s64, .y) + dy, .height)
        return cast(u64, row) * .width + cast(u64, column)
    }

    // Reads a shifted cell or returns a constant when either coordinate crosses an edge.
    public mtd const sampleOr(source: [..] const u32, dx, dy: s32, outside: u32)->u32
    {
        let offset = .sampleOffset(source.count, dx, dy)
        return offset == source.count ? outside : source[offset]
    }

    // Preserves the selected f32 value, including the sign of zero.
    public mtd const sampleOr(source: [..] const f32, dx, dy: s32, outside: f32)->f32
    {
        let offset = .sampleOffset(source.count, dx, dy)
        return offset == source.count ? outside : source[offset]
    }

    // An offset equal to count denotes the border and must never be read.
    private mtd const sampleOffset(count: u64, dx, dy: s32)->u64
    {
        Swag.require(.width != 0 and .height != 0, "a neighbor requires a nonempty grid")
        Swag.require(count >= cast(u64, .width) * .height, "the input must cover the grid")
        let column = cast(s64, .x) + dx
        let row    = cast(s64, .y) + dy
        if column < 0 or column >= .width or row < 0 or row >= .height
        {
            return count
        }

        return cast(u64, row) * .width + cast(u64, column)
    }
}

private func wrapGridCoordinate(coordinate, period: s64)->s64
{
    let remainder = coordinate % period
    return remainder < 0 ? remainder + period : remainder
}

private func mirrorGridCoordinate(coordinate, extent: s64)->s64
{
    if extent == 1
    {
        return 0
    }

    let period = 2 * (extent - 1)
    let phase  = wrapGridCoordinate(coordinate, period)
    return phase < extent ? phase : period - phase
}

// A volume whose columns vary fastest, followed by rows, then layers.
public struct Grid3
{
    public readonly
    {
        width:  u32
        height: u32
        depth:  u32
    }
}

// Builds a three-dimensional domain for `parallel for`. A zero extent contains no cells.
public func grid3(width, height, depth: u32)->Grid3 => {width, height, depth}

// The logical coordinates of an iteration of a three-dimensional `parallel for`.
public struct GridIndex3
{
    public readonly
    {
        x:     u32     // Zero-based column.
        y:     u32     // Zero-based row within the layer.
        z:     u32     // Zero-based layer.
        index: u64     // Row-major index, (z * height + y) * width + x.
    }
}

// The area of a layer fits in u64, but its product with the depth may not.
#[Swag.NoDoc]
internal func __parallelVolumeCountFallible(area: u64, depth: u32)->u64 fail
{
    if depth != 0 and area > U64.Max / depth
    {
        fail ParallelComputeRangeError{"The parallel volume exceeds the 64-bit index width"}
    }

    return area * depth
}

#[Swag.NoDoc]
internal func __parallelVolumeCount(area: u64, depth: u32)->u64
{
    return expect __parallelVolumeCountFallible(area, depth)
}

private struct ParallelProfile
{
    entry:        AtomicValue!{u64}
    grain:        AtomicValue!{u64}
    observations: AtomicValue!{u32}
}

// Bounded hints, local to each runtime artifact. Entries never change owner; when nearby slots
// are occupied, the caller measures its own work without retaining a hint in the table.
private var g_ParallelProfiles:   [256] ParallelProfile
private var g_ParallelTickBudget: AtomicValue!{u64}

private func parallelProfile(entry: u64)->maybe *ParallelProfile
{
    let first = ((entry >> 4) ^ (entry >> 12) ^ (entry >> 20)) & 255
    for offset in 4_u32
    {
        let profile = ref g_ParallelProfiles[(first + offset) & 255]
        var known   = profile.entry.load()
        if known == entry
        {
            return profile
        }

        if known == 0
        {
            known = profile.entry.compareExchange(0, entry)
            if known == 0 or known == entry
            {
                return profile
            }
        }
    }

    return null
}

private func recordParallelCost(profile: maybe *ParallelProfile, count, elapsed: u64)->u64
{
    var budget = g_ParallelTickBudget.load()
    if budget == 0
    {
        // Aim for at least eight microseconds of useful work per partition. The estimate
        // excludes queue publication and joining; those costs must not make cheap work
        // look expensive and perpetuate its dispatch overhead.
        budget = Swag.max(__hostMonotonicFrequency() / 125_000, 1)
        g_ParallelTickBudget.store(budget)
    }

    let duration = Swag.max(elapsed, 1)
    let estimate = cast(f64, count) * cast(f64, budget) / cast(f64, duration)
    let grain    = estimate >= cast(f64, Swag.U64.Max) ? Swag.U64.Max : cast(u64, estimate)
    let result   = Swag.max(grain, 1)
    if profile
    {
        profile.grain.store(result)
    }

    return result
}

// The caller owns the range until every runner joins. Claiming a block advances one cursor;
// accepted nodes stay bounded by the worker count rather than by the number of blocks.
private struct ParallelDispatch
{
    next:        AtomicValue!{u64}
    end:         u64
    step:        u64
    body:        maybe func||(u64, u64)
    cancelScope: maybe *CancelScope     // The caller's cancellation state, observed by every partition.
}

// One runner of a parallel range, submitted to the scheduler as its own unit of work.
#[Swag.NoDoc]
struct ParallelChunk
{
    using node: WorkNode     // Scheduler state and dynamic identity.
    dispatch:   maybe *ParallelDispatch     // Borrowed until all runners have joined.
}

// Runs the compiler-generated body over [begin, end), splitting it across the worker pool.
//
// This is what `parallel for` lowers to. The body is called once per partition with the half-open
// bounds of that partition; every index of the range is covered exactly once, and the call
// returns only after every partition has finished.
//
// Partition boundaries and the order partitions run in are not part of the contract, so a body
// must not depend on either. Every partition observes the caller's cancellation state through
// [[Swag.isCancelled]]; a request does not stop the range by itself. The body can execute on the
// caller or a worker, so everything it reaches must be owned by that partition or safe to share.
// The caller's frame stays alive for the whole call, which makes a `ref` capture of a local valid.
//
// Every iteration starts from the default allocator, whatever allocator is installed around the statement. A body that needs
// another one captures it and installs it.
//
// Cost observations can keep short work on the caller or reduce the number of partitions.
// With fewer than two workers, and under compile-time execution, all work stays on the caller.
//
// A range inside another range partitions across the same pool: one process has one worker
// budget, so nesting does not multiply execution resources. The inner statement still publishes
// partitions, and while the outer one occupies every worker most of them are claimed back by the
// thread that submitted them, which is what nesting costs.
#[Swag.NoDoc]
internal func __parallelRange(begin, end: u64, body: func||(u64, u64))
{
    let entry = cast(u64, cast(*const ClosureValue, ref body).invoke)
    parallelRange(begin, end, body, entry)
}

// The first published error owns a copied payload and retains its message storage. It stays
// valid even if its originating worker releases that storage before the caller's capture ends.
#[Swag.NoCopy]
private struct ParallelFailure
{
    mutex:      Mutex
    ownedError: maybe *ErrorRecord
}

impl ParallelFailure
{
    mtd record(error: any)
    {
        .mutex.lock()
        defer .mutex.unlock()
        if .ownedError != null
        {
            return
        }

        .ownedError = __copyErrRecord(error)
    }

    mtd opDrop()
    {
        __releaseErrRecord(.ownedError)
        .ownedError = null
    }
}

// Explicit try/catch/expect owns this call. A failing partition stops its remaining iterations;
// other partitions finish, then the first published error is raised on the caller. Effects are
// not rolled back, and no cancellation or deterministic error order is implied.
#[Swag.NoDoc]
internal func __parallelRangeFallible(begin, end: u64, body: func||(u64, u64) fail) fail
{
    var failure: ParallelFailure
    let entry     = cast(u64, cast(*const ClosureValue, ref body).invoke)
    let partition = func|ref body, ref failure|(first, last: u64)
    {
        catch body(first, last) as e { failure.record(e) }
    }

    parallelRange(begin, end, partition, entry)

    if failure.ownedError != null
    {
        __setOwnedErrRecord(failure.ownedError)
    }
}

// Every turn starts from the default allocator: the caller runs turns too, or all of them, and what a turn keeps cannot
// depend on the thread that ran it.
private func parallelRange(begin, end: u64, body: func||(u64, u64), entry: u64)
{
    if end <= begin
    {
        return
    }

    let context  = Swag.getContext()
    let previous = context.allocator
    context.allocator = context.defaultAllocator orelse previous
    runParallelRange(begin, end, body, entry)
    context.allocator = previous
}

private func runParallelRange(begin, end: u64, body: func||(u64, u64), entry: u64)
{
    var count = end - begin
    if count == 1 or Swag.jit() or hasSerialWorkerPool()
    {
        body(begin, end)
        return
    }

    let profile = parallelProfile(entry)
    var grain   = profile ? profile.grain.load() : 0_u64
    var first   = begin
    if grain == 0
    {
        // A cold or uncached loop tries one real iteration before acquiring execution resources.
        // The local estimate remains useful even when the hint table has no available slot.
        let started = __hostMonotonicTicks()
        body(first, first + 1)
        grain = recordParallelCost(profile, 1, __hostMonotonicTicks() - started)
        first += 1
        count -= 1
    }

    // Amortize the clock reads on repeated short loops. A stale observation can only change
    // placement; every call still executes its complete range and joins all accepted work.
    let measure = profile and (profile.observations.add(1) & 15) == 0

    // Asking for the worker count starts the pool, which a range worth one partition must not do.
    var chunks = count / grain
    if chunks > 1
    {
        chunks = Swag.min(chunks, cast(u64, workerCount()))
    }

    if chunks <= 1
    {
        let started = measure ? __hostMonotonicTicks() : 0_u64
        body(first, end)
        if measure
        {
            discard recordParallelCost(profile, count, __hostMonotonicTicks() - started)
        }

        return
    }

    dispatchParallelRange(first, end, chunks, grain, body, profile, measure)
}

// Keep the partition storage out of serial calls, including empty and nested short loops.
// Inlining would put the full worker array and its stack probes back in their entry frame.
#[Swag.NoInline]
private func dispatchParallelRange(begin, end, chunks, grain: u64, body: func||(u64, u64), profile: maybe *ParallelProfile, measure: bool)
{
    // Several blocks per runner let an idle runner take remaining work from a costly region.
    // The cost hint still imposes a minimum useful block size. At most eight times as many
    // blocks as runners bound cursor contention and closure calls on large uniform ranges.
    let count    = end - begin
    let balanced = (count - 1) / (chunks * 8) + 1
    var dispatch: ParallelDispatch
    dispatch.end         = end
    dispatch.step        = Swag.max(balanced, grain)
    dispatch.body        = body
    dispatch.cancelScope = Swag.getContext().cancelScope

    // Reserve useful work for the caller before publishing nodes, so worker startup cannot
    // consume its whole sample or leave it idle while a few expensive iterations remain.
    let firstEnd = begin + dispatch.step
    dispatch.next.store(firstEnd)
    var slices: [MaxWorkers] ParallelChunk

    for index in chunks
    {
        let slice = ref slices[index]
        slice.dispatch   = ref dispatch
        slice.node.entry = ref parallelChunkEntry

        // The caller participates directly, so its runner is never queued.
        if index != 0
        {
            submitWork(ref slice.node)
        }
    }

    let started = measure ? __hostMonotonicTicks() : 0_u64
    body(begin, firstEnd)
    let completed = dispatch.step + runParallelChunk(ref slices[0])
    if measure
    {
        discard recordParallelCost(profile, completed, __hostMonotonicTicks() - started)
    }

    for index in 1 until chunks
    {
        waitWork(ref slices[index].node)
    }
}

// Runs one queued runner, on a worker or on a joining thread, under the caller's cancellation state.
private func parallelChunkEntry(node: *WorkNode)
{
    let chunk    = assume cast (*ParallelChunk, node)
    let context  = Swag.getContext()
    let previous = context.cancelScope
    if let dispatch = chunk.dispatch
    {
        context.cancelScope = dispatch.cancelScope
    }

    discard runParallelChunk(chunk)
    context.cancelScope = previous
}

private func runParallelChunk(chunk: *ParallelChunk)->u64
{
    let dispatch = chunk.dispatch
    if not dispatch
    {
        return 0
    }

    let body = dispatch.body
    if not body
    {
        return 0
    }

    var completed = 0_u64
    var first     = dispatch.next.load()
    while first < dispatch.end
    {
        let count    = Swag.min(dispatch.end - first, dispatch.step)
        let last     = first + count
        let observed = dispatch.next.compareExchange(first, last)
        if observed != first
        {
            first = observed
            continue
        }

        body(first, last)
        completed += count
        first     = dispatch.next.load()
    }

    return completed
}

// Splits a slice into parts of the same size, one for each turn of a `parallel for`.
//
// [[Swag.partsOf]] makes one. It refers to the slice, which it does not own. The last part is shorter when the size does not
// divide the number of elements. In a source with [[Swag.StrictSafety]], a turn can write the part of its own index, since no other turn
// has it.
//
// ```swag
// var pixels: [6] u32
// let rows = Swag.partsOf(pixels, 3)
// parallel for |rows| index in rows.count()
// {
//     for ref pixel in rows[index]
//     {
//         deref pixel = cast(u32, index)
//     }
// }
// ```
struct Parts!{T}
{
    private
    {
        total:  u64     // Number of parts, or zero when the first part has its own size
        values: [..] T
        size:   u64     // Elements of a part. When `total` is zero, the 32 high bits have those of the first part
    }
}

impl Parts
{
    // Returns the number of parts.
    mtd const count()->u64
    {
        if .total != 0 or .values.count == 0
        {
            return .total
        }

        let size = .size & Swag.U32.Max
        return 1 + (.values.count - (.size >> 32) + size - 1) / size
    }

    // Returns the number of parts, for `#countof` and a loop.
    mtd const opCount()->u64 => .count()

    // Returns the part `index`, which panics when there is none.
    mtd const opIndex(index: u64)->[..] T
    {
        if index >= .total
        {
            return .shiftedPart(index)
        }

        let first = index * .size
        return Swag.makeSlice(.values.buffer + first, Swag.min(.size, .values.count - first))
    }

    // Returns the part `index` counted from the last one, which has the index 0. Panics when there is none.
    //
    // A turn can write it as the part of its index, for rows that are stored in the other order. A loop that uses `parts[index]` and
    // `parts.fromEnd(index)` is refused in a source with [[Swag.StrictSafety]]: two turns can have the same part.
    mtd const fromEnd(index: u64)->[..] T
    {
        let count = .count()
        if index >= count
        {
            Swag.panic("there is no part with this index", #curlocation)
        }

        return me[count - 1 - index]
    }

    // Returns a part of a splitter whose first one is shorter. Panics when there is none.
    #[Swag.NoInline]
    private mtd const shiftedPart(index: u64)->[..] T
    {
        if .total != 0 or index >= .count()
        {
            Swag.panic("there is no part with this index", #curlocation)
        }

        if index == 0
        {
            return Swag.makeSlice(.values.buffer, .size >> 32)
        }

        let size  = .size & Swag.U32.Max
        let start = (.size >> 32) + (index - 1) * size
        return Swag.makeSlice(.values.buffer + start, Swag.min(size, .values.count - start))
    }
}

// Returns the parts of `size` elements of `values`, in their order. A `size` of zero panics.
//
// The first part has `first` elements instead, when it is not zero. Rows that are stored from the last one to the first one, and that are
// split from the first one, have their short part there. A `first` above `size` panics, and so does a part of more than 4,294,967,295
// elements after a shorter one.
func partsOf!{T}(values: [..] T, size: u64, first = 0_u64)->Parts!{T}
{
    if size == 0
    {
        Swag.panic("a part needs at least one element", #curlocation)
    }

    if first > size
    {
        Swag.panic("the first part cannot have more elements than the others", #curlocation)
    }

    // Without a shorter part, a part costs one test and nothing else for its bounds.
    if first != 0 and first != size and values.count != 0
    {
        if size > Swag.U32.Max
        {
            Swag.panic("the parts are too large to have a shorter one first", #curlocation)
        }

        return {total: 0, values: values, size: size | (Swag.min(first, values.count) << 32)}
    }

    let count = values.count / size + (values.count % size == 0 ? 0_u64 : 1_u64)
    return {total: count, values: values, size: size}
}

// Holds the two sides of a slice that [[Swag.splitAt]] cut. They have no element in common.
struct Cut!{T}
{
    before: [..] T     // The elements before the position
    after:  [..] T     // The element at the position, and those after it
}

// Cuts `values` in two at `position`: the elements before it, and the others. A position after the last element panics, and the number of
// elements is a position too: nothing is after it.
//
// In a source with [[Swag.StrictSafety]], the two sides are apart: a task can write one while something else uses the other. A side can be
// cut again.
//
// ```swag
// var values: [6] u32 = [1, 2, 3, 0, 0, 0]
// let cut = Swag.splitAt(values, 3)
// let before = cut.before
// let parts = Swag.partsOf(cut.after, 1)
// parallel for |before, parts| index in parts.count()
// {
//     let part = parts[index]
//     part[0] = before[index] * 2
// }
// ```
func splitAt!{T}(values: [..] T, position: u64)->Cut!{T}
{
    if position > values.count
    {
        Swag.panic("a slice is cut at one of its elements, or at its end", #curlocation)
    }

    return {Swag.makeSlice(values.buffer, position), Swag.makeSlice(values.buffer + position, values.count - position)}
}

// Splits a slice into lanes: ranges of whole rows whose numbers of rows differ by one at most. See [[Swag.lanesOf]].
//
// A turn of a `parallel for` has the lane of its index. The tasks of a group take theirs one by one: [[Swag.Lanes.take]] never gives the
// same lane twice. In a source with [[Swag.StrictSafety]], a turn or a task can write its lane, and nothing else of the slice.
//
// ```swag
// var pixels: [40] u32
// var lanes = Swag.lanesOf(pixels, 8, 2)
// var group: Swag.TaskGroup
// for lanes.count()
// {
//     let lane = lanes.take()
//     group.spawn(func|lane|() { lane[0] = 1; })
// }
//
// try group.join()
// ```
struct Lanes!{T}
{
    private
    {
        values: [..] T
        unit:   u64     // Elements of a row
        total:  u32     // Number of lanes
        taken:  u32     // Lanes that `take` gave
    }
}

impl Lanes
{
    // Returns the number of lanes.
    mtd const count()->u64 => .total

    // Returns the number of lanes, for `#countof` and a loop.
    mtd const opCount()->u64 => .total

    // Returns the number of the first row of the lane `index`. The number of lanes gives the number of rows.
    mtd const firstRow(index: u64)->u64
    {
        if index > .total
        {
            Swag.panic("there is no lane with this index", #curlocation)
        }

        // The first lanes have the rows that are left.
        let rows = .rows()
        return .total == 0 ? 0 : index * (rows / .total) + Swag.min(index, rows % .total)
    }

    // Returns the lane `index`, which panics when there is none.
    mtd const opIndex(index: u64)->[..] T
    {
        if index >= .total
        {
            Swag.panic("there is no lane with this index", #curlocation)
        }

        let first = .firstRow(index) * .unit
        return Swag.makeSlice(.values.buffer + first, Swag.min(.firstRow(index + 1) * .unit, .values.count) - first)
    }

    // Returns the next lane, from the first one, for a task that has it alone. Panics when every lane was taken.
    mtd take()->[..] T
    {
        let index = .taken
        if index >= .total
        {
            Swag.panic("every lane was taken", #curlocation)
        }

        .taken += 1
        return me[index]
    }

    private mtd const rows()->u64 => .values.count / .unit + (.values.count % .unit == 0 ? 0_u64 : 1_u64)
}

// Returns at most `lanes` lanes of `values`, whose rows have `unit` elements. There are never more lanes than rows.
//
// The last row is shorter when `unit` does not divide the number of elements. A `unit` or a number of `lanes` of zero panics.
func lanesOf!{T}(values: [..] T, unit, lanes: u64)->Lanes!{T}
{
    if unit == 0
    {
        Swag.panic("a row needs at least one element", #curlocation)
    }

    if lanes == 0
    {
        Swag.panic("a slice needs at least one lane", #curlocation)
    }

    let rows = values.count / unit + (values.count % unit == 0 ? 0_u64 : 1_u64)
    return {values: values, unit: unit, total: cast(u32, Swag.min(Swag.min(lanes, rows), cast(u64, Swag.U32.Max)))}
}

// Splits the rows of a slice into tiles of the same size, so that each turn of a `parallel for` has one of its own. See [[Swag.tilesOf]].
//
// The tiles are numbered from the left to the right, then row of tiles after row of tiles. In a source with [[Swag.StrictSafety]], a
// turn can write `tiles[index]`, and nothing else of the slice.
//
// ```swag
// var pixels: [32] u32
// let columns = Swag.tilesOf(pixels, 8, 2, 4)
// parallel for |columns| index in columns.count()
// {
//     let column = columns[index]
//     for y in column.count()
//     {
//         column[y][0] = cast(u32, index)
//     }
// }
// ```
struct Tiles!{T}
{
    private
    {
        values: [..] T
        stride: u64     // Elements of a row
        width:  u32     // Elements of a row of a tile
        height: u32     // Rows of a tile
        across: u32     // Tiles beside each other
        first:  u32     // Rows of the first row of tiles
    }
}

// Holds the rows of one tile of [[Swag.Tiles]].
struct Tile!{T}
{
    private
    {
        values: [..] T     // From its first element to its last one, with what other tiles have between its rows
        stride: u64
        rows:   u64
        size:   u64
    }
}

impl Tiles
{
    // Returns the number of tiles.
    mtd const count()->u64
    {
        let rows = .values.count / .stride
        return rows == 0 ? 0 : .across * (1 + (rows - .first + .height - 1) / .height)
    }

    // Returns the number of tiles, for `#countof` and a loop.
    mtd const opCount()->u64 => .count()

    // Returns the tile `index`, which panics when there is none.
    mtd const opIndex(index: u64)->Tile!{T}
    {
        if index >= .count()
        {
            Swag.panic("there is no tile with this index", #curlocation)
        }

        let left   = index % .across * .width
        let down   = index / .across
        let top    = down == 0 ? 0 : .first + (down - 1) * .height
        let size   = Swag.min(cast(u64, .width), .stride - left)
        let rows   = Swag.min(down == 0 ? cast(u64, .first) : .height, .values.count / .stride - top)
        let first  = top * .stride + left
        let length = (rows - 1) * .stride + size
        return {values: Swag.makeSlice(.values.buffer + first, length), stride: .stride, rows: rows, size: size}
    }

    // Returns at most `count` runs of tiles that follow each other, whose numbers of tiles differ by one at most. There are never more runs
    // than tiles. A `count` of zero panics.
    //
    // It is for work that is cut by the number of workers, when a worker needs a scratch or stops at its first error. In a source with
    // [[Swag.StrictSafety]], a turn or a task can write the tiles of its run.
    //
    // ```swag
    // var pixels: [64] u32
    // let tiles = Swag.tilesOf(pixels, 8, 4, 4)
    // var runs  = tiles.runs(2)
    // var group: Swag.TaskGroup
    // for runs.count()
    // {
    //     let run = runs.take()
    //     group.spawn(func|run|()
    //     {
    //         for i in run.count()
    //         {
    //             run[i][0][0] = cast(u32, run.first() + i)
    //         }
    //     })
    // }
    //
    // try group.join()
    // ```
    mtd const runs(count: u64)->TileRuns!{T}
    {
        if count == 0
        {
            Swag.panic("tiles need at least one run", #curlocation)
        }

        let total = .count()
        if total > Swag.U32.Max
        {
            Swag.panic("there are too many tiles for runs", #curlocation)
        }

        return {tiles: deref me, total: cast(u32, Swag.min(count, total)), taken: 0}
    }
}

// Splits tiles into ranges that follow each other, for a `parallel for` or for the tasks of a group. See [[Swag.Tiles.runs]].
struct TileRuns!{T}
{
    private
    {
        tiles: Tiles!{T}
        total: u32     // Number of runs
        taken: u32     // Runs that `take` gave
    }
}

// Holds tiles that follow each other in the order of [[Swag.Tiles]].
struct TileRun!{T}
{
    private
    {
        tiles: Tiles!{T}
        start: u32
        size:  u32
    }
}

impl TileRuns
{
    // Returns the number of runs.
    mtd const count()->u64 => .total

    // Returns the number of runs, for `#countof` and a loop.
    mtd const opCount()->u64 => .total

    // Returns the run `index`, which panics when there is none.
    mtd const opIndex(index: u64)->TileRun!{T}
    {
        if index >= .total
        {
            Swag.panic("there is no run of tiles with this index", #curlocation)
        }

        // The first runs have the tiles that are left.
        let count = .tiles.count()
        let least = count / .total
        let more  = count % .total
        return {tiles: .tiles,
                start: cast(u32, index * least + Swag.min(index, more)),
                size: cast(u32, least + (index < more ? 1_u64 : 0_u64))}
    }

    // Returns the next run, from the first one, for a task that has it alone. Panics when every run was taken.
    mtd take()->TileRun!{T}
    {
        let index = .taken
        if index >= .total
        {
            Swag.panic("every run of tiles was taken", #curlocation)
        }

        .taken += 1
        return me[index]
    }
}

impl TileRun
{
    // Returns the number in [[Swag.Tiles]] of the first tile of the run.
    mtd const first()->u64 => .start

    // Returns the number of tiles.
    mtd const count()->u64 => .size

    // Returns the number of tiles, for `#countof` and a loop.
    mtd const opCount()->u64 => .size

    // Returns the tile `index` of the run, which panics when there is none.
    mtd const opIndex(index: u64)->Tile!{T}
    {
        if index >= .size
        {
            Swag.panic("there is no tile with this index in the run", #curlocation)
        }

        return .tiles[.start + index]
    }
}

impl Tile
{
    // Returns the number of rows.
    mtd const count()->u64 => .rows

    // Returns the number of rows, for `#countof` and a loop.
    mtd const opCount()->u64 => .rows

    // Returns the number of elements of each row.
    mtd const width()->u64 => .size

    // Returns the row `index` of the tile, which panics when there is none.
    mtd const opIndex(index: u64)->[..] T
    {
        if index >= .rows
        {
            Swag.panic("there is no row with this index in the tile", #curlocation)
        }

        return Swag.makeSlice(.values.buffer + index * .stride, .size)
    }
}

// Returns the tiles of `width` elements by `height` rows of `values`, whose rows have `stride` elements.
//
// The last tile of a row and the last row of tiles take what is left. The tiles of the first row have `first` rows when it is not zero,
// for rows that are kept from the bottom to the top. A size of zero, a `first` larger than `height`, or a last row that is not complete,
// panics.
func tilesOf!{T}(values: [..] T, stride: u64, width, height: u32, first = 0_u32)->Tiles!{T}
{
    if stride == 0 or width == 0 or height == 0
    {
        Swag.panic("a tile needs at least one element", #curlocation)
    }

    if first > height
    {
        Swag.panic("the first tiles cannot have more rows than the others", #curlocation)
    }

    let rows   = values.count / stride
    let across = (stride + width - 1) / width
    if rows * stride != values.count or across > Swag.U32.Max
    {
        Swag.panic("the rows of tiles need to be complete", #curlocation)
    }

    let top = Swag.min(cast(u64, first == 0 ? height : first), rows)
    return {values: values, stride: stride, width: width, height: height, across: cast(u32, across), first: cast(u32, top)}
}

// Holds a rectangle of the rows of a slice, for [[Swag.Rects]].
struct Rect2
{
    left, top:     u32     // Its first element in a row, and its first row
    width, height: u32
}

// Splits the rows of a slice into rectangles that a table gives, so that each turn of a `parallel for` has one of its own.
//
// [[Swag.rectsOf]] copies the table and fails when two rectangles meet or when one leaves the rows. It is for places that come from a file:
// [[Swag.tilesOf]] is enough for tiles of the same size. In a source with [[Swag.StrictSafety]], a turn can write `rects[index]`,
// and nothing else of the slice.
//
// ```swag
// var pixels: [32] u32
// let rects = try Swag.rectsOf(pixels, 8, [{0, 0, 3, 4}, {3, 0, 5, 1}])
// parallel for |const rects| index in rects.count()
// {
//     let rect = rects[index]
//     for y in rect.count()
//     {
//         rect[y][0] = cast(u32, index)
//     }
// }
// ```
#[Swag.NoCopy]
struct Rects!{T}
{
    private
    {
        values: [..] T
        stride: u64           // Elements of a row
        table:  RectTable     // A type of its own, so that `Rects` is a view of the values and owns no more than the table
    }
}

// Owns the rectangles of [[Swag.Rects]].
#[Swag.NoCopy]
private struct RectTable
{
    items:     maybe [*] Rect2
    total:     u64     // Number of rectangles
    allocator: maybe IAllocator
}

private impl RectTable
{
    mtd opDrop()
    {
        if let items = .items
        {
            releaseIndices(unwrap .allocator, cast([*] u64, items), .total * 2)
        }

        .items = null
        .total = 0
    }
}

impl Rects
{
    // Returns the number of rectangles.
    mtd const count()->u64 => .table.total

    // Returns the number of rectangles, for `#countof` and a loop.
    mtd const opCount()->u64 => .table.total

    // Returns the rectangle `index`, which panics when there is none.
    mtd const opIndex(index: u64)->Tile!{T}
    {
        if index >= .table.total
        {
            Swag.panic("there is no rectangle with this index", #curlocation)
        }

        return rectOf(.values, .stride, (unwrap .table.items)[index])
    }

    // Returns at most `count` runs of rectangles that follow each other, whose numbers of rectangles differ by one at most. There are never
    // more runs than rectangles. A `count` of zero panics. See [[Swag.Tiles.runs]].
    mtd const runs(count: u64)->RectRuns!{T}
        where result from me
    {
        if count == 0
        {
            Swag.panic("rectangles need at least one run", #curlocation)
        }

        return {values: .values, stride: .stride, items: .table.items, size: .table.total, total: cast(u32, Swag.min(Swag.min(count, .table.total), cast(u64, Swag.U32.Max))), taken: 0}
    }
}

// Splits rectangles into ranges that follow each other, for a `parallel for` or for the tasks of a group. See [[Swag.Rects.runs]].
struct RectRuns!{T}
{
    private
    {
        values: [..] T
        stride: u64
        items:  maybe [*] const Rect2
        size:   u64     // Number of rectangles
        total:  u32     // Number of runs
        taken:  u32     // Runs that `take` gave
    }
}

// Holds rectangles that follow each other in the order of [[Swag.Rects]].
struct RectRun!{T}
{
    private
    {
        values: [..] T
        stride: u64
        items:  maybe [*] const Rect2     // Those of the run
        start:  u32
        size:   u32
    }
}

impl RectRuns
{
    // Returns the number of runs.
    mtd const count()->u64 => .total

    // Returns the number of runs, for `#countof` and a loop.
    mtd const opCount()->u64 => .total

    // Returns the run `index`, which panics when there is none.
    mtd const opIndex(index: u64)->RectRun!{T}
    {
        if index >= .total
        {
            Swag.panic("there is no run of rectangles with this index", #curlocation)
        }

        // The first runs have the rectangles that are left.
        let least = .size / .total
        let more  = .size % .total
        let start = index * least + Swag.min(index, more)
        return {values: .values,
                stride: .stride,
                items: unwrap .items + start,
                start: cast(u32, start),
                size: cast(u32, least + (index < more ? 1_u64 : 0_u64))}
    }

    // Returns the next run, from the first one, for a task that has it alone. Panics when every run was taken.
    mtd take()->RectRun!{T}
    {
        let index = .taken
        if index >= .total
        {
            Swag.panic("every run of rectangles was taken", #curlocation)
        }

        .taken += 1
        return me[index]
    }
}

impl RectRun
{
    // Returns the number in [[Swag.Rects]] of the first rectangle of the run.
    mtd const first()->u64 => .start

    // Returns the number of rectangles.
    mtd const count()->u64 => .size

    // Returns the number of rectangles, for `#countof` and a loop.
    mtd const opCount()->u64 => .size

    // Returns the rectangle `index` of the run, which panics when there is none.
    mtd const opIndex(index: u64)->Tile!{T}
    {
        if index >= .size
        {
            Swag.panic("there is no rectangle with this index in the run", #curlocation)
        }

        return rectOf(.values, .stride, (unwrap .items)[index])
    }
}

// Returns the rectangles of a table in `values`, whose rows have `stride` elements. The last row can be shorter.
//
// Fails with [[Swag.PartsMeet]] when a rectangle leaves the rows or meets another one. Rectangles that share an edge are apart. A rectangle
// without a row or a column reaches nothing, so that its place is not checked.
func rectsOf!{T}(values: [..] T, stride: u64, rects: [..] const Rect2)->Rects!{T} fail
    where result from values
{
    if rects.count == 0
    {
        return {values: values, stride: stride}
    }

    let allocator = __runtimeAllocator()
    if not areInside(values.count, stride, rects) or not areApart(allocator, rects)
    {
        fail PartsMeet{}
    }

    let items = cast([*] Rect2, allocateIndices(allocator, rects.count * 2))
    for rect, i in rects
    {
        items[i] = rect
    }

    return {values: values, stride: stride, table: {items, rects.count, allocator}}
}

// Raised by [[Swag.rectsOf]] and [[Swag.Partition.from]] when the table would give something twice, or something that is not there.
struct PartsMeet
{
    using base: BaseError = {"two parts of the table meet, or one is outside"}
}

// Returns the rows of a rectangle that [[Swag.rectsOf]] checked.
#[Swag.Inline]
private func rectOf!{T}(values: [..] T, stride: u64, rect: Rect2)->Tile!{T}
{
    if rect.width == 0 or rect.height == 0
    {
        return {values: values[until 0], stride: stride, rows: 0, size: 0}
    }

    let first  = rect.top * stride + rect.left
    let length = (cast(u64, rect.height) - 1) * stride + rect.width
    return {values: Swag.makeSlice(values.buffer + first, length), stride: stride, rows: rect.height, size: rect.width}
}

// Returns whether rectangles are inside the rows of `count` elements. The places can be any number: nothing here can wrap.
private func areInside(count, stride: u64, rects: [..] const Rect2)->bool
{
    for rect in rects where rect.width != 0 and rect.height != 0
    {
        let right = cast(u64, rect.left) + rect.width
        let last  = cast(u64, rect.top) + rect.height - 1
        if right > stride or count == 0 or last > (count - 1) / stride or right > count - last * stride
        {
            return false
        }
    }

    return true
}

// Returns whether no rectangle meets another one.
//
// A line goes down the rows. It keeps how many of the rectangles that it crosses start and end at each column, so that a new rectangle
// meets as many of them as start before its right edge, less those that end before its left one.
private func areApart(allocator: IAllocator, rects: [..] const Rect2)->bool
{
    var count: u64
    for rect in rects where rect.width != 0 and rect.height != 0
    {
        count += 1
    }

    if count < 2
    {
        return true
    }

    if rects.count > Swag.U32.Max
    {
        Swag.panic("there are too many rectangles", #curlocation)
    }

    let size    = count * 8 + 2
    let scratch = allocateIndices(allocator, size)
    let columns = Swag.makeSlice(scratch, count * 2)
    let starts  = Swag.makeSlice(scratch + count * 2, count)
    let ends    = Swag.makeSlice(scratch + count * 3, count)
    let lefts   = Swag.makeSlice(scratch + count * 4, count * 2 + 1)
    let rights  = Swag.makeSlice(scratch + count * 6 + 1, count * 2 + 1)
    for i in lefts.count
    {
        lefts[i]  = 0
        rights[i] = 0
    }

    var at: u64
    for rect, i in rects where rect.width != 0 and rect.height != 0
    {
        columns[at * 2]     = rect.left
        columns[at * 2 + 1] = cast(u64, rect.left) + rect.width
        starts[at]          = (cast(u64, rect.top) << 32) | i
        ends[at]            = ((cast(u64, rect.top) + rect.height - 1) << 32) | i
        at                  += 1
    }

    sortIndices(columns)
    sortIndices(starts)
    sortIndices(ends)

    var isApart = true
    var ended: u64
    for start in starts
    {
        // A rectangle whose last row is above this one started before.
        while ends[ended] >> 32 < start >> 32
        {
            let old = rects[ends[ended] & Swag.U32.Max]
            addAt(lefts, rankOf(columns, old.left), -1)
            addAt(rights, rankOf(columns, cast(u64, old.left) + old.width), -1)
            ended += 1
        }

        let rect  = rects[start & Swag.U32.Max]
        let left  = rankOf(columns, rect.left)
        let right = rankOf(columns, cast(u64, rect.left) + rect.width)
        if sumUntil(lefts, right) != sumUntil(rights, left + 1)
        {
            isApart = false
            break
        }

        addAt(lefts, left, 1)
        addAt(rights, right, 1)
    }

    releaseIndices(allocator, scratch, size)
    return isApart
}

// Returns the number of sorted values that are smaller than `value`.
private func rankOf(sorted: [..] const u64, value: u64)->u64
{
    var low  = 0_u64
    var high = sorted.count
    while low < high
    {
        let middle = (low + high) / 2
        if sorted[middle] < value
        {
            low = middle + 1
        }
        else
        {
            high = middle
        }
    }

    return low
}

// Adds to the place `index` of a tree of sums, whose first element is not used.
private func addAt(sums: [..] u64, index: u64, change: s64)
{
    var at = index + 1
    while at < sums.count
    {
        sums[at] = cast(u64, cast(s64, sums[at]) + change)
        at       += at & (~at + #wrap 1)
    }
}

// Returns the sum of the places before `index`.
private func sumUntil(sums: [..] const u64, index: u64)->u64
{
    var result: u64
    var at = index
    while at != 0
    {
        result += sums[at]
        at     &= at - 1
    }

    return result
}

// Sorts numbers in place. The number of steps does not depend on their order.
private func sortIndices(values: [..] u64)
{
    var start = values.count / 2
    var end   = values.count
    while end > 1
    {
        if start != 0
        {
            start -= 1
        }
        else
        {
            end -= 1
            let last = values[end]
            values[end] = values[0]
            values[0]   = last
        }

        // Moves one value down until it is not smaller than those below.
        let value = values[start]
        var root  = start
        while root * 2 + 1 < end
        {
            var child = root * 2 + 1
            if child + 1 < end and values[child] < values[child + 1]
            {
                child += 1
            }

            if values[child] <= value
            {
                break
            }

            values[root] = values[child]
            root         = child
        }

        values[root] = value
    }
}

// Gives to each turn of a `parallel for` an index of its own, from a table that decides the order.
//
// [[Swag.Partition.from]] copies the table and fails when an index comes twice, so that two turns never reach the same element. In a
// source with [[Swag.StrictSafety]], a turn can write `values[partition[index]]`.
//
// ```swag
// var values: [3] u32
// let order = try Swag.Partition.from([2, 0, 1])
// parallel for |ref values, const order| index in order.count()
// {
//     values[order[index]] = cast(u32, index)
// }
// ```
#[Swag.NoCopy]
struct Partition
{
    private
    {
        total:     u64     // Number of indices
        items:     maybe [*] u64
        allocator: maybe IAllocator
    }
}

impl Partition
{
    // Returns the number of indices.
    mtd const count()->u64 => .total

    // Returns the number of indices, for `#countof` and a loop.
    mtd const opCount()->u64 => .total

    // Copies a table of indices. Fails with [[Swag.PartsMeet]] when an index comes twice.
    func from(order: [..] const u64)->Partition fail
    {
        var result: Partition
        if order.count == 0
        {
            return result
        }

        let allocator = __runtimeAllocator()
        let items     = allocateIndices(allocator, order.count)
        result.allocator = allocator
        result.items     = items
        result.total     = order.count

        // Each index has its place in a table that is at most half full, and that holds positions from one on.
        var size = 4_u64
        while size < order.count * 2
        {
            size *= 2
        }

        let places = allocateIndices(allocator, size)
        for i in size
        {
            places[i] = 0
        }

        var isTwice = false
        for value, i in order
        {
            items[i] = value
            var at = ((value ^ (value >> 32)) * #wrap 0x9E3779B97F4A7C15) >> 20 & (size - 1)
            while places[at] != 0 and items[places[at] - 1] != value
            {
                at = (at + 1) & (size - 1)
            }

            isTwice    = isTwice or places[at] != 0
            places[at] = i + 1
        }

        releaseIndices(allocator, places, size)
        if isTwice
        {
            fail PartsMeet{}
        }

        return result
    }

    // Releases the table.
    mtd opDrop()
    {
        if let items = .items
        {
            releaseIndices(unwrap .allocator, items, .total)
        }

        .items = null
        .total = 0
    }

    // Returns the index at the place `index` of the table, which panics when there is none.
    mtd const opIndex(index: u64)->u64
    {
        if index >= .total
        {
            Swag.panic("there is no index at this place of the partition", #curlocation)
        }

        return (unwrap .items)[index]
    }
}

private func allocateIndices(allocator: IAllocator, count: u64)->[*] u64
{
    var request: AllocatorRequest
    request.size = count * #sizeof(u64)
    allocator.alloc(ref request)
    if not request.address
    {
        Swag.panic("cannot allocate a table of indices", #curlocation)
    }

    return cast([*] u64, request.address)
}

private func releaseIndices(allocator: IAllocator, items: [*] u64, count: u64)
{
    var request: AllocatorRequest
    request.address = items
    request.size    = count * #sizeof(u64)
    allocator.free(ref request)
}

// A forced parallel compute operation needs a hardware provider that the program did not link.
public struct ParallelComputeUnavailable
{
    public using base: BaseError
}

// The portable fill cannot address the requested range or represent its arithmetic on the device.
public struct ParallelComputeRangeError
{
    public using base: BaseError
}

private alias ParallelFillProvider = func([..] u32, u32, u32, u32) fail
private var g_ParallelFillProvider: maybe ParallelFillProvider
private var g_ParallelComputeLock:     Mutex

// Registers the optional synchronous provider. The named function stays valid until process exit.
#[Swag.NoDoc]
public func registerParallelFillProvider(provider: ParallelFillProvider)
{
    g_ParallelComputeLock.lock()
    defer g_ParallelComputeLock.unlock()
    g_ParallelFillProvider = provider
}

#[Swag.NoDoc]
public enum ParallelAutoFillState
{
    Cold
    DeviceReady
    PipelineReady
    Unavailable
}

private alias ParallelAutoFillStatus = func()->ParallelAutoFillState
private var g_ParallelAutoFillProvider: maybe ParallelFillProvider
private var g_ParallelAutoFillStatus:   maybe ParallelAutoFillStatus

// Supplies an Auto-only fill service and its scheduling state. Reading state must not open a device.
#[Swag.NoDoc]
public func registerParallelAutoFillProvider(provider: ParallelFillProvider, status: ParallelAutoFillStatus)
{
    g_ParallelComputeLock.lock()
    defer g_ParallelComputeLock.unlock()
    g_ParallelAutoFillProvider = provider
    g_ParallelAutoFillStatus = status
}

private enum ParallelProfileMode: u32
{
    Disabled
    Fill
    Generated
}

private var g_ParallelProfile: ComputeProfile
private var g_ParallelProfileMode: AtomicValue!{u32}

// Installs a measured profile for automatic placement of independent affine u32 fills.
// This affects eligible unqualified parallel loops. Pass null to restore the CPU default.
public func setParallelFillProfile(profile: maybe *const ComputeProfile)
{
    configureParallelProfile(profile, .Fill)
}

// Installs a measured profile for automatic placement of proven independent parallel loops.
// The profile covers affine fills and eligible generated maps. Pass null to restore the CPU default.
public func setParallelComputeProfile(profile: maybe *const ComputeProfile)
{
    configureParallelProfile(profile, .Generated)
}

private func configureParallelProfile(profile: maybe *const ComputeProfile, mode: ParallelProfileMode)
{
    g_ParallelComputeLock.lock()
    defer g_ParallelComputeLock.unlock()
    if let settings = profile
    {
        g_ParallelProfile = deref settings
        g_ParallelProfileMode.store(cast(u32, mode))
    }
    else
    {
        g_ParallelProfileMode.store(cast(u32, ParallelProfileMode.Disabled))
    }
}

// Records the last compiler-proven loop evaluated for automatic placement on this thread.
public struct ParallelPlacementTrace
{
    public readonly
    {
        decided:    bool              // A recognized loop reported a placement.
        decision:   ComputeDecision
        attempted:  bool              // The provider was called for this loop.
        gpuFailure: Error             // The provider's typed error when this loop fell back.
        sourceFile: string = ""       // From the generated shader, if available.
        sourceLine: u32
        sourceColumn: u32
    }
}

private tls var g_ParallelPlacementTrace: maybe *ParallelPlacementTrace

// Reports the final eligible loop in the synchronous body. A nested trace restores its parent
// on return. Unrecognized or explicitly placed loops do not write an Auto decision.
public func traceParallelPlacement(trace: *ParallelPlacementTrace, body: func||() fail) fail
{
    deref trace = {}
    let previous = g_ParallelPlacementTrace
    g_ParallelPlacementTrace = trace
    defer g_ParallelPlacementTrace = previous
    try body()
}

private func beginParallelPlacementTrace(shader: maybe *const ShaderCode = null)->maybe *ParallelPlacementTrace
{
    let trace = g_ParallelPlacementTrace
    if trace
    {
        deref trace = {decided: true, decision: {.Cpu, .NoProfile}}
        if shader
        {
            trace.sourceFile = shader.sourceFile
            trace.sourceLine = shader.sourceLine
            trace.sourceColumn = shader.sourceColumn
        }
    }

    return trace
}

private func parallelHardwareDecision(profile: *const ComputeProfile, state: ParallelAutoFillState,
                                      count, inputBytes: u64)->ComputeDecision
{
    if state == .Unavailable
    {
        return {.Cpu, .GpuFailed}
    }

    let outputBytes = count * #sizeof(u32)
    let work = ComputeWork{nativeUnits: count, gpuUnits: count, uploadBytes: inputBytes, downloadBytes: outputBytes,
                           deviceBytes: inputBytes + outputBytes * 2, pipelineMisses: state == .PipelineReady ? 0 : 1,
                           deviceOpen: state != .Cold, gpuLegal: true}
    return chooseCompute(.Auto, work, profile)
}

private func recordAutoDecision(trace: maybe *ParallelPlacementTrace, decision: ComputeDecision)->bool
{
    let usesGpu = decision.placement == .Gpu
    if trace
    {
        trace.decision = decision
        trace.attempted = usesGpu
    }
    return usesGpu
}

private func recordParallelFailure(trace: maybe *ParallelPlacementTrace, error: any)
{
    if trace
    {
        trace.decision.placement = .Cpu
        trace.decision.reason = .GpuFailed
        trace.gpuFailure.capture(error)
    }
}

private func parallelComputeEnd(count, begin, end: u64, inclusive: bool)->u64 fail
{
    if begin > end or (begin == end and not inclusive)
    {
        return begin
    }

    if inclusive and end == U64.Max
    {
        fail ParallelComputeRangeError{"The last index of the parallel compute range exceeds the device index width"}
    }

    let past = end + (inclusive ? 1_u64 : 0_u64)
    if past > count or past - 1 > U32.Max or past - begin > U32.Max
    {
        fail ParallelComputeRangeError{"The parallel compute range exceeds the destination or the device index width"}
    }

    return past
}

// Runs the compiler-recognized affine fill with the absolute index of each element.
#[Swag.NoDoc]
internal func __parallelFill(values: [..] u32, begin, end: u64, base, factor: u32, inclusive = false) fail
{
    let past = try parallelComputeEnd(values.count, begin, end, inclusive)
    if past == begin
    {
        return
    }

    if cast(u64, factor) * (past - 1) + cast(u64, base) > U32.Max
    {
        fail ParallelComputeRangeError{"The parallel fill result exceeds u32"}
    }

    g_ParallelComputeLock.lock()
    let provider = g_ParallelFillProvider
    g_ParallelComputeLock.unlock()
    if not provider
    {
        fail ParallelComputeUnavailable{"The program has no hardware compute provider"}
    }

    try provider(values[begin until past], cast(u32, begin), base, factor)
}


// Tries the same synthetic shader as the forced fill without changing native error semantics.
// A provider publishes its output only after success, so the caller may run the native closure
// if opening the device, allocating resources, submitting or reading back fails.
#[Swag.NoDoc]
internal func __parallelTryAutoFill(values: [..] u32, begin, end: u64, base, factor: u32, inclusive: bool)->bool
{
    let trace = beginParallelPlacementTrace()
    if g_ParallelProfileMode.load() == 0
    {
        return false
    }
    if __isInterpreted != 0
    {
        if trace { trace.decision.reason = .Unsupported }
        return false
    }

    var past: u64
    catch { past = try parallelComputeEnd(values.count, begin, end, inclusive) } as error
    {
        if trace { trace.decision.reason = .Unsupported }
        return false
    }
    if past != begin and cast(u64, factor) * (past - 1) + cast(u64, base) > U32.Max
    {
        if trace { trace.decision.reason = .Unsupported }
        return false
    }
    if past == begin
    {
        if trace { trace.decision.reason = .SmallHostWork }
        return true
    }

    g_ParallelComputeLock.lock()
    let profile = g_ParallelProfile
    let provider = g_ParallelAutoFillProvider orelse g_ParallelFillProvider
    let status = g_ParallelAutoFillStatus
    let enabled = g_ParallelProfileMode.load() != 0
    g_ParallelComputeLock.unlock()
    if not enabled or not provider
    {
        if trace and enabled { trace.decision.reason = .Unsupported }
        return false
    }

    let state: ParallelAutoFillState = status ? status() : .Cold
    let decision = parallelHardwareDecision(ref profile, state, past - begin, 0)
    if not recordAutoDecision(trace, decision)
    {
        return false
    }

    catch provider(values[begin until past], cast(u32, begin), base, factor) as error
    {
        recordParallelFailure(trace, error)
        return false
    }
    return true
}

// Optional entry for compiler-generated kernels. The first three push words are the storage
// descriptor, logical element count, and first absolute index of the range.
private alias ParallelKernelProvider = func(*const ShaderCode, [..] u32, u32) fail
private var g_ParallelKernelProvider: maybe ParallelKernelProvider

// Registers the optional synchronous provider for generated parallel kernels.
#[Swag.NoDoc]
public func registerParallelKernelProvider(provider: ParallelKernelProvider)
{
    g_ParallelComputeLock.lock()
    defer g_ParallelComputeLock.unlock()
    g_ParallelKernelProvider = provider
}

#[Swag.NoDoc]
internal func __parallelKernel(kernel: *const ShaderCode, values: [..] u32, begin, end: u64, inclusive: bool) fail
{
    let past = try parallelComputeEnd(values.count, begin, end, inclusive)
    if past == begin
    {
        return
    }

    g_ParallelComputeLock.lock()
    let provider = g_ParallelKernelProvider
    g_ParallelComputeLock.unlock()
    if not provider
    {
        fail ParallelComputeUnavailable{"The program has no hardware compute provider"}
    }

    try provider(kernel, values[begin until past], cast(u32, begin))
}

// Both views cover the same number of elements, checked to fit the device index.
private func checkParallelTransform!{T}(read: [..] const T, write: [..] T) fail
{
    let readAddress  = cast(u64, read.buffer)
    let writeAddress = cast(u64, write.buffer)
    let distance = readAddress <= writeAddress ? writeAddress - readAddress : readAddress - writeAddress
    if distance < read.count * #sizeof(T)
    {
        fail ParallelComputeRangeError{"The parallel compute input and output ranges overlap"}
    }
}

private alias ParallelTransformProvider = func(*const ShaderCode, [..] u32, [..] const u32, u32, u32) fail
private var g_ParallelTransformProvider: maybe ParallelTransformProvider

// Registers the optional synchronous provider for a kernel with separate input and output arrays.
#[Swag.NoDoc]
public func registerParallelTransformProvider(provider: ParallelTransformProvider)
{
    g_ParallelComputeLock.lock()
    defer g_ParallelComputeLock.unlock()
    g_ParallelTransformProvider = provider
}

#[Swag.NoDoc]
internal func __parallelTransform(kernel: *const ShaderCode, values: [..] u32, source: [..] const u32, begin, end: u64, inclusive: bool, scalar: u32) fail
{
    let count = values.count < source.count ? values.count : source.count
    let past = try parallelComputeEnd(count, begin, end, inclusive)
    if past == begin
    {
        return
    }

    let read  = source[begin until past]
    let write = values[begin until past]
    try checkParallelTransform(read, write)

    g_ParallelComputeLock.lock()
    let provider = g_ParallelTransformProvider
    g_ParallelComputeLock.unlock()
    if not provider
    {
        fail ParallelComputeUnavailable{"The program has no hardware compute provider"}
    }

    try provider(kernel, write, read, cast(u32, begin), scalar)
}

private alias ParallelAutoTransformStatus = func(*const ShaderCode)->ParallelAutoFillState
private var g_ParallelAutoTransformProvider: maybe ParallelTransformProvider
private var g_ParallelAutoTransformStatus: maybe ParallelAutoTransformStatus

// Registers a distinct Auto entry so eligible maps can share a lazily opened device.
#[Swag.NoDoc]
public func registerParallelAutoTransformProvider(provider: ParallelTransformProvider, status: ParallelAutoTransformStatus)
{
    g_ParallelComputeLock.lock()
    defer g_ParallelComputeLock.unlock()
    g_ParallelAutoTransformProvider = provider
    g_ParallelAutoTransformStatus = status
}

// The compiler only sends total pointwise maps. Failures leave the destination untouched,
// so the native closure still observes the original inputs and lifetime.
#[Swag.NoDoc]
internal func __parallelTryAutoTransform(kernel: *const ShaderCode, values: [..] u32, source: [..] const u32,
                                        begin, end: u64, inclusive: bool, scalar: u32)->bool
{
    let trace = beginParallelPlacementTrace(kernel)
    const Enabled = cast(u32, ParallelProfileMode.Generated)
    if g_ParallelProfileMode.load() != Enabled
    {
        return false
    }
    if __isInterpreted != 0
    {
        if trace { trace.decision.reason = .Unsupported }
        return false
    }

    var past: u64
    catch { past = try parallelComputeEnd(Swag.min(values.count, source.count), begin, end, inclusive) } as error
    {
        if trace { trace.decision.reason = .Unsupported }
        return false
    }
    if past == begin
    {
        if trace { trace.decision.reason = .SmallHostWork }
        return true
    }

    let read = source[begin until past]
    let write = values[begin until past]
    catch checkParallelTransform(read, write) as error
    {
        if trace { trace.decision.reason = .Unsupported }
        return false
    }

    g_ParallelComputeLock.lock()
    let profile = g_ParallelProfile
    let provider = g_ParallelAutoTransformProvider
    let status = g_ParallelAutoTransformStatus
    let enabled = g_ParallelProfileMode.load() == Enabled
    g_ParallelComputeLock.unlock()
    if not enabled or not provider or not status
    {
        if trace and enabled { trace.decision.reason = .Unsupported }
        return false
    }

    let count = past - begin
    let decision = parallelHardwareDecision(ref profile, status(kernel), count, count * #sizeof(u32))
    if not recordAutoDecision(trace, decision)
    {
        return false
    }

    catch provider(kernel, write, read, cast(u32, begin), scalar) as error
    {
        recordParallelFailure(trace, error)
        return false
    }
    return true
}

private alias ParallelAutoFloatTransformProvider = func(*const ShaderCode, [..] f32, [..] const f32, [..] const f32, u32, f32) fail
private var g_ParallelAutoFloatTransformProvider: maybe ParallelAutoFloatTransformProvider
private var g_ParallelAutoFloatTransformStatus: maybe ParallelAutoTransformStatus

// The provider publishes only complete results. An empty right slice denotes a unary map.
#[Swag.NoDoc]
public func registerParallelAutoFloatTransformProvider(provider: ParallelAutoFloatTransformProvider, status: ParallelAutoTransformStatus)
{
    g_ParallelComputeLock.lock()
    defer g_ParallelComputeLock.unlock()
    g_ParallelAutoFloatTransformProvider = provider
    g_ParallelAutoFloatTransformStatus = status
}

#[Swag.NoDoc]
internal func __parallelTryAutoFloatTransform(kernel: *const ShaderCode, values: [..] f32, source: [..] const f32,
                                             begin, end: u64, inclusive: bool, scalar: f32)->bool
{
    let empty = source[until 0]
    return tryAutoFloatMap(kernel, values, source, empty, begin, end, inclusive, scalar, false)
}

#[Swag.NoDoc]
internal func __parallelTryAutoFloatBinaryTransform(kernel: *const ShaderCode, values: [..] f32, left, right: [..] const f32,
                                                   begin, end: u64, inclusive: bool)->bool
{
    return tryAutoFloatMap(kernel, values, left, right, begin, end, inclusive, 0, true)
}

private func tryAutoFloatMap(kernel: *const ShaderCode, values: [..] f32, source, other: [..] const f32,
                            begin, end: u64, inclusive: bool, scalar: f32, binary: bool)->bool
{
    let trace = beginParallelPlacementTrace(kernel)
    const Enabled = cast(u32, ParallelProfileMode.Generated)
    if g_ParallelProfileMode.load() != Enabled
    {
        return false
    }
    if __isInterpreted != 0
    {
        if trace { trace.decision.reason = .Unsupported }
        return false
    }

    let limit = binary ? Swag.min(source.count, other.count) : source.count
    var past: u64
    catch { past = try parallelComputeEnd(Swag.min(values.count, limit), begin, end, inclusive) } as error
    {
        if trace { trace.decision.reason = .Unsupported }
        return false
    }
    if past == begin
    {
        if trace { trace.decision.reason = .SmallHostWork }
        return true
    }

    let read = source[begin until past]
    let write = values[begin until past]
    catch checkParallelTransform(read, write) as error
    {
        if trace { trace.decision.reason = .Unsupported }
        return false
    }

    var right = other[until 0]
    if binary
    {
        right = other[begin until past]
        catch checkParallelTransform(right, write) as error
        {
            if trace { trace.decision.reason = .Unsupported }
            return false
        }
    }

    g_ParallelComputeLock.lock()
    let profile = g_ParallelProfile
    let provider = g_ParallelAutoFloatTransformProvider
    let status = g_ParallelAutoFloatTransformStatus
    let enabled = g_ParallelProfileMode.load() == Enabled
    g_ParallelComputeLock.unlock()
    if not enabled or not provider or not status
    {
        if trace and enabled { trace.decision.reason = .Unsupported }
        return false
    }

    let count = past - begin
    let bytes = count * #sizeof(f32) * (binary ? 2_u64 : 1_u64)
    // If even a warm cached pipeline cannot win, skip the provider entirely.
    let best = parallelHardwareDecision(ref profile, .PipelineReady, count, bytes)
    if best.placement != .Gpu
    {
        return recordAutoDecision(trace, best)
    }
    let decision = parallelHardwareDecision(ref profile, status(kernel), count, bytes)
    if not recordAutoDecision(trace, decision)
    {
        return false
    }

    catch provider(kernel, write, read, right, cast(u32, begin), scalar) as error
    {
        recordParallelFailure(trace, error)
        return false
    }
    return true
}

private func dispatchBinaryTransform!{T, F}(kernel: *const ShaderCode, values: [..] T, left, right: [..] const T,
                                           begin, end: u64, inclusive: bool, slot: *F) fail
{
    let count = Swag.min(values.count, Swag.min(left.count, right.count))
    let past = try parallelComputeEnd(count, begin, end, inclusive)
    if past == begin
    {
        return
    }

    let first = left[begin until past]
    let second = right[begin until past]
    let write = values[begin until past]
    try checkParallelTransform(first, write)
    try checkParallelTransform(second, write)

    g_ParallelComputeLock.lock()
    let provider = deref slot
    g_ParallelComputeLock.unlock()
    if not provider
    {
        fail ParallelComputeUnavailable{"The program has no hardware compute provider"}
    }

    try provider(kernel, write, first, second, cast(u32, begin))
}

private alias ParallelBinaryTransformProvider = func(*const ShaderCode, [..] u32, [..] const u32, [..] const u32, u32) fail
private var g_ParallelBinaryTransformProvider: maybe ParallelBinaryTransformProvider

// Registers the optional synchronous provider for a kernel with two read-only inputs.
#[Swag.NoDoc]
public func registerParallelBinaryTransformProvider(provider: ParallelBinaryTransformProvider)
{
    g_ParallelComputeLock.lock()
    defer g_ParallelComputeLock.unlock()
    g_ParallelBinaryTransformProvider = provider
}

#[Swag.NoDoc]
internal func __parallelBinaryTransform(kernel: *const ShaderCode, values: [..] u32, left, right: [..] const u32,
                                        begin, end: u64, inclusive: bool) fail
{
    try dispatchBinaryTransform(kernel, values, left, right, begin, end, inclusive, ref g_ParallelBinaryTransformProvider)
}

private alias ParallelFloatBinaryTransformProvider = func(*const ShaderCode, [..] f32, [..] const f32, [..] const f32, u32) fail
private var g_ParallelFloatBinaryTransformProvider: maybe ParallelFloatBinaryTransformProvider

// Registers the optional synchronous provider for a strict f32 kernel with two read-only inputs.
#[Swag.NoDoc]
public func registerParallelFloatBinaryTransformProvider(provider: ParallelFloatBinaryTransformProvider)
{
    g_ParallelComputeLock.lock()
    defer g_ParallelComputeLock.unlock()
    g_ParallelFloatBinaryTransformProvider = provider
}

#[Swag.NoDoc]
internal func __parallelFloatBinaryTransform(kernel: *const ShaderCode, values: [..] f32, left, right: [..] const f32,
                                             begin, end: u64, inclusive: bool) fail
{
    try dispatchBinaryTransform(kernel, values, left, right, begin, end, inclusive, ref g_ParallelFloatBinaryTransformProvider)
}

private alias ParallelFloatTransformProvider = func(*const ShaderCode, [..] f32, [..] const f32, u32, f32) fail
private var g_ParallelFloatTransformProvider: maybe ParallelFloatTransformProvider

// Registers the optional synchronous provider for a strict f32 kernel with separate arrays.
#[Swag.NoDoc]
public func registerParallelFloatTransformProvider(provider: ParallelFloatTransformProvider)
{
    g_ParallelComputeLock.lock()
    defer g_ParallelComputeLock.unlock()
    g_ParallelFloatTransformProvider = provider
}

#[Swag.NoDoc]
internal func __parallelFloatTransform(kernel: *const ShaderCode, values: [..] f32, source: [..] const f32,
                                       begin, end: u64, inclusive: bool, scalar: f32) fail
{
    let past = try parallelComputeEnd(Swag.min(values.count, source.count), begin, end, inclusive)
    if past == begin
    {
        return
    }

    let read = source[begin until past]
    let write = values[begin until past]
    try checkParallelTransform(read, write)

    g_ParallelComputeLock.lock()
    let provider = g_ParallelFloatTransformProvider
    g_ParallelComputeLock.unlock()
    if not provider
    {
        fail ParallelComputeUnavailable{"The program has no hardware compute provider"}
    }

    try provider(kernel, write, read, cast(u32, begin), scalar)
}

private func dispatchUnaryTransform!{T, F}(kernel: *const ShaderCode, values: [..] T, source: [..] const T, begin, end: u64,
                                           inclusive: bool, scalar: T, slot: *F) fail
{
    let past = try parallelComputeEnd(Swag.min(values.count, source.count), begin, end, inclusive)
    if past == begin
    {
        return
    }

    // Packed triples use a uint[] storage view. The last lane of the
    // last local element must still have a 32-bit word index.
    if #sizeof(T) == 12 and past - begin > U32.Max / 3
    {
        fail ParallelComputeRangeError{"The packed vector range exceeds the device word index width"}
    }

    let read = source[begin until past]
    let write = values[begin until past]
    try checkParallelTransform(read, write)
    g_ParallelComputeLock.lock()
    let provider = deref slot
    g_ParallelComputeLock.unlock()
    if not provider
    {
        fail ParallelComputeUnavailable{"The program has no hardware compute provider"}
    }

    try provider(kernel, write, read, cast(u32, begin), scalar)
}

private alias ParallelSignedBinaryTransformProvider = func(*const ShaderCode, [..] s32, [..] const s32, [..] const s32, u32) fail
private var g_ParallelSignedBinaryTransformProvider: maybe ParallelSignedBinaryTransformProvider

// Registers the optional synchronous provider for a wrapping s32 kernel with two read-only inputs.
#[Swag.NoDoc]
public func registerParallelSignedBinaryTransformProvider(provider: ParallelSignedBinaryTransformProvider)
{
    g_ParallelComputeLock.lock()
    defer g_ParallelComputeLock.unlock()
    g_ParallelSignedBinaryTransformProvider = provider
}

#[Swag.NoDoc]
internal func __parallelSignedBinaryTransform(kernel: *const ShaderCode, values: [..] s32, left, right: [..] const s32,
                                              begin, end: u64, inclusive: bool) fail
{
    try dispatchBinaryTransform(kernel, values, left, right, begin, end, inclusive, ref g_ParallelSignedBinaryTransformProvider)
}

private alias ParallelSignedTransformProvider = func(*const ShaderCode, [..] s32, [..] const s32, u32, s32) fail
private var g_ParallelSignedTransformProvider: maybe ParallelSignedTransformProvider

// Registers the optional synchronous provider for a wrapping s32 kernel with separate arrays.
#[Swag.NoDoc]
public func registerParallelSignedTransformProvider(provider: ParallelSignedTransformProvider)
{
    g_ParallelComputeLock.lock()
    defer g_ParallelComputeLock.unlock()
    g_ParallelSignedTransformProvider = provider
}

#[Swag.NoDoc]
internal func __parallelSignedTransform(kernel: *const ShaderCode, values: [..] s32, source: [..] const s32,
                                        begin, end: u64, inclusive: bool, scalar: s32) fail
{
    try dispatchUnaryTransform(kernel, values, source, begin, end, inclusive, scalar, ref g_ParallelSignedTransformProvider)
}

private alias ParallelU32x2 = #simd [2] u32
private alias ParallelU32x2TransformProvider = func(*const ShaderCode, [..] ParallelU32x2, [..] const ParallelU32x2, u32, ParallelU32x2) fail
private var g_ParallelU32x2TransformProvider: maybe ParallelU32x2TransformProvider

// Supplies the optional hardware provider for exact two-lane unsigned transforms.
#[Swag.NoDoc]
public func registerParallelU32x2TransformProvider(provider: ParallelU32x2TransformProvider)
{
    g_ParallelComputeLock.lock()
    defer g_ParallelComputeLock.unlock()
    g_ParallelU32x2TransformProvider = provider
}

#[Swag.NoDoc]
internal func __parallelU32x2Transform(kernel: *const ShaderCode, values: [..] ParallelU32x2, source: [..] const ParallelU32x2,
                                       begin, end: u64, inclusive: bool, scalar: ParallelU32x2) fail
{
    try dispatchUnaryTransform(kernel, values, source, begin, end, inclusive, scalar, ref g_ParallelU32x2TransformProvider)
}

private alias ParallelF32x2 = #simd [2] f32
private alias ParallelF32x2TransformProvider = func(*const ShaderCode, [..] ParallelF32x2, [..] const ParallelF32x2, u32, ParallelF32x2) fail
private var g_ParallelF32x2TransformProvider: maybe ParallelF32x2TransformProvider

// Supplies the optional hardware provider for strict two-lane floating-point transforms.
#[Swag.NoDoc]
public func registerParallelF32x2TransformProvider(provider: ParallelF32x2TransformProvider)
{
    g_ParallelComputeLock.lock()
    defer g_ParallelComputeLock.unlock()
    g_ParallelF32x2TransformProvider = provider
}

#[Swag.NoDoc]
internal func __parallelF32x2Transform(kernel: *const ShaderCode, values: [..] ParallelF32x2, source: [..] const ParallelF32x2,
                                       begin, end: u64, inclusive: bool, scalar: ParallelF32x2) fail
{
    try dispatchUnaryTransform(kernel, values, source, begin, end, inclusive, scalar, ref g_ParallelF32x2TransformProvider)
}

private alias ParallelU32x3 = #simd [3] u32
private alias ParallelU32x3TransformProvider = func(*const ShaderCode, [..] ParallelU32x3, [..] const ParallelU32x3, u32, ParallelU32x3) fail
private var g_ParallelU32x3TransformProvider: maybe ParallelU32x3TransformProvider

// Supplies the optional hardware provider for exact three-lane unsigned transforms.
#[Swag.NoDoc]
public func registerParallelU32x3TransformProvider(provider: ParallelU32x3TransformProvider)
{
    g_ParallelComputeLock.lock()
    defer g_ParallelComputeLock.unlock()
    g_ParallelU32x3TransformProvider = provider
}

#[Swag.NoDoc]
internal func __parallelU32x3Transform(kernel: *const ShaderCode, values: [..] ParallelU32x3, source: [..] const ParallelU32x3,
                                       begin, end: u64, inclusive: bool, scalar: ParallelU32x3) fail
{
    try dispatchUnaryTransform(kernel, values, source, begin, end, inclusive, scalar, ref g_ParallelU32x3TransformProvider)
}

private alias ParallelF32x3 = #simd [3] f32
private alias ParallelF32x3TransformProvider = func(*const ShaderCode, [..] ParallelF32x3, [..] const ParallelF32x3, u32, ParallelF32x3) fail
private var g_ParallelF32x3TransformProvider: maybe ParallelF32x3TransformProvider

// Supplies the optional hardware provider for strict three-lane floating-point transforms.
#[Swag.NoDoc]
public func registerParallelF32x3TransformProvider(provider: ParallelF32x3TransformProvider)
{
    g_ParallelComputeLock.lock()
    defer g_ParallelComputeLock.unlock()
    g_ParallelF32x3TransformProvider = provider
}

#[Swag.NoDoc]
internal func __parallelF32x3Transform(kernel: *const ShaderCode, values: [..] ParallelF32x3, source: [..] const ParallelF32x3,
                                       begin, end: u64, inclusive: bool, scalar: ParallelF32x3) fail
{
    try dispatchUnaryTransform(kernel, values, source, begin, end, inclusive, scalar, ref g_ParallelF32x3TransformProvider)
}

private alias ParallelU32x4 = #simd [4] u32
private alias ParallelU32x4TransformProvider = func(*const ShaderCode, [..] ParallelU32x4, [..] const ParallelU32x4, u32, ParallelU32x4) fail
private var g_ParallelU32x4TransformProvider: maybe ParallelU32x4TransformProvider

// Supplies the optional hardware provider for exact four-lane unsigned transforms.
#[Swag.NoDoc]
public func registerParallelU32x4TransformProvider(provider: ParallelU32x4TransformProvider)
{
    g_ParallelComputeLock.lock()
    defer g_ParallelComputeLock.unlock()
    g_ParallelU32x4TransformProvider = provider
}

#[Swag.NoDoc]
internal func __parallelU32x4Transform(kernel: *const ShaderCode, values: [..] ParallelU32x4, source: [..] const ParallelU32x4,
                                       begin, end: u64, inclusive: bool, scalar: ParallelU32x4) fail
{
    try dispatchUnaryTransform(kernel, values, source, begin, end, inclusive, scalar, ref g_ParallelU32x4TransformProvider)
}

private alias ParallelF32x4 = #simd [4] f32
private alias ParallelF32x4TransformProvider = func(*const ShaderCode, [..] ParallelF32x4, [..] const ParallelF32x4, u32, ParallelF32x4) fail
private var g_ParallelF32x4TransformProvider: maybe ParallelF32x4TransformProvider

// Supplies the optional hardware provider for strict four-lane floating-point transforms.
#[Swag.NoDoc]
public func registerParallelF32x4TransformProvider(provider: ParallelF32x4TransformProvider)
{
    g_ParallelComputeLock.lock()
    defer g_ParallelComputeLock.unlock()
    g_ParallelF32x4TransformProvider = provider
}

#[Swag.NoDoc]
internal func __parallelF32x4Transform(kernel: *const ShaderCode, values: [..] ParallelF32x4, source: [..] const ParallelF32x4,
                                       begin, end: u64, inclusive: bool, scalar: ParallelF32x4) fail
{
    try dispatchUnaryTransform(kernel, values, source, begin, end, inclusive, scalar, ref g_ParallelF32x4TransformProvider)
}

private alias ParallelGridProvider = func(*const ShaderCode, [..] u32, u32, u32) fail
private var g_ParallelGridProvider: maybe ParallelGridProvider

// Registers the optional synchronous provider for generated rectangular kernels.
#[Swag.NoDoc]
public func registerParallelGridProvider(provider: ParallelGridProvider)
{
    g_ParallelComputeLock.lock()
    defer g_ParallelComputeLock.unlock()
    g_ParallelGridProvider = provider
}

#[Swag.NoDoc]
internal func __parallelGridKernel(kernel: *const ShaderCode, values: [..] u32, width, height: u32) fail
{
    let count = cast(u64, width) * height
    if count == 0
    {
        return
    }

    if count > values.count or count > U32.Max
    {
        fail ParallelComputeRangeError{"The parallel grid exceeds the destination or the device index width"}
    }

    g_ParallelComputeLock.lock()
    let provider = g_ParallelGridProvider
    g_ParallelComputeLock.unlock()
    if not provider
    {
        fail ParallelComputeUnavailable{"The program has no hardware compute provider"}
    }

    try provider(kernel, values[until count], width, height)
}

private alias ParallelGridTransformProvider = func(*const ShaderCode, [..] u32, [..] const u32, u32, u32, u32) fail
private var g_ParallelGridTransformProvider: maybe ParallelGridTransformProvider
private var g_ParallelAutoGridProvider: maybe ParallelGridTransformProvider
private var g_ParallelAutoGridStatus: maybe ParallelAutoTransformStatus

// Registers an Auto-only rectangular map provider and its non-opening pipeline status.
#[Swag.NoDoc]
public func registerParallelAutoGridProvider(provider: ParallelGridTransformProvider, status: ParallelAutoTransformStatus)
{
    g_ParallelComputeLock.lock()
    defer g_ParallelComputeLock.unlock()
    g_ParallelAutoGridProvider = provider
    g_ParallelAutoGridStatus = status
}

// Runs a proven total rectangular map on hardware when the cost model selects it.
// Only a successful provider call publishes a new destination.
#[Swag.NoDoc]
internal func __parallelTryAutoGridTransform(kernel: *const ShaderCode, values: [..] u32, source: [..] const u32,
                                            width, height, scalar: u32)->bool
{
    return tryAutoGridMap(kernel, values, source, width, height, scalar, ref g_ParallelAutoGridProvider, ref g_ParallelAutoGridStatus)
}

private var g_ParallelAutoFloatGridProvider: maybe ParallelFloatGridTransformProvider
private var g_ParallelAutoFloatGridStatus: maybe ParallelAutoTransformStatus

// Strict floating-point maps use the same guarded domain and publication rules.
#[Swag.NoDoc]
public func registerParallelAutoFloatGridProvider(provider: ParallelFloatGridTransformProvider, status: ParallelAutoTransformStatus)
{
    g_ParallelComputeLock.lock()
    defer g_ParallelComputeLock.unlock()
    g_ParallelAutoFloatGridProvider = provider
    g_ParallelAutoFloatGridStatus = status
}

#[Swag.NoDoc]
internal func __parallelTryAutoFloatGridTransform(kernel: *const ShaderCode, values: [..] f32, source: [..] const f32,
                                                 width, height: u32, scalar: f32)->bool
{
    return tryAutoGridMap(kernel, values, source, width, height, scalar, ref g_ParallelAutoFloatGridProvider, ref g_ParallelAutoFloatGridStatus)
}

private func tryAutoGridMap!{T, F, S}(kernel: *const ShaderCode, values: [..] T, source: [..] const T, width, height: u32,
                                     scalar: T, providerSlot: *F, statusSlot: *S)->bool
{
    let trace = beginParallelPlacementTrace(kernel)
    const Enabled = cast(u32, ParallelProfileMode.Generated)
    if g_ParallelProfileMode.load() != Enabled
    {
        return false
    }
    if __isInterpreted != 0
    {
        if trace { trace.decision.reason = .Unsupported }
        return false
    }

    let count = cast(u64, width) * height
    if count == 0
    {
        if trace { trace.decision.reason = .SmallHostWork }
        return true
    }
    if count > U32.Max or count > source.count or count > values.count
    {
        if trace { trace.decision.reason = .Unsupported }
        return false
    }

    let read = source[until count]
    let write = values[until count]
    catch checkParallelTransform(read, write) as error
    {
        if trace { trace.decision.reason = .Unsupported }
        return false
    }

    g_ParallelComputeLock.lock()
    let profile = g_ParallelProfile
    let provider = deref providerSlot
    let status = deref statusSlot
    let enabled = g_ParallelProfileMode.load() == Enabled
    g_ParallelComputeLock.unlock()
    if not enabled or not provider or not status
    {
        if trace and enabled { trace.decision.reason = .Unsupported }
        return false
    }

    let bytes = count * #sizeof(T)
    #static if T == f32
    {
        // Do not probe even the pipeline cache for tiny grids or missing rates.
        let best = parallelHardwareDecision(ref profile, .PipelineReady, count, bytes)
        if best.placement != .Gpu
        {
            return recordAutoDecision(trace, best)
        }
    }
    let decision = parallelHardwareDecision(ref profile, status(kernel), count, bytes)
    if not recordAutoDecision(trace, decision)
    {
        return false
    }

    catch provider(kernel, write, read, width, height, scalar) as error
    {
        recordParallelFailure(trace, error)
        return false
    }
    return true
}

// Registers the optional synchronous provider for a grid with separate input and output.
#[Swag.NoDoc]
public func registerParallelGridTransformProvider(provider: ParallelGridTransformProvider)
{
    g_ParallelComputeLock.lock()
    defer g_ParallelComputeLock.unlock()
    g_ParallelGridTransformProvider = provider
}

#[Swag.NoDoc]
internal func __parallelGridTransform(kernel: *const ShaderCode, values: [..] u32, source: [..] const u32, width, height, scalar: u32) fail
{
    let count = cast(u64, width) * height
    if count == 0
    {
        return
    }

    if count > values.count or count > source.count or count > U32.Max
    {
        fail ParallelComputeRangeError{"The parallel grid exceeds an array or the device index width"}
    }

    let read  = source[until count]
    let write = values[until count]
    try checkParallelTransform(read, write)

    g_ParallelComputeLock.lock()
    let provider = g_ParallelGridTransformProvider
    g_ParallelComputeLock.unlock()
    if not provider
    {
        fail ParallelComputeUnavailable{"The program has no hardware compute provider"}
    }

    try provider(kernel, write, read, width, height, scalar)
}

private alias ParallelBinaryGridTransformProvider = func(*const ShaderCode, [..] u32, [..] const u32, [..] const u32, u32, u32) fail
private var g_ParallelBinaryGridTransformProvider: maybe ParallelBinaryGridTransformProvider

private var g_ParallelAutoBinaryGridProvider: maybe ParallelBinaryGridTransformProvider
private var g_ParallelAutoBinaryGridStatus: maybe ParallelAutoTransformStatus

// Registers an Auto-only binary grid provider and its non-opening pipeline status.
#[Swag.NoDoc]
public func registerParallelAutoBinaryGridProvider(provider: ParallelBinaryGridTransformProvider, status: ParallelAutoTransformStatus)
{
    g_ParallelComputeLock.lock()
    defer g_ParallelComputeLock.unlock()
    g_ParallelAutoBinaryGridProvider = provider
    g_ParallelAutoBinaryGridStatus = status
}

// Runs a proven total rectangular map on hardware when the cost model selects it.
// Only a successful provider call publishes a new destination.
#[Swag.NoDoc]
internal func __parallelTryAutoBinaryGridTransform(kernel: *const ShaderCode, values: [..] u32, left, right: [..] const u32,
                                                  width, height: u32)->bool
{
    return tryAutoBinaryGridMap(kernel, values, left, right, width, height, ref g_ParallelAutoBinaryGridProvider, ref g_ParallelAutoBinaryGridStatus)
}

private var g_ParallelAutoFloatBinaryGridProvider: maybe ParallelFloatBinaryGridTransformProvider
private var g_ParallelAutoFloatBinaryGridStatus: maybe ParallelAutoTransformStatus

// Registers an Auto-only binary grid provider and its non-opening pipeline status.
#[Swag.NoDoc]
public func registerParallelAutoFloatBinaryGridProvider(provider: ParallelFloatBinaryGridTransformProvider, status: ParallelAutoTransformStatus)
{
    g_ParallelComputeLock.lock()
    defer g_ParallelComputeLock.unlock()
    g_ParallelAutoFloatBinaryGridProvider = provider
    g_ParallelAutoFloatBinaryGridStatus = status
}

// Runs a proven total rectangular map on hardware when the cost model selects it.
// Only a successful provider call publishes a new destination.
#[Swag.NoDoc]
internal func __parallelTryAutoFloatBinaryGridTransform(kernel: *const ShaderCode, values: [..] f32, left, right: [..] const f32,
                                                       width, height: u32)->bool
{
    return tryAutoBinaryGridMap(kernel, values, left, right, width, height, ref g_ParallelAutoFloatBinaryGridProvider, ref g_ParallelAutoFloatBinaryGridStatus)
}

private func tryAutoBinaryGridMap!{T, F, S}(kernel: *const ShaderCode, values: [..] T, left, right: [..] const T,
                                           width, height: u32, providerSlot: *F, statusSlot: *S)->bool
{
    let trace = beginParallelPlacementTrace(kernel)
    const Enabled = cast(u32, ParallelProfileMode.Generated)
    if g_ParallelProfileMode.load() != Enabled
    {
        return false
    }
    if __isInterpreted != 0
    {
        if trace { trace.decision.reason = .Unsupported }
        return false
    }

    let count = cast(u64, width) * height
    if count == 0
    {
        if trace { trace.decision.reason = .SmallHostWork }
        return true
    }
    if count > U32.Max or count > left.count or count > right.count or count > values.count
    {
        if trace { trace.decision.reason = .Unsupported }
        return false
    }

    let readLeft  = left[until count]
    let readRight = right[until count]
    let write     = values[until count]
    catch
    {
        try checkParallelTransform(readLeft, write)
        try checkParallelTransform(readRight, write)
    }
    as error
    {
        if trace { trace.decision.reason = .Unsupported }
        return false
    }

    g_ParallelComputeLock.lock()
    let profile = g_ParallelProfile
    let provider = deref providerSlot
    let status = deref statusSlot
    let enabled = g_ParallelProfileMode.load() == Enabled
    g_ParallelComputeLock.unlock()
    if not enabled or not provider or not status
    {
        if trace and enabled { trace.decision.reason = .Unsupported }
        return false
    }

    let bytes = count * 2 * #sizeof(T)
    #static if T == f32
    {
        // Do not probe even the pipeline cache for tiny grids or missing rates.
        let best = parallelHardwareDecision(ref profile, .PipelineReady, count, bytes)
        if best.placement != .Gpu
        {
            return recordAutoDecision(trace, best)
        }
    }
    let decision = parallelHardwareDecision(ref profile, status(kernel), count, bytes)
    if not recordAutoDecision(trace, decision)
    {
        return false
    }

    catch provider(kernel, write, readLeft, readRight, width, height) as error
    {
        recordParallelFailure(trace, error)
        return false
    }
    return true
}

// Supplies the optional hardware provider for rectangular maps with two immutable inputs.
#[Swag.NoDoc]
public func registerParallelBinaryGridTransformProvider(provider: ParallelBinaryGridTransformProvider)
{
    g_ParallelComputeLock.lock()
    defer g_ParallelComputeLock.unlock()
    g_ParallelBinaryGridTransformProvider = provider
}

// Two reads may share storage. Neither may overlap the written prefix.
// Complete the checks before looking up or opening a device.
private func checkedBinaryGridCount!{T}(values: [..] T, left, right: [..] const T, width, height: u32)->u64 fail
{
    let count = cast(u64, width) * height
    if count > values.count or count > left.count or count > right.count or count > U32.Max
    {
        fail ParallelComputeRangeError{"The parallel grid exceeds an array or the device index width"}
    }

    if count != 0
    {
        let write = values[until count]
        try checkParallelTransform(left[until count], write)
        try checkParallelTransform(right[until count], write)
    }
    return count
}

#[Swag.NoDoc]
internal func __parallelBinaryGridTransform(kernel: *const ShaderCode, values: [..] u32, left, right: [..] const u32, width, height: u32) fail
{
    let count = try checkedBinaryGridCount(values, left, right, width, height)
    if count == 0
    {
        return
    }

    g_ParallelComputeLock.lock()
    let provider = g_ParallelBinaryGridTransformProvider
    g_ParallelComputeLock.unlock()
    if not provider
    {
        fail ParallelComputeUnavailable{"The program has no hardware compute provider"}
    }

    try provider(kernel, values[until count], left[until count], right[until count], width, height)
}

private alias ParallelFloatBinaryGridTransformProvider = func(*const ShaderCode, [..] f32, [..] const f32, [..] const f32, u32, u32) fail
private var g_ParallelFloatBinaryGridTransformProvider: maybe ParallelFloatBinaryGridTransformProvider

// Supplies the optional hardware provider for strict f32 grids with two immutable inputs.
#[Swag.NoDoc]
public func registerParallelFloatBinaryGridTransformProvider(provider: ParallelFloatBinaryGridTransformProvider)
{
    g_ParallelComputeLock.lock()
    defer g_ParallelComputeLock.unlock()
    g_ParallelFloatBinaryGridTransformProvider = provider
}

#[Swag.NoDoc]
internal func __parallelFloatBinaryGridTransform(kernel: *const ShaderCode, values: [..] f32, left, right: [..] const f32, width, height: u32) fail
{
    let count = try checkedBinaryGridCount(values, left, right, width, height)
    if count == 0
    {
        return
    }

    g_ParallelComputeLock.lock()
    let provider = g_ParallelFloatBinaryGridTransformProvider
    g_ParallelComputeLock.unlock()
    if not provider
    {
        fail ParallelComputeUnavailable{"The program has no hardware compute provider"}
    }

    try provider(kernel, values[until count], left[until count], right[until count], width, height)
}

private alias ParallelFloatGridTransformProvider = func(*const ShaderCode, [..] f32, [..] const f32, u32, u32, f32) fail
private var g_ParallelFloatGridTransformProvider: maybe ParallelFloatGridTransformProvider

// Supplies the optional hardware provider for strict floating-point rectangular maps.
#[Swag.NoDoc]
public func registerParallelFloatGridTransformProvider(provider: ParallelFloatGridTransformProvider)
{
    g_ParallelComputeLock.lock()
    defer g_ParallelComputeLock.unlock()
    g_ParallelFloatGridTransformProvider = provider
}

#[Swag.NoDoc]
internal func __parallelFloatGridTransform(kernel: *const ShaderCode, values: [..] f32, source: [..] const f32, width, height: u32, scalar: f32) fail
{
    let count = cast(u64, width) * height
    if count == 0
    {
        return
    }

    if count > values.count or count > source.count or count > U32.Max
    {
        fail ParallelComputeRangeError{"The parallel grid exceeds an array or the device index width"}
    }

    let read  = source[until count]
    let write = values[until count]
    try checkParallelTransform(read, write)

    g_ParallelComputeLock.lock()
    let provider = g_ParallelFloatGridTransformProvider
    g_ParallelComputeLock.unlock()
    if not provider
    {
        fail ParallelComputeUnavailable{"The program has no hardware compute provider"}
    }

    try provider(kernel, write, read, width, height, scalar)
}

private alias ParallelVolumeProvider = func(*const ShaderCode, [..] u32, u32, u32, u32) fail
private var g_ParallelVolumeProvider: maybe ParallelVolumeProvider

// Registers the optional synchronous provider for generated three-dimensional kernels.
#[Swag.NoDoc]
public func registerParallelVolumeProvider(provider: ParallelVolumeProvider)
{
    g_ParallelComputeLock.lock()
    defer g_ParallelComputeLock.unlock()
    g_ParallelVolumeProvider = provider
}

#[Swag.NoDoc]
internal func __parallelVolumeKernel(kernel: *const ShaderCode, values: [..] u32, width, height, depth: u32) fail
{
    let count = try __parallelVolumeCountFallible(cast(u64, width) * height, depth)
    if count == 0
    {
        return
    }

    if count > values.count or count > U32.Max
    {
        fail ParallelComputeRangeError{"The parallel volume exceeds the destination or the device index width"}
    }

    g_ParallelComputeLock.lock()
    let provider = g_ParallelVolumeProvider
    g_ParallelComputeLock.unlock()
    if not provider
    {
        fail ParallelComputeUnavailable{"The program has no hardware compute provider"}
    }

    try provider(kernel, values[until count], width, height, depth)
}

private alias ParallelVolumeTransformProvider = func(*const ShaderCode, [..] u32, [..] const u32, u32, u32, u32, u32) fail
private var g_ParallelVolumeTransformProvider: maybe ParallelVolumeTransformProvider

// Registers the optional synchronous provider for a volume with a read-only input.
#[Swag.NoDoc]
public func registerParallelVolumeTransformProvider(provider: ParallelVolumeTransformProvider)
{
    g_ParallelComputeLock.lock()
    defer g_ParallelComputeLock.unlock()
    g_ParallelVolumeTransformProvider = provider
}

// The volume is tightly packed, with one row per width and one layer per
// width * height. Validate the entire prefix before selecting a provider.
private func checkedVolumeTransformCount!{T}(values: [..] T, source: [..] const T, width, height, depth: u32)->u64 fail
{
    let count = try __parallelVolumeCountFallible(cast(u64, width) * height, depth)
    if count > U32.Max or count > source.count or count > values.count
    {
        fail ParallelComputeRangeError{"The parallel volume exceeds its input, destination or device index width"}
    }

    if count != 0
    {
        try checkParallelTransform(source[until count], values[until count])
    }
    return count
}

#[Swag.NoDoc]
internal func __parallelVolumeTransform(kernel: *const ShaderCode, values: [..] u32, source: [..] const u32,
                                       width, height, depth, scalar: u32) fail
{
    let count = try checkedVolumeTransformCount(values, source, width, height, depth)
    if count == 0
    {
        return
    }

    g_ParallelComputeLock.lock()
    let provider = g_ParallelVolumeTransformProvider
    g_ParallelComputeLock.unlock()
    if not provider
    {
        fail ParallelComputeUnavailable{"The program has no hardware compute provider"}
    }

    try provider(kernel, values[until count], source[until count], width, height, depth, scalar)
}

private alias ParallelFloatVolumeTransformProvider = func(*const ShaderCode, [..] f32, [..] const f32, u32, u32, u32, f32) fail
private var g_ParallelFloatVolumeTransformProvider: maybe ParallelFloatVolumeTransformProvider

// Registers the optional provider for a strict f32 volume with a read-only input.
#[Swag.NoDoc]
public func registerParallelFloatVolumeTransformProvider(provider: ParallelFloatVolumeTransformProvider)
{
    g_ParallelComputeLock.lock()
    defer g_ParallelComputeLock.unlock()
    g_ParallelFloatVolumeTransformProvider = provider
}

#[Swag.NoDoc]
internal func __parallelFloatVolumeTransform(kernel: *const ShaderCode, values: [..] f32, source: [..] const f32,
                                            width, height, depth: u32, scalar: f32) fail
{
    let count = try checkedVolumeTransformCount(values, source, width, height, depth)
    if count == 0
    {
        return
    }

    g_ParallelComputeLock.lock()
    let provider = g_ParallelFloatVolumeTransformProvider
    g_ParallelComputeLock.unlock()
    if not provider
    {
        fail ParallelComputeUnavailable{"The program has no hardware compute provider"}
    }

    try provider(kernel, values[until count], source[until count], width, height, depth, scalar)
}

private alias ParallelFloatBinaryVolumeTransformProvider = func(*const ShaderCode, [..] f32, [..] const f32, [..] const f32, u32, u32, u32) fail
private var g_ParallelFloatBinaryVolumeTransformProvider: maybe ParallelFloatBinaryVolumeTransformProvider

// Registers the optional synchronous provider for a strict f32 volume with two read-only inputs.
#[Swag.NoDoc]
public func registerParallelFloatBinaryVolumeTransformProvider(provider: ParallelFloatBinaryVolumeTransformProvider)
{
    g_ParallelComputeLock.lock()
    defer g_ParallelComputeLock.unlock()
    g_ParallelFloatBinaryVolumeTransformProvider = provider
}

#[Swag.NoDoc]
internal func __parallelFloatBinaryVolumeTransform(kernel: *const ShaderCode, values: [..] f32, left, right: [..] const f32,
                                                  width, height, depth: u32) fail
{
    let count = try checkedVolumeTransformCount(values, left, width, height, depth)
    if count == 0
    {
        return
    }
    if count > right.count
    {
        fail ParallelComputeRangeError{"The parallel volume exceeds its second input"}
    }

    // Only the output is written. The read-only inputs may share storage.
    let output = values[until count]
    let second = right[until count]
    try checkParallelTransform(second, output)
    g_ParallelComputeLock.lock()
    let provider = g_ParallelFloatBinaryVolumeTransformProvider
    g_ParallelComputeLock.unlock()
    if not provider
    {
        fail ParallelComputeUnavailable{"The program has no hardware compute provider"}
    }

    try provider(kernel, output, left[until count], second, width, height, depth)
}

private alias ParallelAutoFloatVolumeProvider = func(*const ShaderCode, [..] f32, [..] const f32, [..] const f32, u32, u32, u32, f32) fail
private var g_ParallelAutoFloatVolumeProvider: maybe ParallelAutoFloatVolumeProvider
private var g_ParallelAutoFloatVolumeStatus: maybe ParallelAutoTransformStatus

// Registers a scoped provider for proven strict floating-point volume maps.
#[Swag.NoDoc]
public func registerParallelAutoFloatVolumeProvider(provider: ParallelAutoFloatVolumeProvider, status: ParallelAutoTransformStatus)
{
    g_ParallelComputeLock.lock()
    defer g_ParallelComputeLock.unlock()
    g_ParallelAutoFloatVolumeProvider = provider
    g_ParallelAutoFloatVolumeStatus = status
}

#[Swag.NoDoc]
internal func __parallelTryAutoFloatVolumeTransform(kernel: *const ShaderCode, values: [..] f32, source: [..] const f32,
                                                   width, height, depth: u32, scalar: f32)->bool
{
    return tryAutoFloatVolumeMap(kernel, values, source, source[until 0], width, height, depth, scalar, false)
}

#[Swag.NoDoc]
internal func __parallelTryAutoFloatBinaryVolumeTransform(kernel: *const ShaderCode, values: [..] f32, left, right: [..] const f32,
                                                         width, height, depth: u32)->bool
{
    return tryAutoFloatVolumeMap(kernel, values, left, right, width, height, depth, 0, true)
}

private func tryAutoFloatVolumeMap(kernel: *const ShaderCode, values: [..] f32, left, right: [..] const f32,
                                   width, height, depth: u32, scalar: f32, binary: bool)->bool
{
    let trace = beginParallelPlacementTrace(kernel)
    const Enabled = cast(u32, ParallelProfileMode.Generated)
    if g_ParallelProfileMode.load() != Enabled
    {
        return false
    }
    if __isInterpreted != 0
    {
        if trace { trace.decision.reason = .Unsupported }
        return false
    }

    var count: u64
    catch { count = try checkedVolumeTransformCount(values, left, width, height, depth) } as error
    {
        if trace { trace.decision.reason = .Unsupported }
        return false
    }
    if count == 0
    {
        if trace { trace.decision.reason = .SmallHostWork }
        return true
    }
    if binary and count > right.count
    {
        if trace { trace.decision.reason = .Unsupported }
        return false
    }

    let output = values[until count]
    let readRight = right[until binary ? count : 0]
    if binary
    {
        catch checkParallelTransform(readRight, output) as error
        {
            if trace { trace.decision.reason = .Unsupported }
            return false
        }
    }

    g_ParallelComputeLock.lock()
    let profile = g_ParallelProfile
    let provider = g_ParallelAutoFloatVolumeProvider
    let status = g_ParallelAutoFloatVolumeStatus
    let enabled = g_ParallelProfileMode.load() == Enabled
    g_ParallelComputeLock.unlock()
    if not enabled or not provider or not status
    {
        if trace and enabled { trace.decision.reason = .Unsupported }
        return false
    }

    let uploadBytes = count * #sizeof(f32) * (binary ? 2_u64 : 1_u64)
    let best = parallelHardwareDecision(ref profile, .PipelineReady, count, uploadBytes)
    if best.placement != .Gpu
    {
        return recordAutoDecision(trace, best)
    }
    let decision = parallelHardwareDecision(ref profile, status(kernel), count, uploadBytes)
    if not recordAutoDecision(trace, decision)
    {
        return false
    }

    catch provider(kernel, output, left[until count], readRight, width, height, depth, scalar) as error
    {
        recordParallelFailure(trace, error)
        return false
    }
    return true
}

private alias ParallelSumProvider = func([..] const u32)->u64 fail
private var g_ParallelSumProvider: maybe ParallelSumProvider

// Registers the optional synchronous provider for a checked unsigned sum.
#[Swag.NoDoc]
public func registerParallelSumProvider(provider: ParallelSumProvider)
{
    g_ParallelComputeLock.lock()
    defer g_ParallelComputeLock.unlock()
    g_ParallelSumProvider = provider
}

private func parallelReductionSource(total: *u32, source: [..] const u32, begin, end: u64, inclusive: bool)->[..] const u32 fail
{
    let past = try parallelComputeEnd(source.count, begin, end, inclusive)
    if past == begin
    {
        return []
    }

    let read = source[begin until past]
    let start = cast(u64, read.buffer)
    let destination = cast(u64, total)
    if destination >= start and destination - start < read.count * #sizeof(u32)
    {
        fail ParallelComputeRangeError{"The parallel reduction input overlaps the result"}
    }
    return read
}

#[Swag.NoDoc]
internal func __parallelSum(total: *u32, source: [..] const u32, begin, end: u64, inclusive: bool) fail
{
    let read = try parallelReductionSource(total, source, begin, end, inclusive)
    if read.count == 0
    {
        return
    }

    g_ParallelComputeLock.lock()
    let provider = g_ParallelSumProvider
    g_ParallelComputeLock.unlock()
    if not provider
    {
        fail ParallelComputeUnavailable{"The program has no hardware compute provider"}
    }

    let initial = deref total
    let sum = try provider(read)
    if sum > cast(u64, U32.Max - initial)
    {
        fail ParallelComputeRangeError{"The parallel sum exceeds u32"}
    }

    deref total = initial + cast(u32, sum)
}

private alias ParallelExtremeProvider = func([..] const u32, bool)->u32 fail
private var g_ParallelExtremeProvider: maybe ParallelExtremeProvider

// Registers the optional synchronous provider for unsigned min/max reductions.
#[Swag.NoDoc]
public func registerParallelExtremeProvider(provider: ParallelExtremeProvider)
{
    g_ParallelComputeLock.lock()
    defer g_ParallelComputeLock.unlock()
    g_ParallelExtremeProvider = provider
}

#[Swag.NoDoc]
internal func __parallelExtreme(total: *u32, source: [..] const u32, begin, end: u64, inclusive, isMax: bool) fail
{
    let read = try parallelReductionSource(total, source, begin, end, inclusive)
    if read.count == 0
    {
        return
    }

    g_ParallelComputeLock.lock()
    let provider = g_ParallelExtremeProvider
    g_ParallelComputeLock.unlock()
    if not provider
    {
        fail ParallelComputeUnavailable{"The program has no hardware compute provider"}
    }

    let initial = deref total
    let value = try provider(read, isMax)
    deref total = isMax ? Swag.max(initial, value) : Swag.min(initial, value)
}
