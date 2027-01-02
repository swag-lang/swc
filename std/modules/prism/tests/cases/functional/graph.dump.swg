#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// A float prints with four decimals, rounded, and never as a negative zero.
#test
{
    Swag.require(GraphDump.fixed(0) == "0.0000")
    Swag.require(GraphDump.fixed(-0.00001) == "0.0000")
    Swag.require(GraphDump.fixed(1.23456) == "1.2346")
    Swag.require(GraphDump.fixed(-2.5) == "-2.5000")
    Swag.require(GraphDump.fixed(1000.25) == "1000.2500")
    Swag.require(GraphDump.fixed(0.05) == "0.0500")
}

// The hash of a shader source is FNV-1a: fixed, and the same on every host.
#test
{
    Swag.require(GraphDump.hashOf("") == 14695981039346656037)
    Swag.require(GraphDump.hashOf("a") == 12638187200555641996)
}

// Returns the dump of the studio scene rendered with `settings`.
func studioDump(settings: RenderSettings, run: GraphRun = {})->String
{
    var scene = gridScene(3, 3)
    return expect dumpScene("studio", ref scene, settings, run)
}

// Returns the settings of the studio dumps: the cheapest, without shadows.
func studioSettings()->RenderSettings
{
    var result = graphSettings()
    result.shadows.enabled = false
    return result
}

// The same frame dumps to the same text, in one process and from one renderer to the next, with
// the effects that keep state between frames, and with the dump of every device-dependent detail.
#test
{
    var settings = RenderSettings{}
    settings.setQuality(.High)
    settings.resolution.maxPixels = 0
    let run    = GraphRun{size: 96, frames: 3, dump: {device: true, shaders: true}}
    let first  = studioDump(settings, run)
    let second = studioDump(settings, run)
    Swag.require(first.count > 1000)
    Swag.require(first == second)
}

// Each setting the renderer decides on moves the dump: a graph that ignored it would be a
// regression the goldens could not see.
#test
{
    let base = studioDump(studioSettings())
    Swag.require(not base.contains("\"shadow\""))

    var shadows = studioSettings()
    shadows.shadows.enabled = true
    let withShadows = studioDump(shadows)
    Swag.require(withShadows != base and withShadows.contains("\"shadow\""))

    var samples = studioSettings()
    samples.samples = 4
    let multisampled = studioDump(samples)
    Swag.require(multisampled != base and multisampled.contains(" s4 ") and not base.contains(" s4 "))

    var screen = studioSettings()
    screen.screenSpace.enabled = true
    let screenSpace = studioDump(screen)
    Swag.require(screenSpace != base and
                 screenSpace.contains("\"g-buffer\"") and
                 not base.contains("\"g-buffer\""))

    var lit = studioSettings()
    lit.globalIllumination.enabled = true
    let probes = studioDump(lit)
    Swag.require(probes != base and probes.contains("\"probe trace (hardware)\""))

    var fog = studioSettings()
    fog.screenSpace.enabled   = true
    fog.volumetricFog.enabled = true

    // Without a medium, neither a density nor a fog volume, the frame pays nothing for the fog.
    let clear = studioDump(fog)
    Swag.require(not clear.contains("\"volumetric fog\""))

    fog.volumetricFog.density = 0.02
    let fogged = studioDump(fog)
    Swag.require(fogged != screenSpace and
                 fogged.contains("\"volumetric fog\"") and
                 not screenSpace.contains("\"volumetric fog\""))

    var bloom = studioSettings()
    bloom.bloom.intensity = 0.04
    let glowing = studioDump(bloom)
    Swag.require(glowing != base and glowing.contains("\"bloom\"") and not base.contains("\"bloom\""))

    var metered = studioSettings()
    metered.autoExposure.enabled = true
    let exposed = studioDump(metered)
    Swag.require(exposed != base and exposed.contains("\"exposure\""))

    var clusters = studioSettings()
    clusters.gpuLightClusters = true
    let listed = studioDump(clusters)
    Swag.require(listed != base and listed.contains("\"light clusters\""))

    var culled = studioSettings()
    culled.gpuCulling = true
    let culling = studioDump(culled)
    Swag.require(culling != base and culling.contains("\"instance culling\"") and culling.contains("indirect"))

    var scaled = studioSettings()
    scaled.resolution.maxScale  = 0.5
    scaled.resolution.upscaling = .Spatial
    let upscaled = studioDump(scaled)
    Swag.require(upscaled != base and upscaled.contains("\"spatial upscale\""))

    var visible = studioSettings()
    visible.visibilityBuffer = true
    let visibility = studioDump(visible, {primitiveIds: true})
    Swag.require(visibility != base and visibility.contains("\"visibility\""))

    // A device without the features a setting needs falls back, and the dump says so.
    Swag.require(studioDump(visible) == base)

    var quality = RenderSettings{}
    quality.setQuality(.Low)
    var higher = RenderSettings{}
    higher.setQuality(.High)
    Swag.require(studioDump(quality) != studioDump(higher))
}

// The dump of the shaders moves with the source of a pipeline, which the dump without them ignores.
#test
{
    var settings = studioSettings()
    let plain    = studioDump(settings)
    let hashed   = studioDump(settings, {dump: {shaders: true}})
    Swag.require(plain != hashed and hashed.contains(", fs "))
    Swag.require(not plain.contains(", fs "))
}

// The dump holds nothing that depends on the run: no handle, no address, no timing.
#test
{
    var settings = studioSettings()
    settings.shadows.enabled = true
    let text = studioDump(settings, {dump: {device: true}})
    for letter in text
    {
        Swag.require(letter == '\n' or (letter >= 32 and letter < 127), "the dump is ASCII")
    }

    Swag.require(not text.contains("0x"))
    Swag.require(not text.contains("\r"))
}

// The current frame's recorded surfaces precede the shared lighting that reads them.
#[Swag.TestTag("visibility.graph")]
#test
{
    var device: RecordingDevice
    device.featureSet.primitiveIds = true
    device.featureSet.fragmentStores = true
    let gpu: IDevice = ref device
    var renderer = expect Renderer.create(gpu, {cook: {enabled: false}})
    renderer.settings = studioSettings()
    renderer.settings.visibilityBuffer = true
    var scene = gridScene(3, 3)
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    var camera: OrbitCamera
    discard camera.fitScene(ref scene)
    let target = expect gpu.createTarget({width: 96, height: 96})
    defer gpu.destroyTarget(target)
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    Swag.require(livePasses(ref renderer, "visibility surface") == 1)
    Swag.require(accessOf(ref renderer, "visibility surface", "visibility surface", .StorageWrite) != null)
    Swag.require(accessOf(ref renderer, "forward", "visibility surface", .StorageRead) != null)

    renderer.settings.screenSpace.enabled = true
    renderer.settings.screenSpace.occlusion.enabled = true
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    var surface = renderer.graph.passes.count
    var occlusion = renderer.graph.passes.count
    for pass, index in renderer.graph.passes where pass.live
    {
        if pass.name == "visibility surface"
        {
            surface = index
        }
        if pass.name == "ambient occlusion"
        {
            occlusion = index
        }
    }
    Swag.require(surface < occlusion and occlusion < renderer.graph.passes.count, "the visibility surface is declared before screen-space lighting")
}
