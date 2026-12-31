#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// Above the mixed full-view pixel budget, two small panes keep both colors and
// their three alpha intervals. The right end of the front card extends beyond
// the crop, and hidden ribbons exercise the same crop in the GPU tile mask.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().sampledDepth or not gpu.features().fragmentInt64Atomics or not gpu.features().r16FloatBlend
    {
        reportSkippedCase()
        return
    }

    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}, preparePipelines: false,
                                                brdfTableSize: 8, brdfTableSamples: 4})
    let settings = RenderSettings{toneMapper: .Clamp, samples: 1, exposure: {0.5}, shadows: {enabled: false},
                                  solarSky: {enabled: false}, environmentIntensity: 0, resolution: {maxPixels: 0, maxScale: 1}}
    var scene: Scene
    scene.materials.add({unlit: true, baseColor: {1, 1, 1, 1}})
    scene.materials.add({baseColor: {0.30, 1, 1, 1}, metallic: 0, roughness: 0, transmission: 1, ior: 1})
    scene.materials.add({baseColor: {1, 0.42, 0.30, 1}, metallic: 0, roughness: 0, transmission: 1, ior: 1})
    scene.materials.add({unlit: true, alphaMode: .Blend, baseColor: {0, 0.15, 0.8, 0.65}})
    addSquare(ref scene, 4, -2, 0)
    addSquare(ref scene, 0.73, -0.15, 1, Angle.fromDegrees(-38).radians, translation: {-0.29, 0, 0})
    addSquare(ref scene, 0.68, 0.17, 2, Angle.fromDegrees(39).radians, translation: {0.27, 0, 0})
    addSquare(ref scene, 0.14, 0, 3, translation: {-0.06, 0, 0})
    addSquare(ref scene, 0.62, 0.55, 3, translation: {1.21, 0.45, 0})
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)

    let visible: [2] ParticleTrailPoint = [{position: {-1.16, -0.46, 0.29}, radius: 0.045},
                                          {position: {1.40, -0.46, 0.29}, radius: 0.045}]
    let hidden: [2] ParticleTrailPoint = [{position: {-0.24, 0.05, -2.22}}, {position: {0.24, 0.05, -2.22}}]
    var trails: Array!{ParticleTrailStrip}
    trails.add({points: visible, emission: 1})
    for _ in ParticleDraws.MinPaneSegments
    {
        trails.add({points: hidden, emission: 1})
    }

    const Width  = 1440_u32
    const Height = 760_u32
    let view = renderer.createView()
    defer renderer.destroyView(view)
    var frames: [2] Pixel.Image
    for scale, index in [2_u32, 1_u32]
    {
        let target = expect gpu.createTarget({width: Width / scale, height: Height / scale})
        defer gpu.destroyTarget(target)
        var request = RenderView{view, camera: frontCamera(), target, settings, particleTrails: trails.toSlice(),
                                 background: {0, 0, 0, 1}}
        request.settings.screenSpace.enabled = false
        request.settings.tracedReflections.enabled = false
        request.settings.globalIllumination.enabled = false
        expect renderer.renderViews(ref world, [request])
        frames[index] = expect Prism.readTarget(gpu, target)
        Swag.check(livePasses(ref renderer, "rear glass") == 1)
        Swag.check(livePasses(ref renderer, "alpha resolve between panes") == 1)
        Swag.check(livePasses(ref renderer, "particle pane masks") == 1)
        if scale == 1
        {
            var bytes, textures: u64
            for resource in renderer.graph.resources where resource.name == "pane depth" or resource.name == "second pane depth"
            {
                bytes += cast(u64, resource.textureDesc.width) * resource.textureDesc.height * 4
                textures += 1
                Swag.check(resource.textureDesc.width < Width and resource.textureDesc.height < Height)
            }
            Console.printf("Mixed pane depth uses % bytes for a % by % target\n", bytes, Width, Height)
            Swag.check(textures == 2 and bytes <= TransmissionRegion.PaneDepthPixels * 4)
        }
    }

    // Tint, crossing alpha and foreground alpha outside the crop must follow the
    // same composition as the low-resolution view whose full depth fits.
    var misses = 0_u32
    for y in [145_s32, 188, 255]
    {
        for x in [325_s32, 350, 370, 390, 430, 540]
        {
            let a = frames[0].pixelColor(x, y)
            let b = frames[1].pixelColor(x * 2 + 1, y * 2 + 1)
            let error = Math.abs(cast(s32, a.r) - cast(s32, b.r)) + Math.abs(cast(s32, a.g) - cast(s32, b.g)) +
                        Math.abs(cast(s32, a.b) - cast(s32, b.b))
            misses += error > 8 ? 1 : 0
        }
    }
    Swag.check(misses <= 2, Format.toString("% mixed-pane samples differ from the full-depth control", misses))
    Swag.require(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}
