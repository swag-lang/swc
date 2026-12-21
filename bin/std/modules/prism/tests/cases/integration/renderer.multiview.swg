#global private

using Core.Math

// Renders a camera feed into a sampled target, displays it on an emissive screen, and
// composes the screen and a second camera into distinct rectangles of one display target.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    var renderer     = expect Renderer.create(gpu, {quality: .Reference})

    var scene = texturedSquares(2, {})
    scene.materials[0] = lambertian({}, {1, 1, 1})
    scene.materials[1] = Material{unlit: true, baseColor: {0.7, 0.02, 0.02, 1}}
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)

    let feed    = expect gpu.createTarget({width: 16, height: 16, sampled: true})
    let left    = expect gpu.createTarget({width: 32, height: 24, sampled: true})
    let right   = expect gpu.createTarget({width: 32, height: 24, sampled: true})
    let display = expect gpu.createTarget({width: 70, height: 28})
    defer
    {
        gpu.destroyTarget(display)
        gpu.destroyTarget(right)
        gpu.destroyTarget(left)
        gpu.destroyTarget(feed)
    }

    var first, second: OrbitCamera
    first.fit(squareBounds(0))
    second.fit(squareBounds(1))
    var remote = second
    remote.target.x += 1000
    let texture: [1] ViewTexture = [{material: 0, slot: .Emissive, target: feed}]
    let settings = RenderSettings{environmentIntensity: 0, toneMapper: .Clamp, samples: 1}
    let views:   [3] RenderView  = [
        {view: renderer.createView(), camera: remote, target: feed, settings: settings, background: {0.08, 0.65, 0.15, 1}},
        {view: renderer.createView(), camera: first, target: left, settings: settings, textures: texture},
        {view: renderer.createView(), camera: second, target: right, settings: settings}]
    let layout: [2] ViewComposition = [
        {source: left,  region: {2, 2, 32, 24}},
        {source: right, region: {36, 2, 32, 24}}]
    for 2
    {
        expect renderer.renderViews(ref world, views)
        expect renderer.composeViews(display, layout, {0, 0, 1, 1})
    }

    let image   = expect gpu.readTarget(display)
    let monitor = image.pixelColor(18, 14)
    let player  = image.pixelColor(52, 14)
    Swag.require(Math.abs(cast(s32, monitor.g) - 166) <= 2 and monitor.r < 25 and monitor.b < 45)
    Swag.require(player.r > 200 and player.g < 50 and player.b < 50)
    Swag.require(image.pixelColor(35, 14).b == 255 and image.pixelColor(35, 14).g == 0)
    Swag.require(device.stats().stateMismatches == 0)
}

// A second view adds reflection variants without taking ownership of the first
// view's pipelines or borrowing its view buffer. Destroying the first keeps both paths live.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not ScreenSpaceLighting.supports(gpu.features())
    {
        return
    }

    var renderer = expect Renderer.create(gpu, {quality: .Reference})
    var scene = texturedSquares(1, {})
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    let target = expect gpu.createTarget({width: 64, height: 48})
    defer gpu.destroyTarget(target)
    var camera: OrbitCamera
    camera.fit(squareBounds(0))
    var settings = RenderSettings{samples: 1}
    settings.screenSpace.enabled = true
    settings.screenSpace.occlusion.enabled = true
    settings.screenSpace.reflections.enabled = false
    var request: [1] RenderView = [{view: renderer.createView(), camera: camera, target: target, settings: settings}]
    let first = request[0].view
    expect renderer.renderViews(ref world, request)
    let hzb = renderer.screenSpace.hzbPipeline.id
    let ao = renderer.screenSpace.gtaoPipeline.id
    Swag.require(hzb != 0 and ao != 0)
    request[0].view = renderer.createView()
    request[0].settings.screenSpace.reflections.enabled = true
    expect renderer.renderViews(ref world, request)
    let trace = renderer.screenSpace.tracePipelines[0].id
    Swag.require(trace != 0 and renderer.screenSpace.hzbPipeline.id == hzb)
    renderer.destroyView(first)
    expect renderer.renderViews(ref world, request)
    Swag.require(renderer.screenSpace.gtaoPipeline.id == ao and renderer.screenSpace.tracePipelines[0].id == trace)
    Swag.require(device.stats().stateMismatches == 0)
}
