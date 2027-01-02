#global private

using Core, Core.Math, Gpu.Vulkan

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

// The forward pass interpolates a triangle that crosses the eye plane from the vertices its
// clipper creates, the resolve from the original ones: on lavapipe 20 of 12,100 pixels differ by
// 3 to 5 codes.
const ClippedTolerance: VisibilityTolerance = {0.25, 8, 2, 0.005}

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
    // Neither side is a multiple of a tile: the last ones pass the edges, by more and by less than their center.
    const Width  = 163
    const Height = 117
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
        let result = expect Prism.readTarget(gpu, target)
        let output = testCapturePath(path)
        expect result.save(output.toString())
        return result
    }

    var result: #returntype
    let forward = draw(gpu, renderer, ref world, camera, target, background, false, Format.toString("prism-visibility-%-forward.png", name))
    Swag.require(livePasses(renderer, "visibility") == 0)
    result.gpuCulled = livePasses(renderer, "instance culling") == 1
    let resolved = draw(gpu, renderer, ref world, camera, target, background, true, Format.toString("prism-visibility-%-resolved.png", name))

    // The visibility buffer replaces the depth prepass and feeds the forward pass.
    if renderer.visibilityInGBuffer
    {
        Swag.require(livePasses(renderer, "g-buffer") == 1)
        Swag.require(livePasses(renderer, "visibility") == 0)
        Swag.require(livePasses(renderer, "visibility raster") == 0)
        Swag.require(livePasses(renderer, "visibility merge") == 0)
        Swag.require(accessOf(renderer, "visibility classify", "g-buffer", .Sampled) != null)
    }
    else
    {
        Swag.require(livePasses(renderer, "visibility") == 1)
        Swag.require(accessOf(renderer, "forward", "visibility buffer", .Sampled) != null)
    }

    Swag.require(livePasses(renderer, "depth prepass") == 0)
    Swag.require(livePasses(renderer, "instance culling") == (result.gpuCulled ? 1 : 0))
    Swag.require(livePasses(renderer, "depth copy") == 1)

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

// Returns a renderer of one sample per pixel without the screen-space passes.
func visibilityRenderer(gpu: Prism.IDevice)->Prism.Renderer
{
    var result = studioRenderer(gpu)
    result.settings.samples = 1
    return result
}

// Generated local scenes exercise cube shading, alpha masks, and blended surfaces through the
// visibility buffer.
#[Swag.TestTag("integration.renderer.vulkan.long")]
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

// A late visibility pipeline must preserve the already drawable forward frame, including its
// depth. Withhold capture and then resolve, with both standalone and G-buffer capture.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    if not gpu.features().primitiveIds
    {
        reportSkippedCase()
        return
    }

    let scene = expect Prism.Scene.load(testFixturePath("cube.glb"))
    var world: Prism.RenderWorld
    world.extract(ref scene)
    var camera: Prism.OrbitCamera
    camera.fit(scene.bounds())
    let target = expect gpu.createTarget({width: 96, height: 64})
    defer gpu.destroyTarget(target)
    let clear = Vector4{0, 0, 1, 1}

    for screenSpace in [false, true]
    {
        if screenSpace and (gpu.features().maxColorImages < 4 or not Prism.ScreenSpaceLighting.supports(gpu.features()))
        {
            reportSkippedCase()
            continue
        }

        for onGpu in [false, true]
        {
            if onGpu and not Prism.Renderer.supportsInstanceCulling(gpu.features())
            {
                reportSkippedCase()
                continue
            }

            var renderer = expect Prism.Renderer.create(gpu, {quality: .Reference, deferMaterialPipelines: true})
            renderer.settings.samples                         = 1
            renderer.settings.screenSpace.enabled             = screenSpace
            renderer.settings.screenSpace.occlusion.enabled   = false
            renderer.settings.screenSpace.reflections.enabled = false
            renderer.settings.screenSpace.diffuse.enabled     = false
            renderer.settings.gpuCulling                      = onGpu
            renderer.settings.gpuOcclusion                    = false
            renderer.settings.visibilityBuffer                = false
            expect renderer.upload(ref scene)
            for _ in 4
            {
                device.waitForShaderCooks()
                device.publishCompletedPipelines()
                expect renderer.render(ref world, camera, target, clear)
            }

            let forward = expect Prism.readTarget(gpu, target)
            Swag.require(forward.pixelColor(48, 32).argb != forward.pixelColor(0, 0).argb)
            Swag.require((livePasses(ref renderer, "instance culling") == 1) == onGpu)

            renderer.visibilityInGBuffer = screenSpace
            let capture = expect renderer.pipelineFor(ref renderer.primitives[0], .Visibility, false, false)
            device.waitForShaderCooks()
            device.publishCompletedPipelines()
            let handle = renderer.pipelines.handle(capture)
            renderer.settings.visibilityBuffer = true
            scope
            {
                Swag.require(expect renderer.materialPipelineReady(capture, ref renderer.pipelines))
                let layout = expect Gpu.Diagnostics.withholdPipelineLayout(device, handle)
                defer expect Gpu.Diagnostics.restorePipelineLayout(device, handle, layout)

                let before = device.stats()
                expect renderer.render(ref world, camera, target, clear)
                let pending = expect Prism.readTarget(gpu, target)
                Swag.require(pending.pixels.toSlice() == forward.pixels.toSlice(), "pending visibility changed forward coverage or shading")
                Swag.require(not renderer.visibilityFrame)
                Swag.require(livePasses(ref renderer, screenSpace ? "depth copy" : "depth prepass") == 1)
                let after = device.stats()
                Swag.require(after.blockingCompiles == before.blockingCompiles and after.awaitedPipelines == before.awaitedPipelines)
            }

            device.waitForShaderCooks()
            device.publishCompletedPipelines()
            expect renderer.render(ref world, camera, target, clear)
            let captured = expect Prism.readTarget(gpu, target)
            Swag.require(renderer.visibilityFrame and renderer.visibilityInGBuffer == screenSpace)
            Swag.require(captured.pixelColor(48, 32).argb != captured.pixelColor(0, 0).argb)

            // A capture that is missing later no longer takes the whole view back to the forward shading.
            scope
            {
                let layout = expect Gpu.Diagnostics.withholdPipelineLayout(device, handle)
                defer expect Gpu.Diagnostics.restorePipelineLayout(device, handle, layout)
                expect renderer.render(ref world, camera, target, clear)
                Swag.require(renderer.visibilityFrame and renderer.visibilityInGBuffer == screenSpace)
            }

            var resolve = PipelineCache.Missing
            for _ in 6
            {
                device.waitForShaderCooks()
                device.publishCompletedPipelines()
                expect renderer.render(ref world, camera, target, clear)
                if onGpu
                {
                    for bucket in renderer.viewState.gpuCulling.buckets where bucket.resolve != PipelineCache.Missing
                    {
                        resolve = bucket.resolve
                        break
                    }
                }
                else
                {
                    for draw in renderer.drawPipelines where draw.resolve != PipelineCache.Missing
                    {
                        resolve = draw.resolve
                        break
                    }
                }

                if resolve != PipelineCache.Missing
                {
                    break
                }
            }

            Swag.require(resolve != PipelineCache.Missing and renderer.visibilityFrame, "no ready visibility resolve")
            let resolveHandle = renderer.pipelines.handle(resolve)
            let layout = expect Gpu.Diagnostics.withholdPipelineLayout(device, resolveHandle)
            defer expect Gpu.Diagnostics.restorePipelineLayout(device, resolveHandle, layout)
            let before = device.stats()
            expect renderer.render(ref world, camera, target, clear)
            let pending = expect Prism.readTarget(gpu, target)
            let after = device.stats()
            Swag.require(renderer.visibilityFrame and livePasses(ref renderer, "forward") == 1)
            Swag.require(after.blockingCompiles == before.blockingCompiles and after.awaitedPipelines == before.awaitedPipelines)
            Swag.require(after.validationMessages == before.validationMessages)
            Swag.require(pending.pixels.toSlice() == forward.pixels.toSlice(), "pending resolve changed forward coverage or shading")
        }
    }
}

// A storage range can hold the decoded pixels of a view while its software tail needs more.
// A larger view exceeds the range even for the hardware resolve. Both still draw every surface.
#[Swag.TestTag("integration.renderer.vulkan.long")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let features     = gpu.features()
    if not features.primitiveIds or not features.fragmentInt64Atomics or not features.indirect
    {
        return
    }

    var files = documentFiles()
    let path  = writeWavesDocument(ref files, 128, 0.025)
    let scene = expect Scene.load(path.toString())
    var world: RenderWorld
    world.extract(ref scene)
    let camera = OrbitCamera{target: {0, 0, 0}, distance: 1.5, sceneRadius: 2, pitch: Angle.fromDegrees(75)}

    let small = expect gpu.createTarget({width: 96, height: 64})
    defer gpu.destroyTarget(small)
    let large = expect gpu.createTarget({width: 144, height: 64})
    defer gpu.destroyTarget(large)
    var renderer = visibilityRenderer(gpu)
    renderer.settings.gpuCulling       = false
    renderer.settings.visibilityBuffer = true
    expect renderer.upload(ref scene)
    let clear = Vector4{0.025, 0.025, 0.03, 1}

    expect renderer.render(ref world, camera, small, clear)
    let hardware = expect Prism.readTarget(gpu, small)
    renderer.settings.softwareRaster = true
    expect renderer.render(ref world, camera, small, clear)
    Swag.require(livePasses(ref renderer, "visibility raster") == 1, "the wave mesh must be eligible for software rasterization")

    const Limit = 96_u64 * 64 * VisibilityTiles.DecodedBytes
    Swag.require(VisibilityTiles.layout(96, 64, 256, 256, Limit).bytes != 0)
    Swag.require(VisibilityTiles.layout(96, 64, 257, 256, Limit).bytes == 0)
    Gpu.Diagnostics.setStorageBufferLimit(device, Limit)
    expect renderer.render(ref world, camera, small, clear)
    let bounded = expect Prism.readTarget(gpu, small)
    Swag.require(livePasses(ref renderer, "visibility raster") == 0 and livePasses(ref renderer, "visibility classify") == 1)
    Swag.require(bounded.pixels.toSlice() == hardware.pixels.toSlice(), "the oversized software tail changed coverage")

    renderer.settings.visibilityBuffer = false
    expect renderer.render(ref world, camera, large, clear)
    let forward = expect Prism.readTarget(gpu, large)
    Swag.require(forward.pixelColor(72, 32).argb != forward.pixelColor(0, 0).argb, "the forward reference is empty")
    renderer.settings.visibilityBuffer = true
    expect renderer.render(ref world, camera, large, clear)
    let resized = expect Prism.readTarget(gpu, large)
    Swag.require(livePasses(ref renderer, "visibility") == 0 and livePasses(ref renderer, "visibility classify") == 0)
    Swag.require(resized.pixels.toSlice() == forward.pixels.toSlice(), "the oversized decoded pixels changed forward coverage")

    expect renderer.render(ref world, camera, small, clear)
    Swag.require(livePasses(ref renderer, "visibility classify") == 1, "the smaller view must use visibility again")
    Swag.require(device.stats().validationMessages == 0)
}

// Shader errors preserve an available forward or neutral draw. Device failures still propagate.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice({validation: true, shaderFallbacks: true})
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    var renderer = expect Prism.Renderer.create(gpu, {quality: .Reference, deferMaterialPipelines: true})
    renderer.settings.gpuCulling       = false
    renderer.settings.samples          = 1
    renderer.settings.visibilityBuffer = true
    var scene = expect Prism.Scene.load(testFixturePath("cube.glb"))
    expect renderer.upload(ref scene)
    var world: Prism.RenderWorld
    world.extract(ref scene)
    var camera: Prism.OrbitCamera
    camera.fit(scene.bounds())
    let target = expect gpu.createTarget({width: 96, height: 64})
    defer gpu.destroyTarget(target)
    let clear = Vector4{0, 0, 1, 1}
    for _ in 3
    {
        expect renderer.render(ref world, camera, target, clear)
        if not renderer.frameSlots[renderer.frameSlot].pipelines.isEmpty() and renderer.frameSlots[renderer.frameSlot].pipelines[0].resolve != Prism.PipelineCache.Missing
        {
            break
        }

        device.waitForShaderCooks()
        device.publishCompletedPipelines()
    }

    Swag.require(not renderer.frameSlots[renderer.frameSlot].pipelines.isEmpty())
    let resolve = renderer.frameSlots[renderer.frameSlot].pipelines[0].resolve
    Swag.require(resolve != Prism.PipelineCache.Missing)
    let handle   = renderer.pipelines.handle(resolve)
    catch { fail Errors.BadParameterError{"injected resolve cook failure"} } as failure
    {
        expect Gpu.Diagnostics.setCookFailure(device, handle, failure, stageError: true)
    }

    Swag.require(not (expect renderer.materialPipelineReady(resolve, ref renderer.pipelines, optional: true)))
    camera.yaw = Angle.fromDegrees(5)
    expect renderer.render(ref world, camera, target, clear)
    let image = expect Prism.readTarget(gpu, target)
    Swag.require(not renderer.frameSlots[renderer.frameSlot].pipelines.isEmpty())
    Swag.require(renderer.frameSlots[renderer.frameSlot].pipelines[0].resolve == Prism.PipelineCache.Missing)
    Swag.require(image.pixelColor(48, 32).r != image.pixelColor(0, 0).r)
    Swag.require(expect Gpu.Diagnostics.hasCookFailure(device, handle))
    expect Gpu.Diagnostics.setCookStageError(device, handle, false)

    for result in [Gpu.Vulkan.VkResult.VK_ERROR_OUT_OF_HOST_MEMORY, .VK_ERROR_OUT_OF_DEVICE_MEMORY]
    {
        catch Gpu.Vulkan.check(result, "injected resolve allocation") as failure
        {
            expect Gpu.Diagnostics.setCookFailure(device, handle, failure)
        }

        expect renderer.render(ref world, camera, target, clear)
        let forward = expect Prism.readTarget(gpu, target)
        Swag.require(renderer.frameSlots[renderer.frameSlot].pipelines[0].resolve == Prism.PipelineCache.Missing)
        Swag.require(forward.pixels.toSlice() == image.pixels.toSlice(), "memory refusal changed forward coverage")
    }

    expect Gpu.Diagnostics.setCookFailure(device, handle, null)
    expect renderer.render(ref world, camera, target, clear)
    Swag.require(renderer.frameSlots[renderer.frameSlot].pipelines[0].resolve == resolve)

    renderer.settings.visibilityBuffer = false
    expect renderer.render(ref world, camera, target, clear)
    device.waitForShaderCooks()
    device.publishCompletedPipelines()
    expect renderer.render(ref world, camera, target, clear)
    let shading  = renderer.frameSlots[renderer.frameSlot].pipelines[0].shading
    let material = renderer.pipelines.handle(shading)
    catch { fail Errors.BadParameterError{"injected material cook failure"} } as failure
    {
        expect Gpu.Diagnostics.setCookFailure(device, material, failure, stageError: true)
    }

    camera.yaw = Angle.fromDegrees(15)
    expect renderer.render(ref world, camera, target, clear)
    let neutral = expect Prism.readTarget(gpu, target)
    Swag.require(renderer.frameSlots[renderer.frameSlot].pipelines[0].shading != shading)
    Swag.require(neutral.pixelColor(48, 32).r != neutral.pixelColor(0, 0).r)
    requireError(try device.materialPipelineReady(material))
    catch Gpu.Vulkan.check(.VK_ERROR_DEVICE_LOST, "injected device loss") as failure
    {
        expect Gpu.Diagnostics.setCookFailure(device, material, failure)
    }

    var fatal: Swag.Error
    discard catch device.materialPipelineReady(material, optional: true) into fatal
    if fatal.value() is Gpu.Vulkan.ResultError as native
    {
        Swag.require(native.result == .VK_ERROR_DEVICE_LOST)
    }
    else
    {
        Swag.require(false, "device loss did not propagate as a Vulkan error")
    }
}

// Joint capture preserves cutout coverage and normal-mapped shading.
#[Swag.TestTag("integration.renderer.vulkan.long")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    var renderer = visibilityRenderer(gpu)
    renderer.settings.screenSpace.enabled = true
    renderer.settings.gpuCulling = true
    var scene = expect Prism.Scene.load(testFixturePath("transparency-mask.glb"))
    var camera: Prism.OrbitCamera
    camera.yaw   = Angle.fromDegrees(25)
    camera.pitch = Angle.fromDegrees(-20)
    camera.fit(scene.bounds())
    let comparison = compareVisibility(gpu, ref renderer, ref scene, camera, "joint-mask")
    Swag.require(renderer.visibilityInGBuffer == (gpu.features().maxColorImages >= 4))
    requireVisibilityMatches(comparison, 2000, ExactTolerance)

    scene = expect Prism.Scene.load(testFixturePath("materialmaps.gltf"))
    camera.fit(scene.bounds())
    let normalMapped = compareVisibility(gpu, ref renderer, ref scene, camera, "joint-materialmaps")
    requireVisibilityMatches(normalMapped, 2000, NormalMappedTolerance)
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
    if not features.primitiveIds or not features.fragmentInt64Atomics or not features.compute or not features.indirect
    {
        Console.printf("visibility mask in compute unavailable: primitiveIds=% fragmentInt64Atomics=% compute=% indirect=%\n",
                       features.primitiveIds, features.fragmentInt64Atomics, features.compute, features.indirect)
        return
    }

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

// Returns a renderer of the uploaded `scene` that streams its meshes from the packs it cooks into
// `directory` within one pixel of error, without crossfades, the screen-space passes or shadows,
// through the visibility buffer when `visibility` is set, with its small triangles rasterized in
// compute when `software` is set.
func levelRenderer(gpu: Prism.IDevice, scene: *const Prism.Scene, directory: string, visibility, software: bool)->Prism.Renderer
{
    var result = expect Prism.Renderer.create(gpu, {quality: .Reference, cook: {directory: directory, racyWindow: 0}})
    result.settings.toneMapper       = .Clamp
    result.settings.solarSky.enabled = false
    result.settings.shadows.enabled  = false
    result.settings.samples          = 1
    result.settings.visibilityBuffer = visibility
    result.settings.softwareRaster   = software
    expect result.upload(scene)
    result.setMeshLevelError(1)
    result.setMeshLevelFade(0)
    return result
}

// Keep the classic fallback after a cluster becomes unavailable.
func holdClassicLevels(renderer: *Prism.Renderer)
{
    renderer.finishFrames()
    let stream = unwrap renderer.meshStreaming
    let index = stream.byPrimitive[0]
    renderer.retireMeshClusters(stream, index)
    stream.meshes[index].clustersFailed = true
}

// Only a drawn classic level covers the subject of this test.
func drawsClassicLevel(renderer: *Prism.Renderer)->bool
{
    for state in renderer.recordedDraws.pipelines where state.level != NoLevel and not renderer.meshLevels[state.level].packed
    {
        return true
    }
    return false
}

// The CPU's draws of the classic levels of detail of a streamed primitive enter the visibility
// buffer and the resolve shades them (std.prism.098), from storage entries that follow the
// buffers of each level and the first index of the level in their records: over a grid of
// instances seen from afar, every draw of a classic level is resolved, and with the small
// triangles rasterized in compute, the compute pass takes them too. The pixels left to the
// forward pass are those of the packed cluster pages of the CPU's cut. The frames match the
// forward frame.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    let features = gpu.features()
    Swag.require(features.primitiveIds)

    let target = expect gpu.createTarget({width: 96, height: 96})
    defer gpu.destroyTarget(target)
    var files     = documentFiles()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path  = writeWavesDocument(ref files, 144, 0.025)
    var scene = expect Prism.Scene.load(path.toString(), {deferMeshBuffers: true})
    var world: Prism.RenderWorld
    world.extract(ref scene)
    for row in 12
    {
        for column in 12
        {
            let x = cast(f32, column) * 3 - 16.5
            let z = cast(f32, row) * 3 - 16.5
            discard world.add(0, Matrix4x4.createTranslation({x, 0, z}))
        }
    }

    let camera  = Prism.OrbitCamera{target: {0, 0, 0}, distance: 24, sceneRadius: 60, pitch: Angle.fromDegrees(35)}
    let drawn   = func(renderer: *Prism.Renderer)->bool => renderer.meshStreamingStats().drawnRegions > 0 or drawsClassicLevel(renderer)
    var forward = levelRenderer(gpu, ref scene, directory.toString(), false, false)
    drawMeshesUntil(ref forward, ref world, camera, target, drawn)
    holdClassicLevels(ref forward)
    drawMeshesUntil(ref forward, ref world, camera, target, ref drawsClassicLevel)
    let expected = expect Prism.readTarget(gpu, target)
    for software in [false, true]
    {
        if software and (not features.fragmentInt64Atomics or not features.compute or not features.indirect)
        {
            continue
        }

        var renderer = levelRenderer(gpu, ref scene, directory.toString(), true, software)
        expect renderer.visibilityTiles.setCounting(gpu, true)
        drawMeshesUntil(ref renderer, ref world, camera, target, drawn)
        holdClassicLevels(ref renderer)
        drawMeshesUntil(ref renderer, ref world, camera, target, ref drawsClassicLevel)
        let image  = expect Prism.readTarget(gpu, target)
        let pixels = expect renderer.visibilityTiles.readCounters(gpu)

        // The draws of a classic level, and those the compute pass rasterizes.
        var levels, computed = 0_u32
        for state in renderer.recordedDraws.pipelines where state.level != NoLevel and not renderer.meshLevels[state.level].packed
        {
            levels   += 1
            computed += state.software ? 1 : 0
            Swag.require(state.resolve != Prism.PipelineCache.Missing, "a draw of a classic level keeps its forward shading")
        }

        var different = 0_u32
        for y in image.height
        {
            for x in image.width
            {
                different += largestChannelDistance(image.pixelColor(x, y), expected.pixelColor(x, y)) ? 1 : 0
            }
        }

        Console.printf("classic levels through the visibility buffer%: % draws of a classic level resolved, % of them in compute; % pixels resolved and % forward-shaded; % pixels differ from the forward frame\n",
                       software ? " rasterized in compute" : "",
                       levels,
                       computed,
                       pixels.resolved,
                       pixels.forward,
                       different)
        Swag.require(levels > 0, "no instance draws a classic level: the test shows nothing")
        Swag.require(not software or computed == levels, "a draw of a classic level stays in the hardware visibility pass")
        Swag.require(pixels.rejected == 0, "the visibility buffer contains a culled identifier outside its bucket")
        Swag.require(pixels.resolved > 0)
        Swag.require(different == 0, "the classic levels resolved draw other pixels than the forward frame")
    }
}

// The hardware clips the triangle, but the resolve reads its original
// vertices. The top vertex crosses w = 0 while the lower edge stays visible.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu:    IDevice = device
    var renderer        = visibilityRenderer(gpu)
    var scene:  Scene
    let colors: [16] u8 = [240, 40, 20, 255, 40, 220, 30, 255, 20, 40, 240, 255, 190, 160, 30, 255]
    scene.images.add(Pixel.Image.create(2, 2, .RGBA8, colors))
    scene.textures.add(Texture{image: 0})
    scene.materials.add(Material{doubleSided: true, unlit: true})
    scene.materials[0].setTexture(.BaseColor, {texture: 0})
    var primitive: Primitive
    primitive.material = 0
    primitive.positions.add(Vector3{0, 0.25, 1})
    primitive.positions.add(Vector3{-0.4, -0.3, 0})
    primitive.positions.add(Vector3{0.4, -0.3, 0})
    let indices: [3] u32 = [0, 1, 2]
    primitive.indices.add(indices)
    var uv: Array!{Vector2}
    uv.add(Vector2{0.5, 1})
    uv.add(Vector2{0, 0})
    uv.add(Vector2{1, 0})
    primitive.texCoordSets.add(#move uv)
    var mesh: Mesh
    mesh.primitives.add(#move primitive)
    scene.meshes.add(#move mesh)
    scene.nodes.add(Node{mesh: 0})
    scene.roots.add(0)
    let depths: [3] f32 = [1, 1.01, 0.99]
    for depth in depths
    {
        scene.meshes[0].primitives[0].positions[0].z = depth
        let comparison = compareVisibility(gpu, ref renderer, ref scene, OrbitCamera{}, "eye-plane")
        requireVisibilityMatches(comparison, 1000, ClippedTolerance)
    }
}
