#global internal

using Core

// Commands recorded over a slice of the items of a pass, in one frame.
struct GraphCostSample
{
    commands: f64     // Commands recorded for the items of the slice.
    items:    f64     // Items of the slice measured, fractional where a part ends inside it.
}

// Measured cost of one pass of a [[RenderGraph]], kept from frame to frame.
//
// A pass is known by its name and by how many passes of the same name precede it in the frame, so
// the shadow passes of several lights keep separate costs. The cost of a pass is the CPU time of
// its lists: the graph's recording of each part, and the device's translation of the part's list
// when the device reports it ([[Prism.SubmitDesc.timings]]).
//
// That time is too noisy to place the cuts: one list of a frame can take four times as long as
// the same list the frame before, when a worker is preempted. The cost is therefore kept in two
// factors. Where the work lies within the pass is the number of commands recorded per item, in
// `GraphBalance.Buckets` equal slices of the item range: an exact count, which only changes with
// the scene, so the cuts stay put from frame to frame. A slice where items record more commands,
// such as draws that change pipeline or bindings often, receives fewer items in a part. How long a
// command takes is the time of the whole pass over its commands, smoothed over frames, which sets
// how many parts the pass is cut into.
struct GraphPassCost
{
    key:             u64      // Name hash, mixed with the ordinal of the name in the frame.
    seen:            u64      // Last frame of the graph that declared the pass.
    density:         [GraphBalance.Buckets] f64     // Commands per item in each slice of the item range.
    ticksPerCommand: f64      // Ticks of recording and translation per command.
    parts:           u32      // Preferred part count from the last successful execution.
    frames:          u32      // Frames measured.
    known:           bool     // Whether the cost can be trusted to cut the pass.
}

impl GraphPassCost
{
    // Returns the commands predicted for `items` items.
    mtd const commands(items: u32)->f64
    {
        var sum = 0.0_f64
        for value in .density
        {
            sum += value
        }

        return sum * items / GraphBalance.Buckets
    }

    // Returns the predicted ticks of `items` items.
    mtd const predict(items: u32)->f64 => .commands(items) * .ticksPerCommand

    // Returns the predicted recording and translation ticks for items in `[begin, end)`.
    mtd const predictRange(items, begin, end: u32)->f64
    {
        if begin >= end
        {
            return 0
        }

        if not begin and end == items
        {
            return .predict(items)
        }

        // In units of 1/Buckets of an item, each density bucket is exactly `items` wide.
        let scaledBegin = cast(u64, begin) * GraphBalance.Buckets
        let scaledEnd   = cast(u64, end) * GraphBalance.Buckets
        let first       = scaledBegin / items
        let last        = (scaledEnd - 1) / items
        var commands    = 0.0_f64
        for bucket in first until last + 1
        {
            let low  = Math.max(scaledBegin, bucket * items)
            let high = Math.min(scaledEnd, (bucket + 1) * items)
            commands += .density[bucket] * (high - low)
        }

        return commands * (.ticksPerCommand / GraphBalance.Buckets)
    }

    // Returns the item positions that cut `items` items into `parts` ranges of equal predicted
    // commands, written to `bounds` as `parts + 1` increasing positions from 0 to `items`. Every
    // range holds at least one item.
    mtd const cut(items, parts: u32, bounds: *Array!{u32})
        where ends bounds
    {
        let total = .commands(items)
        let first = bounds.count
        bounds.add(0)
        var bucket  = 0_u32
        var reached = 0.0_f64     // Commands of the buckets before `bucket`.
        let width   = cast(f64, items) / GraphBalance.Buckets
        for part in 1 until parts
        {
            // Commands where this part ends, then the bucket that holds them, then the position in it.
            let wanted = total * part / parts
            while bucket + 1 < GraphBalance.Buckets and reached + .density[bucket] * width < wanted
            {
                reached += .density[bucket] * width
                bucket  += 1
            }

            let rate     = .density[bucket]
            let inBucket = rate > 0 ? Math.clamp((wanted - reached) / rate, 0, width) : 0
            var position = cast(u32, Math.round(bucket * width + inBucket))

            // Each range keeps an item, including the ones still to cut.
            position = Math.max(position, bounds.back() + 1)
            position = Math.min(position, items - (parts - part))
            bounds.add(position)
        }

        bounds.add(items)
        Swag.assert(bounds.count - first == parts + 1)
    }

    // Adds to `samples` the `commands` recorded for the items from `begin` to `end` of a pass of
    // `items` items.
    func measure(samples: [..] GraphCostSample, items, begin, end: u32, commands: u64)
    {
        if end <= begin or not items
        {
            return
        }

        let perItem = cast(f64, commands) / (end - begin)
        let width   = cast(f64, items) / GraphBalance.Buckets
        if not begin and end == items
        {
            let measured = perItem * width
            for ref sample in samples[0 until GraphBalance.Buckets]
            {
                sample.commands += measured
                sample.items    += width
            }

            return
        }

        // In units of 1/Buckets of an item, each bucket is exactly `items` wide.
        let first = cast(u64, begin) * GraphBalance.Buckets / items
        let last  = (cast(u64, end) * GraphBalance.Buckets - 1) / items
        for bucket in first until last + 1
        {
            let low     = Math.max(bucket * width, cast(f64, begin))
            let high    = Math.min((bucket + 1) * width, cast(f64, end))
            let overlap = high - low
            samples[bucket].commands += perItem * overlap
            samples[bucket].items    += overlap
        }
    }

    // Takes in one frame of the pass: the commands of each slice in `samples`, and the `ticks`
    // its lists took. Intervals below the clock resolution supply no timing sample.
    mtd fold(samples: [..] const GraphCostSample, ticks: u64)
    {
        var commands, items: f64
        for sample in samples
        {
            commands += sample.commands
            items    += sample.items
        }

        if not ticks or items <= 0 or commands <= 0
        {
            return
        }

        // A part only tells the mean of its items, so a frame of few parts sees the density in
        // coarse steps; frames cut elsewhere refine it, hence the blend with what is known. A slice
        // the frame did not reach takes the mean of the others.
        let mean = commands / items
        for bucket in GraphBalance.Buckets
        {
            let sample = samples[bucket].items > 0 ? samples[bucket].commands / samples[bucket].items : mean
            .density[bucket] = .frames ? (.density[bucket] + sample) / 2 : sample
        }

        // A list runs slower than it should when its worker is preempted, or when its pipelines
        // compile on first use, never faster: the time of a command follows the lower envelope of
        // the measures, quick to fall and slow to rise, a rise of at most twice the time per frame.
        // The first frame compiles, so the pass is known from the second, at the lower of both.
        let perCommand = cast(f64, ticks) / commands
        .frames += 1
        if .frames <= 2
        {
            .ticksPerCommand = .frames == 1 ? perCommand : Math.min(.ticksPerCommand, perCommand)
        }
        else if perCommand < .ticksPerCommand
        {
            .ticksPerCommand += GraphBalance.Falling * (perCommand - .ticksPerCommand)
        }
        else
        {
            .ticksPerCommand += GraphBalance.Rising * (Math.min(perCommand, 2 * .ticksPerCommand) - .ticksPerCommand)
        }

        .known = .frames >= 2
    }
}

// Finds, by trial, how finely a [[GraphBalance]] cuts the frame.
//
// More parts spread the recording and translation of a frame over more workers, but every part
// costs something of its own: a command buffer to begin and reset, state to bind again, and on
// some devices the pass to resume on the GPU (a software rasterizer restarts it). Which count is
// best depends on the device, the driver and the load of the machine, so the tuner measures it.
// It runs `Epoch` frames at the kept level, then as many at a probe one step away, and keeps the
// probe when the median of its frames is lower by more than `Margin`; the next probe then goes on
// in the same direction, and after two misses it goes the other way at half the step, never below
// `MinStep`, so the level keeps following a changing scene or load. The first `Settle` frames of
// each run are not measured, while the cuts of the passes move to the new level.
struct GraphTuner
{
    level:     f64 = 0     // Log2 of the parts per worker that the balance aims at.
    kept:      f64         // Level kept, which the probes move away from.
    step:      f64 = 2     // Distance of a probe from the kept level, in octaves.
    direction: f64 = 1     // Side of the next probe.
    misses:    u32         // Probes in a row that did not win.
    probing:   bool        // Whether the frames being measured run at a probe.
    frames:    u32         // Frames of the current run.
    reference: f64         // Median cost of the last run at the kept level.
    samples:   [GraphTuner.Epoch] f64
}

impl GraphTuner
{
    const Epoch   = 12_u32
    const Settle  = 2_u32
    const Margin  = 0.05_f64
    const MinStep = 0.5_f64
    const Lowest  = -4.0_f64     // One part per sixteen workers: most passes stay whole.
    const Highest = 3.0_f64      // Eight parts per worker.

    // Returns the parts per worker the frame aims at.
    mtd const oversubscription()->f64 => Math.pow(2.0_f64, .level)

    // Takes in the cost of one frame, in any unit, measured at the current level.
    mtd measure(cost: f64)
    {
        .frames += 1
        if .frames <= Settle
        {
            return
        }

        .samples[.frames - Settle - 1] = cost
        if .frames < Settle + Epoch
        {
            return
        }

        .frames = 0
        Slice.sort(.samples[0 until Epoch])
        let median = (.samples[Epoch / 2 - 1] + .samples[Epoch / 2]) / 2
        if not .probing
        {
            .reference = median
            .startProbe()
            return
        }

        // A probe that wins becomes the kept level and the next one goes further the same way.
        .probing = false
        if median < .reference * (1 - Margin)
        {
            .kept   = .level
            .misses = 0
            return
        }

        .level     = .kept
        .misses    += 1
        .direction = -.direction
        if .misses >= 2
        {
            .misses = 0
            .step   = Math.max(.step / 2, MinStep)
        }
    }

    // Moves the level one step from the kept one, within its bounds.
    mtd startProbe()
    {
        var next = Math.clamp(.kept + .direction * .step, Lowest, Highest)
        if next == .kept
        {
            .direction = -.direction
            next       = Math.clamp(.kept + .direction * .step, Lowest, Highest)
        }

        .level   = next
        .probing = true
    }
}

// Keeps the tuning samples for one effective allowance.
struct GraphWorkerTuner
{
    workers: u32
    tuner:   GraphTuner
}

// Keeps the learned pass costs and worker-specific tuning samples of one logical view.
struct GraphRecordingHistory
{
    costs:            Array!{GraphPassCost}
    costIndices:      HashTable!{u64, u32}      // One past the retained cost index by key.
    frame:            u64                      // Graph executions of this view.
    nextExpiry:       u64 = Swag.U64.Max        // Earliest frame when a retained cost could expire.
    tuner:            GraphTuner               // Parts per worker for the first full pool size.
    workerTuners:     Array!{GraphWorkerTuner}  // Tuning for other allowances used by this view.
    tunerWorkers:     u32                      // Effective allowance of the inline tuner.
    tunedWorkerIndex: u32                      // One past the active array index, zero for the inline tuner.
}

// Splits the passes of a [[RenderGraph]] into parts of balanced cost, from the costs measured in
// the frames before.
//
// The recording of the parts of a frame and their translation by the device run as parallel jobs.
// A fixed number of items per part gives jobs of very different lengths: the draws of one pass
// cost more than those of another, and a few long jobs then keep one worker busy while the others
// wait. The balance predicts the cost of every live pass from its density ([[GraphPassCost]]),
// aims at a number of parts per worker over the whole frame, never below `minPartTicks` a part, and
// cuts each pass where its predicted cost is evenly shared. How many parts per worker pay off is
// found by trial ([[GraphTuner]]). A pass the graph has not
// measured yet keeps the fixed size of [[RenderGraph.itemsPerList]].
//
// After the frame, the measured time of every part is folded into the cost of its pass. Under the
// load of other work the cost of every part rises alike, so the number of parts of a pass follows
// the share of the frame it takes, not the speed of the machine.
struct GraphBalance
{
    using history:    GraphRecordingHistory  // Measurements of the active view or the stand-alone graph.
    nextKeys:         HashTable!{string, u64}  // Next key of a name while assigning a frame's keys.
    keys:             Array!{u64}             // Key of each declared pass of the frame.
    minPartTicks:     u64                     // Fewest predicted ticks a part takes; zero for 250 microseconds.
    smallNameLayouts: u32                     // Consecutive layouts with an oversized name table.
}

impl GraphBalance
{
    const Buckets      = 16_u32
    const Falling      = 0.5_f64      // Weight of a faster frame in the time of a command.
    const Rising       = 0.05_f64     // Weight of a slower frame in the time of a command.
    const MinItems     = 32_u32       // Fewest items a balanced part holds.
    const MaxParts     = 64_u32       // Most parts a pass is cut into.
    const ForgetFrames = 600_u64      // Frames after which the cost of a pass no longer declared is dropped.
    const NameTableShrinkCapacity = 1024_u64
    const NameTableShrinkDelay    = 64_u32

    // Returns the index of the cost of a pass, creating it, and marks it seen in this frame.
    mtd costOf(key: u64)->u32
        where ends .costs
        where ends .costIndices
    {
        let entry = .costIndices.findOrAdd(key)
        if entry.value
        {
            let index = entry.value - 1
            .costs[index].seen = .frame
            return index
        }

        .costs.add({key: key, seen: .frame})
        .nextExpiry = Math.min(.nextExpiry, .frame + ForgetFrames + 1)
        entry.value = cast(u32, .costs.count)
        return entry.value - 1
    }

    // Starts a frame of `passes`: drops the costs of passes long gone, and gives each pass its key.
    mtd begin(passes: [..] const GraphPassEntry)
        where ends .keys
        where ends .nextKeys
    {
        .frame += 1
        if .frame >= .nextExpiry
        {
            .expireCosts()
        }

        .keys.clear()
        for pass in passes
        {
            if let entry = .nextKeys.tryFind(pass.name)
            {
                .keys.add(entry.value)
                entry.value = followingKey(entry.value)
            }
            else
            {
                let key = Hash.xxHash64(cast([..] const u8, pass.name))
                .keys.add(key)
                discard .nextKeys.add(pass.name, followingKey(key))
            }
        }

        // Clearing the scratch table scans to its last occupied slot. Give other views and
        // brief changes in pass count time to reuse the allocation before releasing it.
        if .nextKeys.capacity >= NameTableShrinkCapacity
        {
            .smallNameLayouts = .nextKeys.count <= .nextKeys.capacity / 8 ? .smallNameLayouts + 1 : 0
            if .smallNameLayouts == NameTableShrinkDelay
            {
                .nextKeys.free()
                .smallNameLayouts = 0
                return
            }
        }

        .nextKeys.clear()
    }

    // Recording a pass can only delay its expiry. Refresh that deadline when the scan is due.
    private mtd expireCosts()
    {
        .nextExpiry = Swag.U64.Max
        var kept = 0_u64
        for ref cost, index in .costs
        {
            let expires = cost.seen + ForgetFrames + 1
            if .frame >= expires
            {
                .costIndices.remove(cost.key)
                continue
            }

            if kept != index
            {
                .costs[kept] = deref cost
                let entry = unwrap .costIndices.tryFind(cost.key)
                entry.value = cast(u32, kept + 1)
            }

            .nextExpiry = Math.min(.nextExpiry, expires)
            kept += 1
        }

        .costs.resize(kept)
    }

    private func followingKey(key: u64)->u64 => key * #wrap 0x9E37_79B9_7F4A_7C15 + #wrap 1

    // Returns the ticks a part aims at, for a frame whose live passes are predicted to take
    // `total` ticks. A probe and its reference both use the same worker allowance.
    mtd partTicks(total: f64, workers = 0_u32)->f64 => .partTicks(total, workers, Swag.workerCount() + 1)

    mtd partTicks(total: f64, workers, available: u32)->f64
    {
        let runners = workers ? Math.min(workers, available) : available
        if not .tunerWorkers
        {
            .tunerWorkers = available
        }

        .tunedWorkerIndex = 0
        if runners != .tunerWorkers
        {
            for ref entry, index in .workerTuners where entry.workers == runners
            {
                .tunedWorkerIndex = cast(u32, index + 1)
                break
            }

            if not .tunedWorkerIndex
            {
                .workerTuners.add({workers: runners})
                .tunedWorkerIndex = cast(u32, .workerTuners.count)
            }
        }

        return Math.max(total / (runners * .activeTuner().oversubscription()), .minimumPartTicks())
    }

    mtd const minimumPartTicks()->f64
        => .minPartTicks ? cast(f64, .minPartTicks) : cast(f64, Time.monotonicFrequency()) / 4000

    mtd measure(ticks: u64)
    {
        .activeTuner().measure(cast(f64, ticks))
    }

    mtd activeTuner()->*GraphTuner
        where result from me
        => .tunedWorkerIndex ? ref .workerTuners[.tunedWorkerIndex - 1].tuner : ref .tuner

    // Lower bound required by a pass's item limit, at most `MaxParts`: every part costs a command
    // list, so a pass of millions of items takes longer lists rather than thousands of them.
    func minimumParts(items, maxItems: u32)->u32 => items and maxItems ? Math.min(1 + (items - 1) / maxItems, MaxParts) : 1

    // Upper bound considered by the adaptive splitter before applying a hard item limit.
    func maximumAdaptiveParts(items: u32)->u32 => Math.min(MaxParts, Math.max(items / MinItems, 1))

    // Returns how many parts `items` items of a pass whose cost is `cost` are cut into, for parts
    // of about `target` ticks. A count of more than eight changes only when it moves by more than
    // an eighth, so the cuts do not follow the noise of the measures. A nonzero update
    // becomes the retained preference only if the graph submits successfully.
    func parts(cost: *const GraphPassCost, items: u32, target: f64)->struct {count: u32, update: u32}
    {
        let most   = maximumAdaptiveParts(items)
        let wanted = Math.clamp(cast(u32, Math.max(Math.round(cost.predict(items) / target), 1)), 1, most)
        let kept   = Math.min(cost.parts, most)
        if kept and Math.abs(cast(s64, wanted) - kept) * 8 < kept
        {
            return {kept, 0}
        }

        return {wanted, wanted}
    }
}
