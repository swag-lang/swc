#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// The bloom chain halves from half resolution down to the wanted level count, stopping before a
// level would vanish, and its levels from one follow each other in the chain buffer.
#test
{
    var levels: Array!{BloomLevel}
    PostProcess.bloomLevels(1280, 720, 6, ref levels)
    Swag.require(levels.count == 6)
    Swag.require(levels[0].width == 640 and
                 levels[0].height == 360 and
                 levels[0].offset == PostProcess.SourceTexture)
    Swag.require(levels[5].width == 20 and levels[5].height == 11)
    Swag.require(levels[1].offset == 0 and levels[2].offset == 320 * 180)

    PostProcess.bloomLevels(8, 6, 6, ref levels)
    Swag.require(levels.count == 2 and levels[1].width == 2 and levels[1].height == 1)
}

// A uniform frame meters to the EV100 of its luminance within half a bin; the percentiles leave
// out a few very bright pixels; the limits and the compensation apply; a black frame keeps the
// current exposure; adaptation does not depend on how time is split into frames.
#test
{
    var bins:     [PostProcess.HistogramBins] u32
    var settings: AutoExposure

    // Both run the code of the shaders.
    func binOf(luminance: f32)->u32
    {
        let push = countingPush(1, 1)
        return Shading.exposureSample(ref push, [0, 0], luminance).bin
    }

    func meter(bins: [PostProcess.HistogramBins] u32, settings: AutoExposure, scale, current: f32)->f32
    {
        let push = meteringPush(settings, scale)
        var offsets: [PostProcess.HistogramBins] u32
        return Shading.meteredExposure(ref push, bins, offsets, current, 0).ev
    }

    bins[binOf(0.25)] = 1000
    Swag.require(Math.abs(meter(bins, settings, 1, 0) - (Math.log2(0.25_f32) + 3)) < 0.26)

    // The manual exposure applied before metering is removed.
    Swag.require(Math.abs(meter(bins, settings, 0.5, 0) - (Math.log2(0.5_f32) + 3)) < 0.26)

    // The middle gray is what the metered average becomes once exposed.
    settings.middleGray = 0.18
    Swag.require(Math.abs(0.25 * Exposure.fromEv100(meter(bins, settings, 1, 0)).scale - 0.18) < 0.03)
    settings.middleGray = AutoExposure{}.middleGray

    let plain = meter(bins, settings, 1, 0)
    bins[binOf(1000)] = 50
    Swag.require(Math.abs(meter(bins, settings, 1, 0) - plain) < 0.001)

    settings.compensation = 1
    Swag.require(Math.abs(meter(bins, settings, 1, 0) - (plain - 1)) < 0.001)
    settings.minEv100 = 4
    Swag.require(Math.abs(meter(bins, settings, 1, 0) - 3) < 0.001)

    var black: [PostProcess.HistogramBins] u32
    black[0] = 1000
    Swag.require(meter(black, settings, 1, 7) == 7)

    Swag.require(binOf(0) == 0 and
                 binOf(1e-30) == 1 and
                 binOf(1e30) == 63)
    let once  = PostProcess.adaptation(0.2, 3)
    let twice = PostProcess.adaptation(0.1, 3)
    Swag.require(Math.abs(once - (1 - (1 - twice) * (1 - twice))) < 0.0001)
    Swag.require(PostProcess.adaptation(1, 0) == 1)

    // A flat field can put every weighted sample in one bin.
    Swag.require(PostProcess.histogramFractionScale(640, 360) == 256)
    Swag.require(PostProcess.histogramFractionScale(1920, 1080) == 64)
    Swag.require(PostProcess.histogramFractionScale(8192, 8192) == 1)
}

// An odd frame still needs the shared source dimensions without bloom storage.
// Enabling bloom on the same frame needs exactly one copy of each level.
#test
{
    var post: PostProcess
    post.prepare(67, 55, {})
    Swag.require(post.levels.count == 1 and post.chainTexels == 0)
    post.prepare(67, 55, {intensity: 0.025, levels: 4})
    Swag.require(post.bloomOffset == 16 * 13 + 8 * 6 + 4 * 3)
    Swag.require(post.chainTexels == post.bloomOffset + 33 * 27)
}

// Shorter views move weight inward without adding a level or dispatch.
#test
{
    const Bloom = BloomSettings{intensity: 0.025, levels: 6}
    var post: PostProcess
    post.prepare(960, 540, Bloom)
    let texels = post.chainTexels
    Swag.require(post.bloomWeights[0] == 2 and post.bloomWeights.back() == 0 and post.bloomWeight == 6 and post.levels.count == Bloom.levels)
    post.prepare(960, 540, Bloom, allowSpread: false)
    Swag.require(post.bloomWeights.back() == 1 and post.chainTexels == texels)
    post.prepare(1920, 1080, Bloom)
    Swag.require(post.bloomWeights.back() == 1 and post.levels.count == Bloom.levels)

    // Lobes weigh the levels by their radius, and ask for as many as the widest one needs.
    let lobes = [BloomLobe{0.001, 3}, BloomLobe{0.1, 1}]
    post.prepare(1920, 1080, {intensity: 0.1, lobes: lobes})
    var total: f32
    for weight in post.bloomWeights
    {
        total += weight
    }

    Swag.require(post.levels.count == 8 and post.bloomWeight == 1 and Math.abs(total - 1) < 1e-5)
    Swag.require(post.bloomWeights[0] == 0.75 and post.bloomWeights[6] > post.bloomWeights[7] and post.bloomWeights[3] == 0)
}

// Odd 8K output keeps the full half-size source. Only its final level needs a separate binding.
#test
{
    var post: PostProcess
    let bloom = BloomSettings{intensity: 0.025, levels: 6}
    var limits = DeviceFeatures{maxStorageBufferBytes: 128 * 1024 * 1024, maxDispatchGroups: [480, 270, 1]}
    post.prepare(7681, 4321, bloom, limits: ref limits)
    Swag.require(post.levels[0].width == 3840 and post.levels[0].height == 2160)
    let finalBytes = 3840_u64 * 2160 * #sizeof(Vector4)
    let chainBytes = post.chainTexels * #sizeof(Vector4)
    Swag.require(post.splitBloom and post.bloomOffset == 0 and post.levels.count >= 6)
    Swag.require(finalBytes <= limits.maxStorageBufferBytes and chainBytes <= limits.maxStorageBufferBytes)
    Swag.require(finalBytes + chainBytes > limits.maxStorageBufferBytes)

    limits.maxStorageBufferBytes = finalBytes - 1
    post.prepare(7681, 4321, bloom, limits: ref limits)
    Swag.require(post.levels.count == 6 and post.chainTexels > 0 and not post.splitBloom,
                 "the quarter-size chain still fits when the final half-size level cannot be bound")
    Swag.require(post.bloomOffset == 0 and post.chainTexels * #sizeof(Vector4) <= limits.maxStorageBufferBytes)

    limits.maxStorageBufferBytes = 128 * 1024 * 1024
    limits.maxDispatchGroups[0] = 240
    limits.maxDispatchGroups[1] = 135
    post.prepare(7681, 4321, bloom, limits: ref limits)
    Swag.require(post.levels.count == 6 and post.bloomOffset == 0 and not post.splitBloom)

    // With only two levels requested, the first downsample is also the final output.
    post.prepare(7681, 4321, {intensity: 0.025, levels: 2}, limits: ref limits)
    Swag.require(post.levels.count == 2 and post.chainTexels == 1920_u64 * 1080)

    limits.maxStorageBufferBytes = 1920_u64 * 1080 * #sizeof(Vector4)
    post.prepare(7681, 4321, bloom, limits: ref limits)
    Swag.require(post.levels.count == 2 and post.chainTexels == 1920_u64 * 1080,
                 "drop smaller levels when their storage would exceed the quarter-size binding")

    limits.maxStorageBufferBytes = 128 * 1024 * 1024
    limits.maxDispatchGroups[0] -= 1
    post.prepare(7681, 4321, bloom, limits: ref limits)
    Swag.require(post.levels.count == 1 and post.chainTexels == 0 and not post.splitBloom)

    limits.maxDispatchGroups[0] = 480
    limits.maxDispatchGroups[1] = 270
    post.prepare(7681, 4321, {intensity: 0.025, levels: 1}, limits: ref limits)
    Swag.require(post.levels.count == 1 and post.chainTexels == 0 and not post.splitBloom)
}

// An unused pipeline may be unavailable even though the requested effect can draw.
#test
{
    for bloom in [true, false]
    {
        var device: RecordingDevice
        let gpu: IDevice = ref device
        var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
        var scene = screenCube()
        expect renderer.upload(ref scene)
        renderer.settings.bloom.intensity = bloom ? 0.04 : 0
        renderer.settings.bloom.levels = 4
        renderer.settings.autoExposure.enabled = not bloom
        renderer.settings.autoExposure.localStrength = 0
        device.refusedCompute = bloom ? "exposure.local.comp" : "bloom.comp"

        var world: RenderWorld
        world.extract(ref scene)
        var camera: OrbitCamera
        camera.fit(scene.bounds())
        let target = expect gpu.createTarget({width: 32, height: 24})
        defer gpu.destroyTarget(target)
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})

        Swag.require(livePasses(ref renderer, "post source") == (bloom ? 1 : 0))
        Swag.require(livePasses(ref renderer, "bloom") == (bloom ? 1 : 0))
        Swag.require(livePasses(ref renderer, "exposure") == (bloom ? 0 : 1))
        Swag.require(not renderer.post.localPipeline.isValid())
        Swag.require(renderer.post.histogram.isValid() == not bloom)
    }
}

// A metered exposure restarts after frames without any post-processing.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    if not PostProcess.isSupported(gpu)
    {
        reportSkippedCase()
        return
    }

    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    var scene    = screenCube()
    expect renderer.upload(ref scene)
    renderer.settings.autoExposure.enabled = true
    renderer.settings.bloom.intensity      = 0
    var world: RenderWorld
    world.extract(ref scene)
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    let target = expect gpu.createTarget({width: 32, height: 24})
    defer gpu.destroyTarget(target)
    for _ in 3
    {
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    }

    Swag.require(renderer.post.meteredFrames != 0)
    renderer.settings.autoExposure.enabled = false
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    Swag.require(renderer.post.meteredFrames == 0)
}
