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
    let gpu: IDevice = ref device
    let target = expect gpu.createTarget({width: 4, height: 4})

    var single: CommandList
    recordDraws(ref single, target, 0, Draws)
    expect gpu.submit(ref single)
    let expected = recordedDraws(ref device)
    Swag.require(expected.count == Draws)

    var lists: [Jobs] CommandList
    var jobs:  Threading.TaskGraph
    for job in Jobs
    {
        let list = ref lists[job]
        discard jobs.add(func|list, target, job|(_) { recordDraws(list, target, job * (Draws / Jobs), Draws / Jobs) })
    }

    expect jobs.run()

    var pointers: Array!{*const CommandList}
    for job in Jobs
    {
        pointers.add(ref lists[job])
    }

    device.submissions.clear()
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
    mtd impl record(graph: *const RenderGraph, commands: *CommandList)
    {
        recordDraws(commands, graph.target(.target), .index * 100, 100)
    }
}

// The render graph records its passes from parallel jobs and submits their lists in pass order.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    let display = expect gpu.createTarget({width: 4, height: 4})
    var graph: RenderGraph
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
