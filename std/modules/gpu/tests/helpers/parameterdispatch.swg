#global #[Swag.StrictSafety]

using Core

struct LargeValues
{
    bias: u8
    table: [64] u32
}

struct LargeInPlace
{
    target: Canvas.Elements!{u32}
    values: LargeValues
    count: u32
}

#[Swag.Shader.Compute(4)]
func addLargeParameters(push: LargeInPlace)
{
    let index = Swag.Shader.globalInvocationId().x
    if index < push.count
    {
        push.target[index] += cast(u32, push.values.bias) + push.values.table[63 - index]
    }
}

struct LargeTransform
{
    source: Canvas.ConstElements!{u32}
    target: Canvas.Elements!{u32}
    values: LargeValues
    count: u32
}

#[Swag.Shader.Compute(4)]
func transformLargeParameters(push: LargeTransform)
{
    let index = Swag.Shader.globalInvocationId().x
    if index < push.count
    {
        push.target[index] = push.source[index] + cast(u32, push.values.bias) + push.values.table[63 - index]
    }
}

struct LargeBinary
{
    left, right: Canvas.ConstElements!{u32}
    target: Canvas.Elements!{u32}
    values: LargeValues
    count: u32
}

#[Swag.Shader.Compute(4)]
func combineLargeParameters(push: LargeBinary)
{
    let index = Swag.Shader.globalInvocationId().x
    if index < push.count
    {
        push.target[index] = push.left[index] + push.right[index] + cast(u32, push.values.bias) + push.values.table[63 - index]
    }
}

func largeParameterValues()->LargeValues
{
    var values: #returntype
    values.bias = 17
    for i in values.table.count
    {
        values.table[i] = cast(u32, 3 * i + 1)
    }
    return values
}

func checkLargeParameterDispatch(device: IDevice)
{
    let source = [51_u32, 33, 72, 81, 19]
    let right  = [5_u32, 4, 3, 2, 1]
    var extra  = largeParameterValues()
    let count  = cast(u32, source.count)
    let unary  = func|ref extra, count|(target: Canvas.Elements!{u32})->LargeInPlace => {target, extra, count}
    let copy   = func|ref extra, count|(input: Canvas.ConstElements!{u32}, target: Canvas.Elements!{u32})->LargeTransform => {input, target, extra, count}
    let binary = func|ref extra, count|(left, right: Canvas.ConstElements!{u32}, target: Canvas.Elements!{u32})->LargeBinary => {left, right, target, extra, count}

    var trace: ComputeDispatchTrace
    var context: ComputeContext
    expect context.open(device, ref trace)
    defer context.close()

    let code = Swag.Shader.of(addLargeParameters)
    Swag.require(code.constantSize > device.features().maxPushConstantBytes)
    let physical = unwrap code.parameterVariant
    Swag.require(physical.constantSize == 4)
    var output = source

    requireError(try context.dispatchBuffer(code, output, unary, count), Errors.BadParameterError,
                 "The compute push constants exceed the device limit")
    Swag.require(Slice.equals(output, source) and trace.stage == .Preflight and trace.stats.submissions == 0)
    expect context.dispatchToBuffer(addLargeParameters, output, unary)
    Swag.require(trace.stage == .Complete and trace.parameterBytes == #sizeof(LargeInPlace))
    Swag.require(trace.stats.uploadBytes == #sizeof(LargeInPlace) + #sizeof(source))
    Swag.require(trace.stats.pipelinesCreated == 1 and trace.stats.submissions == 1 and trace.stats.waits == 1)
    for i in source.count
    {
        Swag.require(output[i] == source[i] + extra.bias + extra.table[63 - i])
    }

    expect context.dispatchToBuffer(addLargeParameters, output, unary, count)
    Swag.require(trace.stats.pipelineReuses == 1 and trace.stats.submissions == 1)
    expect context.transformBuffer(transformLargeParameters, source, output, copy)
    Swag.require(trace.parameterBytes == #sizeof(LargeTransform) and trace.stats.readbackBytes == #sizeof(output))
    for i in source.count
    {
        Swag.require(output[i] == source[i] + extra.bias + extra.table[63 - i])
    }

    expect context.transformBuffer(combineLargeParameters, source, right, output, binary)
    Swag.require(trace.parameterBytes == #sizeof(LargeBinary) and trace.stats.readbackBytes == #sizeof(output))
    Swag.require(trace.stats.uploadBytes == #sizeof(LargeBinary) + #sizeof(source) + #sizeof(right))
    for i in source.count
    {
        Swag.require(output[i] == source[i] + right[i] + extra.bias + extra.table[63 - i])
    }
}
