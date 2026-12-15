#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

// Push constants of one recorded draw.
struct DrawIndex
{
    value: u32
    pad:   [3] u32
}

// Records draws `first` to `first + count` into `commands`, one push constant block each.
func recordDraws(commands: *CommandList, target: TargetHandle, first, count: u32)
{
    commands.resumePass(target)
    for index in first until first + count
    {
        commands.setPushConstants(DrawIndex{value: index})
        commands.draw(3)
    }

    commands.endPass()
}

// Returns the draw index of every draw the device recorded, in submission order.
func recordedDraws(device: *const RecordingDevice)->Array!{u32}
{
    var result: #returntype
    for submission in device.submissions
    {
        var push = 0_u64
        for command in submission.commands
        {
            switch command.kind
            {
            case .SetPushConstants:
                push = command.dataOffset

            case .Draw:
                var value: u32
                Memory.copy(ref value, submission.uniforms.toSlice().buffer + push, 4)
                result.add(value)

            default:
                break
            }
        }
    }

    return result
}

// Command lists recorded by parallel jobs of a task graph, then submitted in order in one
// submission, run the same draws in the same order as one list recorded on one thread.
#test
{
    const Draws = 4000_u32
    const Jobs  = 8_u32

    var device: RecordingDevice
    let gpu:    IDevice = ref device
    let target = expect gpu.createTarget({width: 4, height: 4})

    var single: CommandList
    single.declareExplicit()
    recordDraws(ref single, target, 0, Draws)
    discard expect submitList(gpu, ref single)
    let expected = recordedDraws(ref device)
    Swag.require(expected.count == Draws)

    var lists: [Jobs] CommandList
    var jobs:  Threading.TaskGraph
    for job in Jobs
    {
        let list = ref lists[job]
        list.declareExplicit()
        discard jobs.add(func|list, target, job|(_) { recordDraws(list, target, job * (Draws / Jobs), Draws / Jobs) })
    }

    expect jobs.run()

    var pointers: Array!{*const CommandList}
    for job in Jobs
    {
        pointers.add(ref lists[job])
    }

    device.submissions.clear()
    device.batches.clear()
    let ticket = expect gpu.submit(SubmitDesc{lists: pointers.toSlice()})
    Swag.require(ticket.queue == .Graphics and ticket.isValid() and gpu.isComplete(ticket))
    Swag.require(device.batches.count == 1 and device.batches[0].count == Jobs)
    let recorded = recordedDraws(ref device)
    Swag.require(recorded.count == expected.count)
    for value, index in recorded
    {
        Swag.require(value == expected[index])
    }
}

// A pass that records 100 draws, numbered from 100 times its index.
struct OrderedPass
{
    target: GraphResource
    index:  u32
}

impl IRenderPass for OrderedPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        recordDraws(commands, graph.target(.target), .index * 100, 100)
    }
}

// The render graph records its passes from parallel jobs and submits their lists in pass order.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    let display         = expect gpu.createTarget({width: 4, height: 4})
    var graph:  RenderGraph
    defer graph.release(gpu)

    graph.begin()
    let shown = graph.importTarget("display", display)
    var passes:    [6] OrderedPass
    var recorders: Array!{IRenderPass}
    for index in 6
    {
        passes[index] = {shown, cast(u32, index)}
        recorders.add(ref passes[index])
        graph.write(graph.addPass("draws"), shown)
    }

    expect graph.execute(gpu, recorders.toSlice())
    Swag.require(device.submissions.count == 6 and device.batches.count == 1)
    let draws = recordedDraws(ref device)
    Swag.require(draws.count == 600)
    for value, index in draws
    {
        Swag.require(value == index)
    }
}

// A pass that records the draws of its range of items, numbered by item.
struct RangedPass
{
    target: GraphResource
}

impl IRenderPass for RangedPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, items: GraphItems)
    {
        recordDraws(commands, graph.target(.target), items.first, items.count)
    }
}

// Returns the number of draws of a recorded list.
func drawCount(submission: RecordedSubmission)->u32
{
    var result: u32
    for command in submission.commands where command.kind == .Draw
    {
        result += 1
    }

    return result
}

// A split pass of many items is recorded in parts of at least `itemsPerList` items, each into its
// own list, from parallel jobs. The lists follow each other in one submission: the first holds the
// barriers before the pass and is suspended, the middle ones are resumed and suspended, the last
// is resumed and holds the barriers after the pass; together they draw every item once, in order.
// A pass of fewer items, or a graph with no `itemsPerList`, records the pass whole.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    let display         = expect gpu.createTarget({width: 4, height: 4, sampled: true})
    var graph:  RenderGraph
    defer graph.release(gpu)

    // The display rests sampled, so that the pass has barriers before and after it.
    var toRead: CommandList
    toRead.declareExplicit()
    toRead.barrier(Barrier.ofTarget(display, .Color, .ColorTarget, .ShaderRead))
    discard expect submitList(gpu, ref toRead)
    device.submissions.clear()
    device.batches.clear()

    func frame(graph: *RenderGraph, gpu: IDevice, display: TargetHandle, items, itemsPerList: u32)
    {
        graph.begin()
        graph.itemsPerList = itemsPerList
        let shown = graph.importTarget("display", display, .ShaderRead)
        var pass  = RangedPass{shown}
        let drawn = graph.addPass("draws")
        graph.write(drawn, shown)
        graph.splitPass(drawn, items)
        let recorders: [1] IRenderPass = [ref pass]
        expect graph.execute(gpu, recorders)
    }

    // 1000 items in parts of at least 300: parts of 333, 333 and 334 items.
    frame(ref graph, gpu, display, 1000, 300)
    Swag.require(device.submissions.count == 3 and device.batches.count == 1)
    let parts: [3] u32 = [333, 333, 334]
    for submission, index in device.submissions
    {
        Swag.require(submission.explicit and drawCount(submission) == parts[index])
        Swag.require(submission.resumed == (index > 0) and submission.suspended == (index < 2))
        Swag.require(submission.barriers.isEmpty() == (index == 1))
    }

    // The display becomes a color target before the first part, and is sampled again after the last.
    func reaches(submission: RecordedSubmission, state: ResourceState)->bool
    {
        for recorded in submission.barriers where recorded.barrier.aspect == .Color and recorded.barrier.after == state
        {
            return true
        }

        return false
    }

    Swag.require(reaches(device.submissions[0], .ColorTarget) and reaches(device.submissions[2], .ShaderRead))
    let draws = recordedDraws(ref device)
    Swag.require(draws.count == 1000)
    for value, index in draws
    {
        Swag.require(value == index)
    }

    // Fewer items than a part holds, or no part size, keep the pass whole.
    let wholeSizes: [2] u32 = [300, 0]
    for itemsPerList in wholeSizes
    {
        device.submissions.clear()
        frame(ref graph, gpu, display, 299, itemsPerList)
        Swag.require(device.submissions.count == 1 and drawCount(device.submissions[0]) == 299)
        Swag.require(not device.submissions[0].resumed and not device.submissions[0].suspended)
    }
}
