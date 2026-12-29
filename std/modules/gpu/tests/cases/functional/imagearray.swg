#global private
#global #[Swag.StrictSafety]

using Core

struct ArrayPush
{
    target: u32
}

#[Swag.Shader.Compute]
func editArray(push: ArrayPush)
{
    let view = Swag.Shader.image2DArray(0, 3, push.target, .R32F)
    let size = Swag.Shader.extent(view)
    let a    = Swag.Shader.load(view, [0, 0, 0])
    let b    = Swag.Shader.load(view, [0, 0, 1])
    let code = cast(f32, size.x + 10 * size.y + 100 * size.z)
    Swag.Shader.store(view, size - 1, [a.x + 2.0 * b.x + code, 0, 0, 1])
}

internal func verifyImageArray(device: IDevice) fail
{
    let texture = try device.createTexture({width: 8, height: 6, format: .R32Float, levels: 2, storage: true,
                                            dimension: .Array2D, layers: 5}, [])
    defer device.destroyTexture(texture)
    for value, layer in [700.0_f32, 101, 202, 303, 900]
    {
        var pixels: [4 * 3] f32
        for i in pixels.count { pixels[i] = value }
        try device.writeTexture({texture, 1, layer: cast(u32, layer)}, Slice.asBytes(pixels))
    }
    var large: [8 * 6] f32
    large[0] = 43
    try device.writeTexture({texture, 0, layer: 1}, Slice.asBytes(large))

    let entry = try createStorageTextureLayers(device, texture, 1, 1, 3)
    defer device.destroyDescriptor(entry)
    let shader = Swag.Shader.of!{ArrayPush, .Compute}(editArray)
    Swag.require(shader.hasResourceInfo and shader.resources.count == 1)
    let image = shader.resources[0]
    Swag.require(image.set == 0 and image.binding == 3 and image.descriptorOffset == 0)
    Swag.require(image.kind == .Image and image.format == .R32F and image.access == (.Read | .Write))
    let pipeline = try device.createComputePipeline({shaders: {compute: shader}})
    defer device.destroyPipeline(pipeline)
    var commands: CommandList
    var change = Barrier.ofTexture(texture, .ShaderRead, .ShaderWrite)
    change.level, change.levelCount = 1
    change.face = 1
    change.faceCount = 3
    commands.barrier(change)
    commands.setPipeline(pipeline)
    commands.setPushConstants(ArrayPush{entry.index})
    commands.dispatch(1)
    change.before = .ShaderWrite
    change.after  = .ShaderRead
    commands.barrier(change)
    try device.wait(try device.submit({lists: [ref commands]}))

    var readback: Array!{u8}
    for value, layer in [700.0_f32, 101, 202, 303, 900]
    {
        readback.clear()
        try device.readTextureBytes({texture, 1, layer: cast(u32, layer)}, ref readback)
        for i in 12
        {
            // The last texel of local layer 2 is in layer 3 of the texture.
            let expected = layer == 3 and i == 11 ? 839.0_f32 : value
            Swag.require(Slice.loadAt!{f32}(readback.toSlice(), i * 4) == expected)
        }
    }
    readback.clear()
    try device.readTextureBytes({texture, 0, layer: 1}, ref readback)
    Swag.require(Slice.loadAt!{f32}(readback.toSlice(), 0) == 43)
}

#test
{
    let device = expect CpuDevice.open({checkShaders: true})
    defer CpuDevice.close(device)
    expect verifyImageArray(device)
}
