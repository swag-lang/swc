#global private

using Core, Core.Math

func failed(error: Swag.Error)->bool => error.value() != null

// A pass clears a target, and readTarget returns the clear color, bottom row first.
#test
{
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    let gpu: IDevice = device

    let target = expect gpu.createTarget(TargetDesc{width: 4, height: 3})
    var list: CommandList
    list.beginPass(target, {1, 0.5, 0, 1})
    list.endPass()
    discard expect submitList(gpu, ref list)

    let image = expect gpu.readTarget(target)
    Swag.require(image.width == 4 and image.height == 3 and image.pixelFormat == .RGBA8)
    let pixels = image.pixels.toSlice()
    Swag.require(pixels[0] == 255 and pixels[1] == 128 and pixels[2] == 0 and pixels[3] == 255)
    Swag.require(pixels[pixels.count - 4] == 255)
    gpu.destroyTarget(target)

    var error: Swag.Error
    discard catch gpu.readTarget(target) into error
    Swag.require(failed(error))
}

// A multisampled target resolves its samples at the end of the pass.
#test
{
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    let gpu: IDevice = device

    let target = expect gpu.createTarget(TargetDesc{width: 2, height: 2, samples: 4})
    var list: CommandList
    list.beginPass(target, {0, 0, 1, 1})
    list.endPass()
    discard expect submitList(gpu, ref list)
    let image = expect gpu.readTarget(target)
    Swag.require(image.pixels[0] == 0 and image.pixels[2] == 255)
    gpu.destroyTarget(target)
}

// A target of a float format reads back its texels.
#test
{
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    let gpu: IDevice = device

    let target = expect gpu.createTarget(TargetDesc{width: 2, height: 2, format: .Rgba16Float})
    var list: CommandList
    list.beginPass(target, {0.5, 2, 0, 1})
    list.endPass()
    discard expect submitList(gpu, ref list)

    var texels: Array!{u8}
    if gpu is ITargetTexelReadback as readback
    {
        texels = expect readback.readTargetTexels(target)
    }

    Swag.require(texels.count == 2 * 2 * 8)

    // Half floats: 0.5 is 0x3800, 2 is 0x4000.
    Swag.require(texels[0] == 0x00 and texels[1] == 0x38 and texels[2] == 0x00 and texels[3] == 0x40)
    gpu.destroyTarget(target)
}

// A submission naming a dead handle runs nothing.
#test
{
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    let gpu: IDevice = device

    let target = expect gpu.createTarget(TargetDesc{width: 1, height: 1})
    gpu.destroyTarget(target)
    var list: CommandList
    list.beginPass(target, {0, 0, 0, 1})
    list.endPass()
    Swag.require(failsToSubmit(gpu, ref list))
    Swag.require(device.stats().passes == 0)
}

// A graphics pipeline compiles from GLSL and a bad stage fails; a mesh pipeline is refused.
#test
{
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    let gpu: IDevice = device

    let vertex   = "layout(location = 0) in vec3 position;\nvoid main() { gl_Position = vec4(position, 1.0); }\n"
    let fragment = "layout(location = 0) out vec4 color;\nvoid main() { color = vec4(1.0); }\n"
    let attributes: [1] VertexAttribute = [VertexAttribute{0, .Float3, 0, 0}]
    let desc     = PipelineDesc{shaders: {glslVertex: vertex, glslFragment: fragment, name: "test.cpudevice.targets"}, attributes: attributes}
    let pipeline = expect gpu.createPipeline(desc)
    gpu.destroyPipeline(pipeline)

    var error: Swag.Error
    var unnamed = desc
    unnamed.shaders.name = ""
    discard catch gpu.createPipeline(unnamed) into error
    Swag.require(failed(error))
    discard catch gpu.createComputePipeline({shaders: {glslCompute: "layout(local_size_x = 1) in; void main() {}"}}) into error
    Swag.require(failed(error))

    var bad = desc
    bad.shaders.glslFragment = "void main() { not glsl }"
    discard catch gpu.createPipeline(bad) into error
    Swag.require(failed(error))
    Swag.require(Utf8.contains(Errors.message(error.value()), "test.cpudevice.targets' (fragment)"))

    var mesh = desc
    mesh.shaders.glslMesh = "void main() {}"
    discard catch gpu.createPipeline(mesh) into error
    Swag.require(failed(error))
}

// Texel encoders round to nearest even and pin their byte values.
#test
{
    let rgba = CpuTexel.encode(.Rgba8, [0.5, 1, 0, 1])
    Swag.require(rgba[0] == 128 and rgba[1] == 255 and rgba[2] == 0)

    let srgb = CpuTexel.encode(.Rgba8Srgb, [0.5, 1, 0, 1])
    Swag.require(srgb[0] == 188 and srgb[1] == 255)

    let half = CpuTexel.encode(.Rgba16Float, [1, 0.5, 2, 0])
    Swag.require(half[0] == 0x00 and half[1] == 0x3C and half[2] == 0x00 and half[3] == 0x38 and half[5] == 0x40)
}
