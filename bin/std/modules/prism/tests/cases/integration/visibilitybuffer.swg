#global private

using Core, Core.Math

// How far a visibility-buffer frame may stray from the forward frame of the same scene, in sRGB
// codes of the largest channel.
struct VisibilityTolerance
{
    mean:         f64     // Mean over the covered pixels.
    largest:      s32     // Largest of one pixel.
    outlierCodes: s32     // Difference beyond which a pixel is an outlier.
    outlierShare: f64     // Share of the covered pixels that may be outliers.
}

// The resolve shades the same surfaces with the same material functions. Without a normal map
// it matches the forward pass on lavapipe exactly; the bounds leave room for another device.
const ExactTolerance: VisibilityTolerance = {0.25, 4, 2, 0.005}

// A normal map makes the shading depend on the level of detail of the lookup, which the resolve
// takes from analytic per-pixel gradients where the forward pass takes them from its pixel quad,
// and on the variation of the mapped normal that widens the specular lobe, which the resolve
// measures with one more lookup. At 160 by 120 on lavapipe the normal-mapped sample measured a
// mean of 1.3 codes, a largest difference of 31 codes on the rims of its bumps, and 1.3 percent
// of its pixels beyond 8 codes.
const NormalMappedTolerance: VisibilityTolerance = {2.0, 48, 8, 0.02}

// The comparison of a visibility-buffer frame with the forward frame of the same view.
struct VisibilityComparison
{
    covered:     u32           // Pixels that differ from the background in either frame.
    mean:        f64           // Mean of the largest channel difference over them.
    largest:     s32           // Largest channel difference.
    differences: [256] u32     // Covered pixels per largest channel difference.
    gpuCulled:   bool          // Whether the forward frame culled its opaque instances on the GPU.
}

// Returns the largest channel difference of two colors.
func largestChannelDistance(a, b: Pixel.Color)->s32
{
    let red   = Math.abs(cast(s32, a.r) - b.r)
    let green = Math.abs(cast(s32, a.g) - b.g)
    let blue  = Math.abs(cast(s32, a.b) - b.b)
    return Math.max(red, Math.max(green, blue))
}

// Draws `scene` with `renderer` forward, then through the visibility buffer, and compares them.
// Saves both frames in the temporary directory as `prism-visibility-<name>-<path>.png`.
func compareVisibility(gpu: Prism.IDevice, renderer: *Prism.Renderer, scene: *Prism.Scene, camera: Prism.OrbitCamera, name: string)->VisibilityComparison
{
    const Width  = 160
    const Height = 120
    let background = Vector4{0.025, 0.025, 0.03, 1}

    expect renderer.upload(scene)
    var world: Prism.RenderWorld
    world.extract(scene)
    let target = expect gpu.createTarget({width: Width, height: Height})
    defer gpu.destroyTarget(target)

    func draw(gpu: Prism.IDevice, renderer: *Prism.Renderer, world: *Prism.RenderWorld, camera: Prism.OrbitCamera, target: Prism.TargetHandle, background: Vector4, visibility: bool, path: string)->Pixel.Image
    {
        renderer.settings.visibilityBuffer = visibility
        expect renderer.render(world, camera, target, background)
        let result = expect gpu.readTarget(target)
        let output = Path.combine(Env.getSpecialDirectory(.Temp), path)
        expect result.save(output.toString())
        return result
    }

    var result: #returntype
    let forward = draw(gpu, renderer, ref world, camera, target, background, false, Format.toString("prism-visibility-%-forward.png", name))
    Swag.require(livePasses(renderer, "visibility") == 0)
    result.gpuCulled = livePasses(renderer, "instance culling") == 1
    let resolved = draw(gpu, renderer, ref world, camera, target, background, true, Format.toString("prism-visibility-%-resolved.png", name))

    // The visibility buffer replaces the depth prepass and feeds the forward pass.
    Swag.require(livePasses(renderer, "visibility") == 1)
    Swag.require(livePasses(renderer, "depth prepass") == 0)
    Swag.require(livePasses(renderer, "instance culling") == (result.gpuCulled ? 1 : 0))
    Swag.require(livePasses(renderer, "depth copy") == 1)
    Swag.require(accessOf(renderer, "forward", "visibility buffer", .Sampled) != null)

    var total = 0_u64
    let clear = forward.pixelColor(0, 0)
    for y in Height
    {
        for x in Width
        {
            let a = forward.pixelColor(x, y)
            let b = resolved.pixelColor(x, y)
            if a.argb == clear.argb and b.argb == clear.argb
            {
                continue
            }

            let distance = largestChannelDistance(a, b)
            result.covered += 1
            total += cast(u64, distance)
            result.largest = Math.max(result.largest, distance)
            result.differences[distance] += 1
        }
    }

    result.mean = result.covered ? cast(f64, total) / result.covered : 0
    return result
}

// Requires a comparison within `tolerance`, over a view that shows the scene.
func requireVisibilityMatches(comparison: VisibilityComparison, minimumCovered: u32, tolerance: VisibilityTolerance)
{
    var outliers = 0_u32
    for distance in tolerance.outlierCodes + 1 until 256
    {
        outliers += comparison.differences[distance]
    }

    Console.printf("visibility comparison: % covered, mean %, largest %, % beyond % codes\n",
                   comparison.covered,
                   comparison.mean,
                   comparison.largest,
                   outliers,
                   tolerance.outlierCodes)
    Swag.require(comparison.covered >= minimumCovered)
    Swag.require(comparison.mean <= tolerance.mean)
    Swag.require(comparison.largest <= tolerance.largest)
    Swag.require(cast(f64, outliers) <= tolerance.outlierShare * comparison.covered)
}

// Returns a renderer of one sample per pixel without the screen-space passes, whose G-buffer
// would add a second geometry pass to the frame.
func visibilityRenderer(gpu: Prism.IDevice)->Prism.Renderer
{
    var result = studioRenderer(gpu)
    result.settings.samples = 1
    return result
}

// Generated local scenes exercise cube shading, alpha masks, and blended surfaces through the
// visibility buffer.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    Swag.require(gpu.features().primitiveIds)

    let fixtures:   [3] string = ["cube.glb", "materialmaps.gltf", "transparency-mask.glb"]
    let names:      [3] string = ["cube", "materialmaps", "mask"]
    let tolerances: [3] VisibilityTolerance = [ExactTolerance, NormalMappedTolerance, ExactTolerance]
    for fixture, index in fixtures
    {
        var renderer = visibilityRenderer(gpu)
        var scene    = expect Prism.Scene.load(testFixturePath(fixture))
        var camera: Prism.OrbitCamera
        camera.yaw   = Angle.fromDegrees(25)
        camera.pitch = Angle.fromDegrees(-20)
        camera.fit(scene.bounds())
        let comparison = compareVisibility(gpu, ref renderer, ref scene, camera, names[index])
        requireVisibilityMatches(comparison, 2000, tolerances[index])
    }
}

// A skinned figure keeps its forward shading, tested against the depth of the visibility buffer.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device

    var renderer = visibilityRenderer(gpu)
    var scene    = expect Prism.Scene.load(testFixturePath("skin-eight-influences-animated.gltf"))
    var camera: Prism.OrbitCamera
    camera.fit(scene.bounds())
    let comparison = compareVisibility(gpu, ref renderer, ref scene, camera, "generated-skin")
    requireVisibilityMatches(comparison, 500, ExactTolerance)
}

// A frame through the visibility buffer that culls on the GPU draws the culled buckets into the
// buffer, which names their instances past the CPU draws, and resolves them there: it looks the
// same as the forward frame that culls on the GPU.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    Swag.require(gpu.features().compute and gpu.features().indirect)

    var renderer = visibilityRenderer(gpu)
    renderer.settings.gpuCulling = true
    var scene = expect Prism.Scene.load(testFixturePath("cube.glb"))
    var camera: Prism.OrbitCamera
    camera.yaw   = Angle.fromDegrees(25)
    camera.pitch = Angle.fromDegrees(-20)
    camera.fit(scene.bounds())
    let comparison = compareVisibility(gpu, ref renderer, ref scene, camera, "gpu-culling")
    Swag.require(comparison.gpuCulled)
    Swag.require(renderer.gpuCulling.buckets.count > 0)
    for bucket in renderer.gpuCulling.buckets
    {
        Swag.require(bucket.resolve != Prism.PipelineCache.Missing)
    }

    requireVisibilityMatches(comparison, 2000, ExactTolerance)
}

// An alpha-masked surface rasterized in compute, which tests its material's alpha at each pixel
// center, resolves through the visibility buffer as the forward pass shades it, with the same
// bounds as through the hardware visibility pass.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    let features = gpu.features()
    Swag.require(features.primitiveIds and
                 features.fragmentInt64Atomics and
                 features.compute and
                 features.indirect)

    var renderer = visibilityRenderer(gpu)
    renderer.settings.softwareRaster      = true
    renderer.visibilityRaster.smallPixels = 1 << 20
    expect renderer.visibilityRaster.setCounting(gpu, true)
    var scene = expect Prism.Scene.load(testFixturePath("transparency-mask.glb"))
    var camera: Prism.OrbitCamera
    camera.yaw   = Angle.fromDegrees(25)
    camera.pitch = Angle.fromDegrees(-20)
    camera.fit(scene.bounds())
    let comparison = compareVisibility(gpu, ref renderer, ref scene, camera, "mask-software")
    let counters   = expect renderer.visibilityRaster.readCounters(gpu)
    Console.printf("visibility mask in compute: % chunks, % triangles and % pixels in compute, % triangles in the masked tail\n",
                   counters.masked.computeClusters,
                   counters.masked.computeTriangles,
                   counters.masked.computePixels,
                   counters.masked.clippedTriangles + counters.masked.clusterTriangles + counters.masked.wideTriangles)
    Swag.require(livePasses(ref renderer, "visibility raster") == 1)
    Swag.require(counters.masked.computeClusters > 0 and counters.masked.computePixels > 0)
    requireVisibilityMatches(comparison, 2000, ExactTolerance)
}
