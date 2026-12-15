#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

// An explicit list states every barrier: sampling a target still drawn into is a violation, and
// the barrier that moves it first makes the same list valid.
#test
{
    var device: RecordingDevice
    device.lenient = true
    let gpu: IDevice = ref device
    let source       = expect gpu.createTarget({width: 4, height: 4, sampled: true})
    let target       = expect gpu.createTarget({width: 4, height: 4})
    let entry        = expect gpu.createTargetDescriptor(source)
    let pipeline     = expect gpu.createPipeline({shaders: {"vertex", "fragment"}, pushConstantBytes: cast(u32, #sizeof(u32))})
    let slots: [1] RecordedSlot = [{kind: .Texture, offset: 0}]
    device.declareSlots(pipeline, slots)

    func sample(commands: *CommandList, pipeline: PipelineHandle, entry: Descriptor, target: TargetHandle)
    {
        commands.beginPass(target, {0, 0, 0, 1})
        commands.setPipeline(pipeline)
        commands.setPushConstants(entry.index)
        commands.draw(3)
        commands.endPass()
    }

    var commands: CommandList
    commands.declareExplicit()
    sample(ref commands, pipeline, entry, target)
    discard expect submitList(gpu, ref commands)
    Swag.require(device.violations.count == 1 and device.violations[0] == "a texture is sampled in another state")

    commands.clear()
    commands.declareExplicit()
    commands.barriers([])
    Swag.require(commands.commands.isEmpty())
    commands.barrier(Barrier.ofTarget(source, .Color, .ColorTarget, .ShaderRead))
    commands.barriers([Barrier.ofTarget(source, .Depth, .DepthWrite, .DepthRead)])
    Swag.require(commands.commands.count == 1 and commands.barriersOf(commands.commands[0]).count == 2)
    sample(ref commands, pipeline, entry, target)
    let restores = [Barrier.ofTarget(source, .Color, .ShaderRead, .ColorTarget),
                    Barrier.ofTarget(source, .Depth, .DepthRead, .DepthWrite)]
    commands.barriers(restores)
    Swag.require(commands.barriersOf(commands.commands.back()).count == 2)
    discard expect submitList(gpu, ref commands)
    Swag.require(device.violations.count == 1 and device.stateOf(source.id) == .ColorTarget)

    // A barrier must start from the state its resource is in.
    commands.clear()
    commands.declareExplicit()
    commands.barrier(Barrier.ofTarget(source, .Color, .ShaderRead, .ColorTarget))
    discard expect submitList(gpu, ref commands)
    Swag.require(device.violations.count == 2 and device.violations[1] == "a barrier does not start from the state of its resource")
}

// Copies need their source and destination in the copy states, and a buffer of readback memory
// rests in the state copies write.
#test
{
    var device: RecordingDevice
    device.lenient = true
    let gpu:   IDevice = ref device
    let bytes: [16] u8 = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16]
    let source         = expect gpu.createBuffer(BufferDesc{size: 16, usage: .CopySource | .Storage}, bytes)
    let result         = expect gpu.createBuffer(BufferDesc{size: 16, usage: .CopyDest, memory: .Readback}, [])
    Swag.require(device.stateOf(source.id) == .AnyRead and device.stateOf(result.id) == .CopyDest)
    Swag.require(gpu.bufferAddress(source) == 0)
    var error: Swag.Error
    discard catch gpu.mapBuffer(source) into error
    Swag.require(Errors.message(error.value()) == "a buffer of device memory cannot be mapped")

    // Reading the resting state of a buffer is allowed, writing it is not.
    var commands: CommandList
    commands.declareExplicit()
    commands.copyBuffer(source, 0, result, 0, 16)
    commands.copyBuffer(result, 0, source, 0, 16)
    discard expect submitList(gpu, ref commands)
    Swag.require(device.violations.count == 2)
    Swag.require(device.violations[0] == "a copy reads a buffer in another state")
    Swag.require(device.violations[1] == "a copy writes a buffer in another state")
    let mapped = expect gpu.mapBuffer(result)
    Swag.require(mapped.count == 16)
    expect gpu.invalidateBuffer(result, 0, 16)
}
