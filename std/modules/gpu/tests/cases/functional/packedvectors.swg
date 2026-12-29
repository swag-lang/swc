#global private
#global #[Swag.StrictSafety]

using Core, Core.Math.Simd

struct PackedOffset
{
    first, second: F32x3
}

struct PackedPush
{
    offset: PackedOffset
    values: Canvas.Elements!{F32x3}
    count:  u32
}

#[Swag.Shader.Compute(2)]
func addPacked(push: PackedPush)
{
    let index = Swag.Shader.globalInvocationId().x
    if index < push.count
    {
        push.values[index] += push.offset.first + push.offset.second
    }
}

// Both the nested push vectors and the twelve-byte storage stride retain their Swag layout.
#test
{
    let device = expect CpuDevice.open({checkShaders: true})
    defer CpuDevice.close(device)
    var context: ComputeContext
    expect context.open(device)
    defer context.close()

    var values: [3] F32x3 = [[1, 2, 3], [4, 5, 6], [7, 8, 9]]
    let bind = func||(view: Canvas.Elements!{F32x3})->PackedPush => {offset: {first: [1, 2, 3], second: [2, 3, 4]}, values: view, count: 3}
    expect context.dispatchToBuffer(addPacked, values, bind, 3)
    Swag.require(Swag.vecAll(values[0] == [4, 7, 10]))
    Swag.require(Swag.vecAll(values[1] == [7, 10, 13]))
    Swag.require(Swag.vecAll(values[2] == [10, 13, 16]))
}
