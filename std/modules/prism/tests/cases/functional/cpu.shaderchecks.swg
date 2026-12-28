#global private

using Core, Core.Math, Gpu.Vulkan

// The shaders of the renderer, run with their checks: `submit` fails with a
// [[Prism.ShaderFaultError]] when one of them does something undefined. Small images are enough, as
// what these tests state is that the shaders run cleanly, not what they draw: the goldens do that.

const CheckedSize = 48_u32

// Renders `fixture` for three frames under `settings` on a device that checks its shaders.
func renderChecked(fixture: string, settings: Prism.RenderSettings, rayQuery = false)
{
    let device = expect openCpuTestDevice(rayQuery: rayQuery)
    defer closeCpuTestDevice(device)
    discard expect renderGi(device, fixture, CheckedSize, settings, 3)
}

// Returns settings with every effect of the screen and of the probes.
func everyEffect()->Prism.RenderSettings
{
    var result = screenSpaceSettings()
    result.screenSpace.reflections.enabled  = true
    result.screenSpace.occlusion.enabled    = true
    result.screenSpace.antiAliasing.enabled = true
    result.contactShadows.enabled           = true
    result.globalIllumination.enabled       = true
    result.globalIllumination.raysPerProbe  = 16
    result.globalIllumination.rayBudget     = 4096
    result.volumetricFog.enabled            = true
    result.volumetricFog.slices             = 16
    result.autoExposure.enabled             = true
    result.bloom.intensity                  = 0.1
    result.shadows.enabled                  = true
    result.shadows.softShadows              = true
    return result
}

#test
{
    renderChecked("relay-gold.glb", everyEffect())
}

#test
{
    var settings = everyEffect()
    settings.tracedReflections.enabled    = true
    settings.shadows.traced = {enabled: true, rays: 2}
    settings.screenSpace.occlusion.traced = true
    renderChecked("relay-silver.glb", settings)
    renderChecked("relay-silver.glb", settings, rayQuery: true)
}

#test
{
    var settings = everyEffect()
    settings.solarSky.enabled     = true
    settings.environmentIntensity = 1
    renderChecked("dye-ocean.glb", settings)
    renderChecked("transparency-lighting.glb", settings)
}

#test
{
    var settings = cpuRenderSettings()
    settings.samples = 4
    renderChecked("pbr-material-gallery.glb", settings)
    renderChecked("transparency-mask.glb", settings)
}

// The debug overlay: its lines, points, shapes, text, batches and ground grid.
#test
{
    var rig = expect GoldenRig.open(checked: true)
    defer rig.close()
    var scene = expect Prism.Scene.load(testFixturePath("cube.glb"))
    expect rig.renderer.upload(ref scene)
    var world: Prism.RenderWorld
    world.extract(ref scene)

    let overlay = Memory.new!{DebugDraw.Overlay}()
    let grid    = Memory.new!{DebugDraw.Grid}()
    let drawn: [2] Prism.IRenderOverlay = [overlay, grid]
    defer
    {
        for item in drawn
        {
            item.release(rig.gpu)
        }

        Memory.delete(grid)
        Memory.delete(overlay)
    }

    var frame  = overlay.begin()
    var writer = frame.writer()
    writer.line({-2, -1, 1.5}, {2, -1, 1.5}, {0, 1, 0, 1}, 2)
    writer.point({0, -1.6, 1.8}, {1, 1, 1, 1}, 7, .Ring)
    writer.sphere({-1.8, 1.8, 0}, 0.6, {1, 0.2, 0.2, 1}, .Solid)
    writer.box(Bounds{min: {-1.2, -1.2, -1.2}, max: {1.2, 1.2, 1.2}}, {1, 1, 1, 1}, .Wire, 1)
    writer.screenText(3, 3, "SCREEN", {size: 9, color: {1, 0.5, 0.2, 1}, background: {0.1, 0.1, 0.4, 1}})
    overlay.publish()

    var batchFrame: DebugDraw.Frame
    batchFrame.reset({})
    var batchWriter = batchFrame.writer()
    batchWriter.box(Bounds{min: {-0.3, -0.3, -0.3}, max: {0.3, 0.3, 0.3}}, {1, 0.4, 0.1, 1}, .Solid)

    // Enough blocks for the overlay to cull them on the device.
    for _ in 16
    {
        discard overlay.addBatch(ref batchFrame)
    }

    var settings: DebugDraw.GridSettings
    settings.visible = true
    settings.height  = -1.2
    grid.set(settings)
    discard expect rig.frame(ref world, orbit(ref scene, 35, 25, 1.7), CheckedSize, CheckedSize, drawn)
}

// Views shown in one another and composed into a display.
#test
{
    var rig = expect GoldenRig.open(checked: true)
    defer rig.close()
    let gpu   = rig.gpu
    var scene = expect Prism.Scene.load(testFixturePath("cube.glb"))
    expect rig.renderer.upload(ref scene)
    var world: Prism.RenderWorld
    world.extract(ref scene)

    let feed    = expect gpu.createTarget({width: 16, height: 16, sampled: true})
    let panel   = expect gpu.createTarget({width: CheckedSize, height: CheckedSize, sampled: true})
    let display = expect gpu.createTarget({width: CheckedSize, height: CheckedSize})
    defer
    {
        gpu.destroyTarget(display)
        gpu.destroyTarget(panel)
        gpu.destroyTarget(feed)
    }

    let texture: [1] Prism.ViewTexture = [{material: 0, slot: .BaseColor, target: feed}]
    var views:   [2] Prism.RenderView  = [
        {view: rig.renderer.createView(), camera: orbit(ref scene, 90, 60), target: feed,  settings: cpuRenderSettings()},
        {view: rig.renderer.createView(), camera: orbit(ref scene, 30, 20), target: panel, settings: cpuRenderSettings()}]
    views[1].textures = texture
    let layout: [1] Prism.ViewComposition = [{source: panel, region: {2, 2, CheckedSize - 4, CheckedSize - 4}}]
    expect rig.renderer.renderViews(ref world, views)
    expect rig.renderer.composeViews(display, layout, {0.05, 0.05, 0.1, 1})
}

// Both upscalers, which draw at half size.
#test
{
    var rig = expect GoldenRig.open(checked: true)
    defer rig.close()
    var scene = expect Prism.Scene.load(testFixturePath("cube.glb"))
    expect rig.renderer.upload(ref scene)
    var world: Prism.RenderWorld
    world.extract(ref scene)

    var settings = screenSpaceSettings()
    settings.resolution.maxScale = 0.5
    for upscaling in [Prism.Upscaling.Temporal, .Spatial]
    {
        settings.resolution.upscaling = upscaling
        rig.renderer.settings         = settings
        for _ in 3
        {
            discard expect rig.frame(ref world, orbit(ref scene, 40, 20), CheckedSize, CheckedSize)
        }
    }
}

// A skinned mesh, posed by the joint palette.
#test
{
    var rig = expect GoldenRig.open(checked: true)
    defer rig.close()
    var scene = expect Prism.Scene.load(testFixturePath("skin-eight-influences-animated.gltf"))
    discard expect rig.shoot(ref scene, CheckedSize)
}

// Virtual shadow pages, and a sun seen through a volume.
#test
{
    var settings = lightingSettings()
    settings.environmentIntensity    = 1
    settings.shadows.virtual.enabled = true
    renderChecked("duo-split.glb", settings)
    settings.shadows.virtual.enabled = false
    renderChecked("duo-split.glb", settings)
}

// Shadows traced with ray queries, and the reservoirs of the emissive surfaces.
#test
{
    var settings = everyEffect()
    settings.shadows.traced = {enabled: true, rays: 2}
    settings.emissiveLights = true
    renderChecked("duo-split.glb", settings, rayQuery: true)
    renderChecked("relay-gold.glb", settings, rayQuery: true)
}

// The depth of the panes that light goes through, drawn for the colored filters.
#test
{
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    let gpu: Prism.IDevice = device
    var renderer = expect createLightingRenderer(gpu)
    expect renderer.setEnvironment(uniformEnvironment(0.25), {cubeSize: 16, specularSize: 16, specularLowestSize: 4, specularSamples: 16, irradianceSize: 8, sheenSize: 8, sheenSamples: 8})

    var settings = lightingSettings()
    settings.environmentIntensity = 1
    for name in ["duo-amber.glb", "duo-blue.glb", "duo-split.glb"]
    {
        var scene = expect Prism.Scene.load(testFixturePath(name))
        var camera: Prism.OrbitCamera
        Swag.require(camera.fitScene(ref scene, 0))
        discard expect renderImage(gpu, ref renderer, ref scene, camera, settings, LightingSize, 2)
    }
}
