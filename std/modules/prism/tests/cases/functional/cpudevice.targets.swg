#global private

using Core, Core.Math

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

    let image = expect Prism.readTarget(gpu, target)
    Swag.require(image.width == 4 and image.height == 3 and image.pixelFormat == .RGBA8)
    let pixels = image.pixels.toSlice()
    Swag.require(pixels[0] == 255 and pixels[1] == 128 and pixels[2] == 0 and pixels[3] == 255)
    Swag.require(pixels[pixels.count - 4] == 255)
    gpu.destroyTarget(target)

    var error: Swag.Error
    discard catch Prism.readTarget(gpu, target) into error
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
    let image = expect Prism.readTarget(gpu, target)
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

    let readback = expect gpu.readTargetTexels(target)
    gpu.destroyTarget(target)
    Swag.require(readback.width == 2 and readback.height == 2 and readback.format == .Rgba16Float)
    Swag.require(readback.bytes.count == 2 * 2 * 8)

    // Half floats: 0.5 is 0x3800, 2 is 0x4000.
    let bytes = readback.bytes.toSlice()
    Swag.require(bytes[0] == 0x00 and bytes[1] == 0x38 and bytes[2] == 0x00 and bytes[3] == 0x40)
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

// A graphics pipeline compiles its stages and a bad one fails; a mesh pipeline is refused.
#test
{
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    let gpu: IDevice = device

    let vertex   = #run testStage("placeCorner", """
        struct Corner { position: F32x3 }

        #[Swag.Shader(.Vertex)]
        func placeCorner(#[Swag.StageInput] corner: Corner)->ScreenVertex => {withAlpha(corner.position, 1)}
        """)
    let fragment = #run testStage("paintWhite", "#[Swag.Shader(.Fragment)] func paintWhite()->F32x4 => splat4(1)\n")
    let attributes: [1] VertexAttribute = [VertexAttribute{0, .Float3, 0, 0}]
    let desc     = PipelineDesc{shaders: {vertex, fragment, name: "test.cpudevice.targets"}, attributes: attributes}
    let pipeline = expect gpu.createPipeline(desc)
    gpu.destroyPipeline(pipeline)

    var error: Swag.Error
    var unnamed = desc
    unnamed.shaders.name = ""
    discard catch gpu.createPipeline(unnamed) into error
    Swag.require(failed(error))
    discard catch gpu.createComputePipeline({shaders: {compute: #run testStage("doNothing", "#[Swag.Shader(.Compute), Swag.Workgroup(1)] func doNothing() {}\n")}}) into error
    Swag.require(failed(error))

    var bad = desc
    bad.shaders.fragment = #run testStage("paintWrong", "#[Swag.Shader(.Fragment)] func paintWrong()->F32x4 => missing\n")
    discard catch gpu.createPipeline(bad) into error
    Swag.require(failed(error))
    Swag.require(Utf8.contains(Errors.message(error.value()), "test.cpudevice.targets' (fragment)"))

    var mesh = desc
    mesh.shaders.mesh = vertex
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
