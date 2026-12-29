#global private
#global #[Swag.StrictSafety]

using Core

struct ControlledPush
{
    descriptor: u32
}

#[Swag.Shader.Compute, Swag.Shader.StrictFloat32]
func controlled(push: ControlledPush)
{
    let values = Swag.Shader.buffer!{f32}(0, 2, push.descriptor)
    values[2] = values[0] + values[1]
}

#test
{
    let words = Swag.Shader.of(controlled).words
    let supported = DeviceFeatures{float32DenormPreserve: true, float32SignedZeroInfNanPreserve: true, float32Rte: true}
    expect checkShaderFloat32Controls(words, supported)

    var unsupported = supported
    unsupported.float32DenormPreserve = false
    requireError(try checkShaderFloat32Controls(words, unsupported), Errors.BadParameterError,
                 "The shader requires float32 denormal preservation")
    unsupported = supported
    unsupported.float32SignedZeroInfNanPreserve = false
    requireError(try checkShaderFloat32Controls(words, unsupported), Errors.BadParameterError,
                 "The shader requires float32 signed zero, infinity and NaN preservation")
    unsupported = supported
    unsupported.float32Rte = false
    requireError(try checkShaderFloat32Controls(words, unsupported), Errors.BadParameterError,
                 "The shader requires float32 round-to-nearest-even")
}

#test
{
    let device = expect CpuDevice.open({checkShaders: true})
    defer CpuDevice.close(device)
    let gpu: IDevice = device
    let features = gpu.features()
    Swag.require(features.float32DenormPreserve and features.float32SignedZeroInfNanPreserve and features.float32Rte)

    // Preserve a subnormal result of actual SPIR-V arithmetic.
    var values: [3] f32 = [cast #bit(f32, 1_u32), cast #bit(f32, 1_u32), 0]
    var context: ComputeContext
    expect context.open(gpu)
    defer context.close()
    let bind = func||(view: Canvas.Elements!{f32})->TypedControlledPush => {view}
    expect context.dispatchToBuffer(controlledTyped, values, bind, 1)
    Swag.require(cast #bit(u32, values[2]) == 2)
}

struct TypedControlledPush
{
    values: Canvas.Elements!{f32}
}

#[Swag.Shader.Compute, Swag.Shader.StrictFloat32]
func controlledTyped(push: TypedControlledPush)
{
    push.values[2] = push.values[0] + push.values[1]
}
