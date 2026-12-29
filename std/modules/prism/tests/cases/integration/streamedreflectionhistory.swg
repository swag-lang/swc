#global private

using Core

private func readLitHistory(gpu: IDevice, state: *const RenderViewState)->Pixel.Image
{
    for ref history in state.histories.histories where history.name == "lit scene" and history.valid
    {
        return expect readTexture(gpu, {history.textures[1 - history.current]})
    }

    Swag.require(false, "the view has no lit scene history")
    return {}
}

// A streamed color replacement must reach the lit history with reactivity
// attached to the changed material, so a screen ray sees it with the color.
#[Swag.TestTag("integration.renderer.vulkan.streamedreflectionhistory")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not ScreenSpaceLighting.supports(gpu.features())
    {
        reportSkippedCase()
        return
    }

    let path = writeLevelsFile()
    defer catch File.delete(path.toString())
    var scene = texturedSquares(2, {magFilter: .Nearest, minFilter: .Nearest, mipmapFilter: .None})
    scene.nodes[1].translation.x = 2.5
    addImageFile(ref scene, path)
    var unchanged = Pixel.Image.create(1, 1, .RGBA8)
    unchanged.fill(Pixel.Color.fromRgb(255, 0, 0))
    scene.images.add(#move unchanged)

    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}, brdfTableSize: 8, brdfTableSamples: 4})
    renderer.settings = cpuRenderSettings()
    renderer.settings.screenSpace.enabled = true
    renderer.settings.screenSpace.reflections = {enabled: true, resolution: .Full}
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    let firstTarget = expect gpu.createTarget({width: 96, height: 48})
    defer gpu.destroyTarget(firstTarget)
    let secondTarget = expect gpu.createTarget({width: 96, height: 48})
    defer gpu.destroyTarget(secondTarget)
    let camera = OrbitCamera{target: {1.25, 0, 0}, distance: 4, sceneRadius: 4, halfHeight: 1.5}
    let views: [2] RenderView = [
        {view: renderer.createView(), camera, target: firstTarget, settings: renderer.settings},
        {view: renderer.createView(), camera, target: secondTarget, settings: renderer.settings}]
    let first = unwrap renderer.stateOf(views[0].view)
    let second = unwrap renderer.stateOf(views[1].view)
    Threading.waitUntil("the original texture reaches full detail", func|renderer = ref renderer, world = ref world, views = ref views|()->bool
    {
        expect renderer.renderViews(world, deref views)
        return renderer.imageStreamingStats().complete == 1
    })
    for _ in 4
    {
        expect renderer.renderViews(ref world, views)
    }

    let before = readLitHistory(gpu, first)
    let oldColor = texelAt(before, 28, 24)
    let control = texelAt(before, 68, 24)
    Swag.require(oldColor.y > 0.1 and control.x > 0.1 and oldColor.w == 0 and control.w == 0)

    // Deliver a constant blue replacement through the same publication path
    // that commits a ready set of image transfers.
    let pixels: [4] u8 = [0, 0, 255, 255]
    let texture = expect gpu.createTexture({width: 1, height: 1, format: .Rgba8Srgb, mipmaps: false}, pixels)
    let descriptor = expect gpu.createTextureDescriptor(texture)
    renderer.swapImageTextures(0, [ImageReplacement{texture, descriptor}, {}])
    expect renderer.renderViews(ref world, views[until 1])
    let after = readLitHistory(gpu, first)
    let changed = texelAt(after, 28, 24)
    let untouched = texelAt(after, 68, 24)
    Swag.require(changed.z > 0.1 and changed.y == 0 and untouched == control)
    Swag.require(changed.w > 0.01, "the new source color carries no reflection reactivity")
    // A view that missed the publication frame still sees the edit once.
    expect renderer.renderViews(ref world, views)
    let firstSettled = readLitHistory(gpu, first)
    let secondEdited = readLitHistory(gpu, second)
    Swag.require(texelAt(firstSettled, 28, 24).w == 0 and texelAt(firstSettled, 68, 24) == control)
    Swag.require(texelAt(secondEdited, 28, 24) == changed and texelAt(secondEdited, 68, 24) == control)
    expect renderer.renderViews(ref world, views)
    let secondSettled = readLitHistory(gpu, second)
    Swag.require(texelAt(secondSettled, 28, 24).w == 0)
    Swag.require(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}
