#global private

#test
{
    let cpu = expect CpuDevice.open({checkShaders: true})
    defer CpuDevice.close(cpu)
    var values: [73] u32
    expect parallelFillOn(cpu, values[13 until 72], 13, 100, 3)
    for value, index in values
    {
        Swag.require(value == (index >= 13 and index < 72 ? 100 + 3 * cast(u32, index) : 0))
    }
}

private struct WordPush
{
    values: Canvas.Elements!{u32}
    count:  u32
    first:  u32
}

#[Swag.Shader.Compute(64)]
private func maskIndices(push: WordPush)
{
    let index = Swag.Shader.globalInvocationId().x
    if index < push.count
    {
        push.values[index] = (push.first + index) ^ 0x7F_u32
    }
}

#test
{
    let cpu = expect CpuDevice.open({checkShaders: true})
    defer CpuDevice.close(cpu)
    var values: [73] u32
    expect parallelKernelOn(cpu, Swag.Shader.of(maskIndices), values[7 until 72], 7)
    for value, index in values
    {
        Swag.require(value == (index >= 7 and index < 72 ? cast(u32, index) ^ 0x7F_u32 : 0))
    }
}
