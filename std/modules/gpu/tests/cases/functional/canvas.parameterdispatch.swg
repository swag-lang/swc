#global private
#global #[Swag.StrictSafety]

using Core

const ValueCount = 5_u32

func copyOutput(commands: *CommandList, source, readback: BufferHandle)
{
    commands.barrier(Barrier.ofBuffer(source, .AnyRead, .CopySource))
    commands.copyBuffer(source, 0, readback, 0, ValueCount * #sizeof(u32))
    commands.barrier(Barrier.ofBuffer(source, .CopySource, .AnyRead))
}

func requireParameterCommands(canvas: *const Canvas.Context, commands: *const CommandList, unused: BufferHandle, expected: u64)
{
    Swag.require(canvas.parameterBuffers.count == expected and canvas.pipelines.count == 1)
    Swag.require(canvas.pipelines[0].stages.parameterBuffer)
    var dispatches, bindings: u64
    let push = commands.pushConstantData()
    for command in commands.commands
    {
        switch command.kind
        {
        case .Dispatch: dispatches += 1
        case .SetPushConstants:
            Swag.require(bindings < expected and command.dataSize == #sizeof(u32))
            Swag.require(Slice.loadAt!{u32}(push, command.dataOffset) == canvas.parameterBuffers[bindings].descriptor.index)
            bindings += 1
        case .Barrier:
            for barrier in commands.barriersOf(command) where barrier.resource == .Buffer
            {
                Swag.require(barrier.buffer != unused)
                for parameters in canvas.parameterBuffers
                {
                    Swag.require(barrier.buffer != parameters.handle)
                }
            }
        default: break
        }
    }
    Swag.require(dispatches == expected and bindings == expected)
}

internal func verifyCanvasParameterDispatch(device: IDevice) fail
{
    var canvas: Canvas.Context
    try canvas.open(device)
    defer canvas.close()
    let firstTarget = try device.createTarget({width: 1, height: 1, format: .Rgba8})
    defer device.destroyTarget(firstTarget)
    let secondTarget = try device.createTarget({width: 1, height: 1, format: .Rgba8})
    defer device.destroyTarget(secondTarget)
    let first = try canvas.createBuffer!{u32}(ValueCount)
    let second = try canvas.createBuffer!{u32}(ValueCount)
    let unused = try canvas.createBuffer!{u32}(ValueCount)
    let size = ValueCount * #sizeof(u32)
    let firstReadback = try device.createBuffer({size: size, usage: .CopyDest, memory: .Readback}, [])
    defer device.destroyBuffer(firstReadback)
    let secondReadback = try device.createBuffer({size: size, usage: .CopyDest, memory: .Readback}, [])
    defer device.destroyBuffer(secondReadback)

    var values = largeParameterValues()
    let shader = Swag.Shader.of(addLargeParameters)
    Swag.require(shader.constantSize > device.features().maxPushConstantBytes)
    try canvas.begin(firstTarget, {})
    requireError(try canvas.dispatchCode(shader, LargeInPlace{first.elements, values, ValueCount}, ValueCount), Errors.BadParameterError)
    Swag.require(canvas.commands.isEmpty() and canvas.parameterBuffers.isEmpty() and canvas.pipelines.isEmpty())
    try canvas.dispatch(addLargeParameters, LargeInPlace{first.elements, values, ValueCount})
    values.bias = 50
    try canvas.dispatch(addLargeParameters, LargeInPlace{first.elements, values, 4}, 4)
    values.table[63] = 900
    let firstList = canvas.finish()
    requireParameterCommands(ref canvas, firstList, unused.buffer, 2)
    var firstCopy: CommandList
    copyOutput(ref firstCopy, first.buffer, firstReadback)
    let firstTicket = try device.submit({lists: [firstList, ref firstCopy]})

    // Start another frame without waiting on the first. The borrowed list expires here,
    // but the accepted work can still read its parameter descriptors and their payloads.
    try canvas.begin(secondTarget, {})
    Swag.require(canvas.parameterBuffers.isEmpty())
    try canvas.dispatch(addLargeParameters, LargeInPlace{second.elements, values, ValueCount}, ValueCount)
    let secondList = canvas.finish()
    requireParameterCommands(ref canvas, secondList, unused.buffer, 1)
    var secondCopy: CommandList
    copyOutput(ref secondCopy, second.buffer, secondReadback)
    let secondTicket = try device.submit({lists: [secondList, ref secondCopy]})

    canvas.close()
    try device.wait(secondTicket)
    Swag.require(device.isComplete(firstTicket))
    try device.invalidateBuffer(firstReadback, 0, size)
    try device.invalidateBuffer(secondReadback, 0, size)
    let actualFirst = try device.mapBuffer(firstReadback)
    let actualSecond = try device.mapBuffer(secondReadback)
    let original = largeParameterValues()
    for at in ValueCount
    {
        let term = original.table[63 - at]
        let addition = at < 4 ? 50 + term : 0_u32
        Swag.require(Slice.loadAt!{u32}(actualFirst, at * #sizeof(u32)) == cast(u32, original.bias) + term + addition)
        Swag.require(Slice.loadAt!{u32}(actualSecond, at * #sizeof(u32)) == cast(u32, values.bias) + values.table[63 - at])
    }
}

#test
{
    let device = expect CpuDevice.open({checkShaders: true})
    defer CpuDevice.close(device)
    let gpu: IDevice = device
    let before = gpu.memoryStatus().heaps[0].usage
    expect verifyCanvasParameterDispatch(device)
    Swag.require(gpu.memoryStatus().heaps[0].usage == before)

    let odd = [1_u8, 2, 3, 4, 5]
    let words = computeParameterWords(ref odd)
    Swag.require(Slice.equals(Slice.asBytes(words.toSlice()), [1_u8, 2, 3, 4, 5, 0, 0, 0]))
}

#[Swag.Shader.Compute(4)]
func replaceLargeParameters(push: LargeInPlace)
{
    let at = Swag.Shader.globalInvocationId().x
    if at < push.count
    {
        push.target[at] = push.values.table[63 - at] + 3 * cast(u32, push.values.bias)
    }
}

#test
{
    let software = expect CpuDevice.open({checkShaders: true})
    defer CpuDevice.close(software)
    let device: IDevice = software
    let shader = Swag.Shader.of(addLargeParameters)
    let replacement = Swag.Shader.of(replaceLargeParameters)
    var missingVariant = deref replacement
    missingVariant.parameterVariant = null
    var invalidStorage = deref unwrap shader.parameterVariant
    invalidStorage.words = [0_u32]
    var invalidVariant = deref shader
    invalidVariant.parameterVariant = ref invalidStorage

    var canvas: Canvas.Context
    expect canvas.open(device)
    defer canvas.close()
    let target = expect device.createTarget({width: 1, height: 1, format: .Rgba8})
    defer device.destroyTarget(target)
    let buffer = expect canvas.createBuffer!{u32}(ValueCount)
    let values = largeParameterValues()
    let push = LargeInPlace{buffer.elements, values, ValueCount}
    let table = cast(u32, DescriptorKind.Buffer)
    let limit = software.tableSizes[table]
    software.tableSizes[table] = 2
    let before = device.memoryStatus().heaps[0].usage
    expect canvas.begin(target, {})
    expect canvas.dispatch(addLargeParameters, push, 0)
    requireError(try canvas.dispatch(addLargeParameters, push), Swag.SystemError)
    Swag.require(canvas.commands.isEmpty() and canvas.pipelines.isEmpty() and canvas.parameterBuffers.isEmpty())
    Swag.require(device.memoryStatus().heaps[0].usage == before)

    software.tableSizes[table] = limit
    expect canvas.replaceShaders([Canvas.ShaderReplacement{shader, ref invalidVariant}])
    requireError(try canvas.dispatch(addLargeParameters, push))
    Swag.require(canvas.commands.isEmpty() and canvas.pipelines.isEmpty() and canvas.parameterBuffers.isEmpty())
    Swag.require(device.memoryStatus().heaps[0].usage == before)

    expect canvas.replaceShaders([Canvas.ShaderReplacement{shader, shader}])
    expect canvas.dispatch(addLargeParameters, push)
    let abandoned = canvas.parameterBuffers[0].handle
    let pipeline = canvas.pipelines[0].pipeline
    requireError(try canvas.begin({}, {}), Errors.BadParameterError)
    discard expect software.bufferBytes(abandoned)
    expect canvas.begin(target, {})
    Swag.require(canvas.parameterBuffers.isEmpty() and canvas.commands.isEmpty())
    requireError(try software.bufferBytes(abandoned), Errors.BadParameterError)
    Swag.require(device.memoryStatus().heaps[0].usage == before)

    requireError(try canvas.replaceShaders([Canvas.ShaderReplacement{shader, ref missingVariant}]), Errors.BadParameterError)
    Swag.require(canvas.pipelines[0].pipeline == pipeline and canvas.edited[0].code == shader)
    expect canvas.replaceShaders([Canvas.ShaderReplacement{shader, replacement}])
    Swag.require(canvas.pipelines.count == 1 and canvas.pipelines[0].pipeline != pipeline)
    expect canvas.dispatch(addLargeParameters, push)
    let finished = canvas.finish()
    expect device.wait(expect device.submit({lists: [finished]}))
    expect device.wait(expect device.submit({lists: [finished]}))
    Swag.require(canvas.parameterBuffers.count == 1 and canvas.pipelines.count == 1)
    let result = expect software.bufferBytes(buffer.buffer)
    for at in ValueCount
    {
        Swag.require(Slice.loadAt!{u32}(result, at * #sizeof(u32)) == values.table[63 - at] + 3 * cast(u32, values.bias))
    }

    expect canvas.begin(target, {})
    Swag.require(canvas.parameterBuffers.isEmpty() and device.memoryStatus().heaps[0].usage == before)
}
