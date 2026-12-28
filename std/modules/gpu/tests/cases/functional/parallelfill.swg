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

private struct TransformPush
{
    values: Canvas.Elements!{u32}
    count:  u32
    first:  u32
    source: Canvas.ConstElements!{u32}
}

#[Swag.Shader.Compute(64)]
private func transformWords(push: TransformPush)
{
    let index = Swag.Shader.globalInvocationId().x
    if index < push.count
    {
        push.values[index] = (push.first + index) ^ push.source[index]
    }
}

#test
{
    let cpu = expect CpuDevice.open({checkShaders: true})
    defer CpuDevice.close(cpu)
    var source, values: [73] u32
    for index in source.count
    {
        source[index] = 100 + cast(u32, index)
    }

    expect parallelTransformOn(cpu, Swag.Shader.of(transformWords), values[7 until 72], source[7 until 72], 7)
    for value, index in values
    {
        let i = cast(u32, index)
        Swag.require(source[index] == 100 + i)
        Swag.require(value == (i >= 7 and i < 72 ? i ^ (100 + i) : 0))
    }
}

private struct GridPush
{
    values: Canvas.Elements!{u32}
    width:  u32
    height: u32
}

#[Swag.Shader.Compute(8, 8)]
private func countGrid(push: GridPush)
{
    let at = Swag.Shader.globalInvocationId()
    if at.x < push.width and at.y < push.height
    {
        let index = at.y * push.width + at.x
        push.values[index] += at.x + 100 * at.y + 1
    }
}

#test
{
    let cpu = expect CpuDevice.open({checkShaders: true})
    defer CpuDevice.close(cpu)
    const Width  = 13_u32
    const Height = 9_u32
    const Count  = Width * Height
    var values: [Count + 3] u32
    expect parallelGridOn(cpu, Swag.Shader.of(countGrid), values[until Count], Width, Height)
    for value, index in values
    {
        let i = cast(u32, index)
        Swag.require(value == (i < Count ? i % Width + 100 * (i / Width) + 1 : 0))
    }
}
