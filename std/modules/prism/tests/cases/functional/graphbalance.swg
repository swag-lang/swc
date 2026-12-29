#global private

using Core, Core.Math

// Push constants of one recorded draw.
struct BalancedDraw
{
    value: u32
    pad:   [3] u32
}

// A pass of `items` draws, numbered by item, whose items from `heavyFrom` on also record four
// push constant blocks that the draw does not read: they cost three times the commands.
struct UnevenPass
{
    target:    GraphResource
    heavyFrom: u32
}

impl IRenderPass for UnevenPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, items: GraphItems)
    {
        commands.resumePass(graph.target(.target))
        for index in items.first until items.first + items.count
        {
            if index >= .heavyFrom
            {
                for _ in 4
                {
                    commands.setPushConstants(BalancedDraw{value: 0xFFFF_FFFF})
                }
            }

            commands.setPushConstants(BalancedDraw{value: index})
            commands.draw(3)
        }

        commands.endPass()
    }
}

// Returns the draw index of every draw of the device's submissions, in order, and the number of
// draws of each submission.
func submittedDraws(device: *const RecordingDevice)->struct {draws: Array!{u32}, perList: Array!{u32}}
{
    var result: #returntype
    for submission in device.submissions
    {
        var push  = 0_u64
        var count = 0_u32
        for command in submission.commands
        {
            switch command.kind
            {
            case .SetPushConstants:
                push = command.dataOffset

            case .Draw:
                var value: u32
                Memory.copy(ref value, submission.uniforms.toSlice().buffer + push, 4)
                result.draws.add(value)
                count += 1

            default:
                break
            }
        }

        result.perList.add(count)
    }

    return result
}

// Repeated passes retain distinct cost keys when another pass is inserted ahead of them.
#test
{
    var balance: GraphBalance
    let shadow = GraphPassEntry{name: "shadow"}
    let opaque = GraphPassEntry{name: "opaque"}
    balance.begin([shadow, shadow, shadow])
    let first  = balance.keys[0]
    let second = balance.keys[1]
    let third  = balance.keys[2]
    Swag.require(first != second and first != third and second != third)

    balance.begin([opaque, shadow, shadow, shadow])
    Swag.require(balance.keys[1] == first and balance.keys[2] == second and balance.keys[3] == third)
}

// Every declaration takes an ordinal, including dead passes, and expiration keeps the retained costs.
#test
{
    const Count = 1024
    var passes: Array!{GraphPassEntry}
    var expected: Array!{u64}
    passes.reserve(Count)
    expected.resize(Count)
    for index in Count
    {
        passes.add({name: index & 1 ? "shadow" : "opaque", live: index % 3 != 0})
    }

    var balance: GraphBalance
    balance.begin(passes.toSlice())
    let opaque = Hash.xxHash64(cast([..] const u8, "opaque"))
    let shadow = Hash.xxHash64(cast([..] const u8, "shadow"))
    expected[0] = opaque
    expected[1] = shadow
    for index in Count
    {
        if index >= 2
        {
            expected[index] = expected[index - 2] * #wrap 0x9E37_79B9_7F4A_7C15 + #wrap 1
        }

        Swag.require(balance.keys[index] == expected[index])
        if passes[index].live
        {
            let cost = balance.costOf(expected[index])
            balance.costs[cost].frames = cast(u32, index + 1)
        }
    }

    balance.begin([])
    let last = expected[Count - 2]
    let retained = balance.costOf(last)
    Swag.require(balance.costs[retained].frames == Count - 1)
    balance.frame += GraphBalance.ForgetFrames - 1
    balance.begin(passes.toSlice())
    Swag.require(balance.costs.count == 1)
    Swag.require(balance.costOf(last) == 0 and balance.costs[0].frames == Count - 1)
    let expired = balance.costOf(expected[1])
    Swag.require(expired == 1 and balance.costs[expired].frames == 0)
    Swag.require(balance.keys.toSlice() == expected.toSlice())

    balance.begin([])
    Swag.require(balance.costs.count == 2)
    balance.frame += GraphBalance.ForgetFrames - 1
    balance.begin([])
    Swag.require(balance.costs.isEmpty())
    Swag.require(balance.costOf(last) == 0 and balance.costs[0].frames == 0)
}

// A large name table is reused across short gaps and released after sustained small layouts.
#test
{
    var names: [1024] String
    var large: Array!{GraphPassEntry}
    large.reserve(names.count)
    for ref name, index in names
    {
        deref name = Format.toString("pass %", index)
        large.add({name: name.toString()})
    }

    let small: [3] GraphPassEntry = [{name: "shadow"}, {name: "opaque"}, {name: "shadow"}]
    var balance: GraphBalance
    balance.begin(small)
    let expected = [balance.keys[0], balance.keys[1], balance.keys[2]]
    balance.begin(large.toSlice())
    let largeCapacity = balance.nextKeys.capacity
    let lastLargeKey  = balance.keys.back()
    Swag.require(largeCapacity >= GraphBalance.NameTableShrinkCapacity)

    for _ in GraphBalance.NameTableShrinkDelay - 1
    {
        balance.begin(small)
        Swag.require(balance.keys.toSlice() == expected and balance.nextKeys.capacity == largeCapacity)
    }

    balance.begin(large.toSlice())
    Swag.require(balance.keys.back() == lastLargeKey and balance.nextKeys.capacity == largeCapacity)
    for _ in GraphBalance.NameTableShrinkDelay - 1
    {
        balance.begin(small)
        Swag.require(balance.keys.toSlice() == expected and balance.nextKeys.capacity == largeCapacity)
    }

    balance.begin(small)
    Swag.require(balance.keys.toSlice() == expected and not balance.nextKeys.capacity)
    balance.begin(small)
    Swag.require(balance.keys.toSlice() == expected and balance.nextKeys.capacity < largeCapacity)
    balance.begin(large.toSlice())
    Swag.require(balance.keys.back() == lastLargeKey and balance.nextKeys.capacity == largeCapacity)
}

// Whole passes cover every bucket equally. A partial list keeps its fractional edge weights.
#test
{
    var samples: [GraphBalance.Buckets] GraphCostSample
    GraphPassCost.measure(samples, 10, 0, 10, 30)
    GraphPassCost.measure(samples, 10, 2, 4, 14)
    GraphPassCost.measure(samples, 10, 4, 4, 64)

    let overlap: [GraphBalance.Buckets] f64 = [0, 0, 0, 0.5, 0.625, 0.625, 0.25, 0, 0, 0, 0, 0, 0, 0, 0, 0]
    for sample, bucket in samples
    {
        Swag.require(sample.items == 0.625 + overlap[bucket])
        Swag.require(sample.commands == 1.875 + 7 * overlap[bucket])
    }
}

// A sample beneath the timer resolution cannot establish or poison a learned pass cost.
#test
{
    var cost: GraphPassCost
    var samples: [GraphBalance.Buckets] GraphCostSample
    GraphPassCost.measure(samples, 32, 0, 32, 64)

    cost.fold(samples, 0)
    cost.fold(samples, 128)
    Swag.require(not cost.known and cost.frames == 1)
    cost.fold(samples, 0)
    cost.fold(samples, 256)
    Swag.require(cost.known and cost.frames == 2 and cost.predict(32) == 128)

    cost.fold(samples, 0)
    Swag.require(cost.frames == 2 and cost.predict(32) == 128)
}

// A measured pass is cut where its commands are evenly shared: a slice of the item range whose
// items record three times the commands receives a third of the items in a part.
#test
{
    var cost: GraphPassCost
    for bucket in GraphBalance.Buckets
    {
        cost.density[bucket] = bucket < GraphBalance.Buckets / 2 ? 1 : 3
    }

    cost.ticksPerCommand = 2
    Swag.require(cost.predictRange(1600, 790, 810) == 80)
    Swag.require(cost.predictRange(10, 4, 6) == 8)
    Swag.require(cost.predictRange(0, 0, 0) == 0)

    // 3200 commands in four parts of 800: the light half in one part, the heavy half in three.
    var bounds: Array!{u32}
    cost.cut(1600, 4, ref bounds)
    let expected: [5] u32 = [0, 800, 1067, 1333, 1600]
    Swag.require(bounds.count == 5)
    for value, index in bounds
    {
        Swag.require(value == expected[index])
    }

    // Every part keeps an item, even when the cost lies in a few items.
    var crowded: GraphPassCost
    crowded.density[GraphBalance.Buckets - 1] = 1000
    bounds.clear()
    crowded.cut(10, 8, ref bounds)
    Swag.require(bounds.count == 9 and bounds[0] == 0 and bounds[8] == 10)
    for index in 8
    {
        Swag.require(bounds[index + 1] > bounds[index])
    }
}

// A bounded pass uses equal item spans, but the busiest span should start recording first.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    let display = expect gpu.createTarget({width: 4, height: 4})
    defer gpu.destroyTarget(display)
    var graph = RenderGraph{balancing: true, itemsPerList: 64}
    defer graph.release(gpu)
    graph.begin()
    let target = graph.importTarget("display", display)
    for name in ["uneven", "uniform"]
    {
        let pass = graph.addPass(name)
        graph.write(pass, target)
        graph.splitPass(pass, 128, maxItems: 64)
    }

    graph.balance.begin(graph.passes.toSlice())
    graph.balance.minPartTicks = 1
    let uneven = graph.balance.costOf(graph.balance.keys[0])
    let uniform = graph.balance.costOf(graph.balance.keys[1])
    for bucket in GraphBalance.Buckets
    {
        graph.balance.costs[uneven].density[bucket] = bucket < GraphBalance.Buckets / 2 ? 1 : 9
        graph.balance.costs[uniform].density[bucket] = 6
    }

    for ref cost in graph.balance.costs
    {
        cost.known = true
        cost.ticksPerCommand = 1
    }

    var first = UnevenPass{target, 64}
    var second = UnevenPass{target, 128}
    let recorders: [2] IRenderPass = [ref first, ref second]
    let pieces = expect graph.beginExecution(gpu, recorders, workers: 1)
    Swag.require(pieces == 4)
    let bounds: [6] u32 = [0, 64, 128, 0, 64, 128]
    Swag.require(graph.bounds.toSlice() == bounds[0 until bounds.count])
    let busiest = graph.recordParts[graph.recordOrder[0] & 0xF_FFFF]
    Swag.require(busiest.pass == 0 and busiest.part == 1)
    graph.recordNextPiece(recorders)
    Swag.require(graph.lists[0].commands.isEmpty() and not graph.lists[1].commands.isEmpty())
    graph.recordPieces(pieces - 1, recorders)
    Swag.require(graph.nextRecordPiece.load() == pieces)
    expect graph.endExecution(gpu, recorders)
}

// In-place frames need no recording queue, and the next parallel frame starts at its first piece.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    let display = expect gpu.createTarget({width: 4, height: 4})
    defer gpu.destroyTarget(display)
    var graph: RenderGraph
    graph.balancing = false
    defer graph.release(gpu)

    for lists, frame in [1_u32, 2, 1, 0, 2]
    {
        device.submissions.clear()
        graph.begin()
        graph.itemsPerList = lists == 2 ? 32 : 0
        var draw: UnevenPass
        if lists
        {
            let shown = graph.importTarget("display", display)
            let pass  = graph.addPass("draw in order")
            graph.write(pass, shown)
            graph.splitPass(pass, 64)
            draw = {shown, 32}
        }

        let recorders: [1] IRenderPass = [ref draw]
        let active = recorders[until (lists ? 1 : 0)]
        let pieces = expect graph.beginExecution(gpu, active)
        Swag.require(pieces == (lists > 1 ? lists : 0))
        Swag.require(graph.recordParts.count == pieces and graph.recordOrder.count == pieces)
        if not frame
        {
            Swag.require(graph.recordParts.capacity == 0 and graph.recordOrder.capacity == 0)
        }

        graph.recordPieces(pieces, active)
        expect graph.endExecution(gpu, active)

        let result = submittedDraws(ref device)
        Swag.require(result.perList.count == lists and result.draws.count == (lists ? 64 : 0))
        for value, item in result.draws
        {
            Swag.require(value == item)
        }
    }
}

// The tuner settles where the frame costs least, from noisy measures, and follows that point when
// it moves.
#test
{
    var tuner:  GraphTuner
    var random: Random.Generator
    random.seedU32(7)

    func run(tuner: *GraphTuner, random: *Random.Generator, best: f64, frames: u32)
    {
        for _ in frames
        {
            let distance = tuner.level - best
            let noise    = 1 + 0.1 * (random.nextF64() - 0.5)
            tuner.measure((10 + distance * distance) * noise)
        }
    }

    run(ref tuner, ref random, -2, 3000)
    Swag.require(Math.abs(tuner.kept + 2) <= 0.5)

    run(ref tuner, ref random, 2, 3000)
    Swag.require(Math.abs(tuner.kept - 2) <= 0.5)
    Swag.require(tuner.kept >= GraphTuner.Lowest and tuner.kept <= GraphTuner.Highest)
}

// Learning pauses while the host uses another allowance. Changes in worker
// availability cannot be accepted as a faster probe.
#test
{
    if not Swag.workerCount()
    {
        return
    }

    var balance: GraphBalance
    balance.minPartTicks = 1
    let epoch = GraphTuner.Settle + GraphTuner.Epoch
    for _ in epoch - 3
    {
        discard balance.partTicks(10000, 1)
        balance.measure(200)
    }

    for _ in epoch * 2
    {
        discard balance.partTicks(10000)
        balance.measure(50)
    }

    if Swag.workerCount() > 1
    {
        discard balance.partTicks(10000, 2)
        Swag.require(balance.activeTuner().frames == 0)
        balance.measure(100)
    }

    let before = balance.partTicks(10000, 1)
    Swag.require(balance.activeTuner().frames == epoch - 3 and not balance.activeTuner().probing)
    for _ in 3
    {
        balance.measure(200)
    }

    Swag.require(balance.activeTuner().probing and balance.activeTuner().reference == 200)
    Swag.require(balance.partTicks(10000, 1) < before)
    discard balance.partTicks(10000, Swag.workerCount() + 2)
    Swag.require(balance.activeTuner() == ref balance.tuner and balance.tuner.reference == 50)
}

// Growing the pool selects a fresh tuner and keeps the probe for the old effective allowance.
#test
{
    var balance: GraphBalance
    balance.minPartTicks = 1
    let epoch = GraphTuner.Settle + GraphTuner.Epoch

    for _ in epoch
    {
        discard balance.partTicks(10000, 0, available: 2)
        balance.measure(200)
    }

    let oldProbe = balance.partTicks(10000, 0, available: 2)
    Swag.require(balance.activeTuner().probing and balance.activeTuner().reference == 200)

    let grown = balance.partTicks(10000, 0, available: 4)
    Swag.require(grown == 2500 and balance.activeTuner().frames == 0 and not balance.activeTuner().probing)
    balance.measure(50)

    Swag.require(balance.partTicks(10000, 2, available: 4) == oldProbe)
    Swag.require(balance.activeTuner().probing and balance.activeTuner().reference == 200)
    for _ in epoch
    {
        balance.measure(200)
    }

    Swag.require(not balance.activeTuner().probing and balance.activeTuner().kept == 0)
    Swag.require(balance.partTicks(10000, 20, available: 4) == grown)
    Swag.require(balance.activeTuner().frames == 1 and not balance.activeTuner().probing)
    for _ in epoch - 1
    {
        balance.measure(50)
    }

    Swag.require(balance.activeTuner().probing and balance.activeTuner().reference == 50)
    Swag.require(balance.workerTuners.count == 1)
}

// A view can learn its draw cost without advancing a tuner whose probes cannot change the
// number of pieces. Interleaving such frames leaves the observations of larger frames intact.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    let display         = expect gpu.createTarget({width: 4, height: 4})
    defer gpu.destroyTarget(display)
    var graph: RenderGraph
    defer graph.release(gpu)
    graph.balancing    = true
    graph.itemsPerList = GraphBalance.MinItems

    const Small = 2 * GraphBalance.MinItems - 1
    const Large = Small + 1
    const Cap   = GraphBalance.MinItems
    let sizes:        [10] u32 = [Small, Large, Large, Small, Large, Small, Large, Large, Large, Large]
    let limits:       [10] u32 = [0, Cap, Cap / 2, 0, 0, 0, Cap, 0, 0, 0]
    let observations: [10] u32 = [0, 0, 0, 0, 1, 1, 1, 1, 2, 3]
    for items, frame in sizes
    {
        let floorLimited = frame == 7
        graph.balance.minPartTicks = floorLimited ? Swag.U64.Max : 1
        device.submissions.clear()
        graph.begin()
        let shown = graph.importTarget("display", display)
        let pass  = graph.addPass("host view")
        graph.write(pass, shown)
        let limit = limits[frame]
        graph.splitPass(pass, items, maxItems: limit)
        var draw   = UnevenPass{shown, items / 2}
        let recorders: [1] IRenderPass = [ref draw]
        let pieces = expect graph.beginExecution(gpu, recorders, workers: 1)
        graph.recordPieces(pieces, recorders)
        expect graph.endExecution(gpu, recorders)

        Swag.require(graph.balance.costs[0].frames == frame + 1)
        Swag.require(graph.balance.activeTuner().frames == observations[frame])
        if frame < 4
        {
            Swag.require(graph.balance.workerTuners.isEmpty())
        }

        let result = submittedDraws(ref device)
        Swag.require(result.draws.count == items)
        if floorLimited
        {
            Swag.require(result.perList.count == 1)
        }

        if limit
        {
            Swag.require(result.perList.count == items / limit)
            for count in result.perList
            {
                Swag.require(count == limit)
            }
        }
        for value, item in result.draws
        {
            Swag.require(value == item)
        }
    }
}

// A planned split does not become the next frame's reference unless the device accepts the graph.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    let display = expect gpu.createTarget({width: 4, height: 4})
    defer gpu.destroyTarget(display)
    var graph: RenderGraph
    defer graph.release(gpu)
    graph.balancing            = true
    graph.itemsPerList         = GraphBalance.MinItems
    graph.balance.minPartTicks = 1
    graph.balance.tunerWorkers = 1

    const Name  = "retry split"
    const Items = 9 * GraphBalance.MinItems
    let cost = graph.balance.costOf(Hash.xxHash64(cast([..] const u8, Name)))
    graph.balance.costs[cost].known           = true
    graph.balance.costs[cost].parts           = 9
    graph.balance.costs[cost].frames          = 4
    graph.balance.costs[cost].ticksPerCommand = 8
    for ref density in graph.balance.costs[cost].density
    {
        deref density = 1
    }

    let expected: [4] u32 = [4, 4, 9, 6]
    for count, attempt in expected
    {
        device.submissions.clear()
        graph.balance.tuner.level = attempt == 2 ? GraphTuner.Highest : 2
        graph.begin()
        let target = graph.importTarget("display", display)
        let pass   = graph.addPass(Name)
        graph.write(pass, target)
        graph.splitPass(pass, Items, maxItems: attempt == 3 ? 48 : 0)
        var draw = UnevenPass{target, Items / 2}
        let recorders: [1] IRenderPass = [ref draw]
        let pieces = expect graph.beginExecution(gpu, recorders, workers: 1)
        Swag.require(pieces == count)

        if attempt == 0
        {
            graph.release(gpu)
        }
        else
        {
            graph.recordPieces(pieces, recorders)
            if attempt == 1
            {
                device.submissionQuota = device.batches.count
                requireError(try graph.endExecution(gpu, recorders), Swag.SystemError,
                             message: "recording device submission quota reached")
                device.submissionQuota = Swag.U64.Max
            }
            else
            {
                expect graph.endExecution(gpu, recorders)
                let result = submittedDraws(ref device)
                Swag.require(result.perList.count == count and result.draws.count == Items)
                for value, item in result.draws
                {
                    Swag.require(value == item)
                }
            }
        }

        let accepted = attempt > 1 ? attempt - 1 : 0
        Swag.require(graph.submissions().count == (accepted ? 1 : 0))
        Swag.require(graph.balance.tuner.frames == accepted and graph.balance.costs[cost].frames == 4 + accepted)
        Swag.require(graph.balance.costs[cost].parts == (attempt == 3 ? 4 : 9))
    }
}

// A graph that balances its split passes cuts a measured pass by its commands: the parts of the
// heavy half hold fewer items than those of the light half. The parts still run every item once,
// in order, as one suspended and resumed pass, frame after frame.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    let display         = expect gpu.createTarget({width: 4, height: 4})
    var graph:  RenderGraph
    defer graph.release(gpu)

    const Items = 1024_u32
    graph.balancing            = true
    graph.itemsPerList         = 4096
    graph.balance.minPartTicks = 1
    graph.balance.tuner.level  = GraphTuner.Highest
    graph.balance.tuner.kept   = GraphTuner.Highest
    for frame in 10
    {
        device.submissions.clear()
        graph.begin()
        let shown = graph.importTarget("display", display)
        var pass  = UnevenPass{shown, Items / 2}
        let drawn = graph.addPass("uneven")
        graph.write(drawn, shown)

        // After measuring the skew, impose a hard limit on the same pass.
        // The previous density must never make a light part exceed the limit.
        let limit = frame >= 7 ? 97_u32 : 0_u32
        graph.splitPass(drawn, Items, maxItems: limit)
        let recorders: [1] IRenderPass = [ref pass]
        expect graph.execute(gpu, recorders)

        let result = submittedDraws(ref device)
        Swag.require(result.draws.count == Items)
        for value, index in result.draws
        {
            Swag.require(value == index)
        }

        let lists = device.submissions.count
        for submission, index in device.submissions
        {
            Swag.require(submission.resumed == (index > 0) and submission.suspended == (index + 1 < lists))
            Swag.require(not limit or result.perList[index] <= limit)
        }

        // The pass stays whole below `itemsPerList` items until two frames have measured it, the
        // first one compiling. Then it is balanced: first evenly, as one list shows no more than
        // the mean of its items, then by the commands its parts revealed.
        if frame < 2
        {
            Swag.require(lists == 1)
            continue
        }

        Swag.require(lists >= 2)
        if frame >= 3 and not limit
        {
            Swag.require(result.perList[0] > result.perList[lists - 1])
        }
    }
}
