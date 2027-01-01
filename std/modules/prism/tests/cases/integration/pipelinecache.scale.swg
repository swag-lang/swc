#global private
using Core, Core.Math

// A real Vulkan draw can use material pipeline indices beyond the sort key's grouping bits.
// Placeholder cache entries model prior permutations without creating thousands of native pipelines.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    const Boundary = 16_384_u32
    let device = openTestDevice({validation: true})
    defer closeTestDevice(device)
    let gpu: IDevice = device
    var scene = texturedSquares(1, {})
    scene.materials[0].setTexture(.BaseColor, {})
    var world: RenderWorld
    world.extract(ref scene)
    let target = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)
    var camera: OrbitCamera
    camera.fit(squareBounds(0))

    var reference = expect Renderer.create(gpu, {quality: .Reference})
    reference.settings = cpuRenderSettings()
    reference.settings.shadows.enabled = false
    reference.settings.gpuCulling = false
    expect reference.upload(ref scene)
    expect reference.render(ref world, camera, target, {})
    let expected = expect Prism.readTarget(gpu, target)
    Swag.require(reference.drawnTriangles > 0)
    Swag.require(expected.pixelColor(32, 32).argb != expected.pixelColor(0, 0).argb, "the reference does not show the square")

    var expanded = expect Renderer.create(gpu, {quality: .Reference})
    expanded.settings = reference.settings
    for index in Boundary + 2
    {
        discard expanded.pipelines.add({materialShader: index + 1}, {})
    }
    expect expanded.upload(ref scene)
    expect expanded.render(ref world, camera, target, {})
    let actual = expect Prism.readTarget(gpu, target)
    let submitted = ref expanded.frameSlots[expanded.frameSlot]
    var highPipeline = false
    for state in submitted.pipelines where state.shading != PipelineCache.Missing and state.shading >= Boundary
    {
        highPipeline = true
    }
    Swag.require(highPipeline and expanded.drawnTriangles > 0)
    Swag.require(actual.pixels.toSlice() == expected.pixels.toSlice(), "a high pipeline index changed the rendered image")
    Swag.require(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}
