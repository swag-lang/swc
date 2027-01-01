#global private

using Core, Core.Math, Gpu.Vulkan

// Reads the same push constants as the cover fragment and draws its green channel in red: the
// fallback of the cover pipeline.
const RedFragment = #run testStage("paintRed", """
    struct RedPush
    {
        color: F32x4
    }

    #[Swag.Shader.Fragment]
    func paintRed(push: RedPush)->F32x4 => [push.color.y, 0, 0, 1]
    """)

// Returns a new directory under the temporary directory.
func freshDirectory(name: string)->String
{
    let result = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("swag-prism-%-%", name, Guid128.random()))
    expect Directory.create(result, recurse: true)
    return result
}

// Deletes the directories `paths`.
func deleteDirectories(paths: [..] const String)
{
    for path in paths
    {
        catch Directory.delete(deref path, recurse: true)
    }
}

// Returns the cooked shaders a device writes under `cacheDirectory`.
func shaderTier(cacheDirectory: String)->String => Path.combine(cacheDirectory, "shaders")

// Draws `pipeline`, a cover pipeline, with paint green and returns the center pixel.
func drawCover(gpu: IDevice, pipeline: PipelineHandle)->Pixel.Color fail
{
    let target = try gpu.createTarget({width: 4, height: 4})
    defer gpu.destroyTarget(target)

    var commands: CommandList
    commands.beginPass(target, {0, 0, 0, 1})
    commands.setPipeline(pipeline)
    commands.setPushConstants(Vector4{0, 1, 0, 1})
    commands.draw(3)
    commands.endPass()
    discard try submitList(gpu, ref commands)
    return (try Prism.readTarget(gpu, target)).pixelColor(2, 2)
}

// Creates the cover pipeline drawing `fragment`, with `fallback` as its fallback fragment.
func createCover(gpu: IDevice, fragment: string, fallback: string = "")->PipelineHandle fail
{
    var desc = PipelineDesc{shaders: {CoverScreenSwag, fragment, name: "test.CoverScreenSwag"}, pushConstantBytes: cast(u32, #sizeof(Vector4)), cullMode: .None, depthTest: false}
    if fallback.count
    {
        desc.fallback = {CoverScreenSwag, fallback}
    }

    return try gpu.createPipeline(desc)
}

// Destroys `pipeline` of `gpu`.
func releasePipeline(gpu: IDevice, pipeline: PipelineHandle) => gpu.destroyPipeline(pipeline)

// Draws the cover pipeline in green and returns the center pixel.
func coverColor(gpu: IDevice)->Pixel.Color fail
{
    let pipeline = try createCover(gpu, PaintSwag)
    defer gpu.destroyPipeline(pipeline)
    return try drawCover(gpu, pipeline)
}

// A device cooks every shader it compiles into the `shaders` directory of its cache directory.
// That directory, as the baked tier of a device without a compiler, is all it needs to
// draw; without it, such a device opens but makes no pipeline. Opened again on the same directory, a
// device compiles nothing. A device with an empty local tier finds in a shared tier what another
// device cooked there.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let baking          = freshDirectory("baking")
    let shipped         = freshDirectory("shipped")
    let empty           = freshDirectory("empty")
    let shared          = freshDirectory("shared")
    let first           = freshDirectory("first")
    let second          = freshDirectory("second")
    let all: [6] String = [baking, shipped, empty, shared, first, second]
    defer deleteDirectories(all)

    let cold = expect Prism.openVulkanDevice({validation: true, cacheDirectory: baking, bakedShaders: empty})
    Swag.require((expect coverColor(cold)).argb == Pixel.Argb.Lime)
    Swag.require(cold.stats().shaderCompiles != 0)
    Swag.require(cold.stats().blockingCompiles == cold.stats().shaderCompiles)
    closeTestDevice(cold)

    let warm = expect Prism.openVulkanDevice({validation: true, cacheDirectory: baking, bakedShaders: empty})
    Swag.require((expect coverColor(warm)).argb == Pixel.Argb.Lime)
    Swag.require(warm.stats().shaderCompiles == 0)
    Swag.require(warm.stats().shadersFound != 0)
    closeTestDevice(warm)

    let baked        = shaderTier(baking)
    let compilerless = expect Prism.openVulkanDevice({validation: true, cacheDirectory: shipped, bakedShaders: baked, compileShaders: false})
    Swag.require(not shadersOf(compilerless).canCompile())
    Swag.require((expect coverColor(compilerless)).argb == Pixel.Argb.Lime)
    Swag.require(compilerless.stats().shaderCompiles == 0)
    closeTestDevice(compilerless)

    let unauthorized: [1] string = ["other-compiler"]
    let rejected = expect Prism.openVulkanDevice({validation: true, cacheDirectory: shipped, bakedShaders: baked,
                                                 compileShaders: false, compatibleShaderToolchains: unauthorized})
    requireError(try coverColor(rejected), Gpu.ShaderCompilationError)
    Swag.require(rejected.stats().shadersFound == 0 and rejected.stats().shaderCompiles == 0)
    closeTestDevice(rejected)

    let bare = expect Prism.openVulkanDevice({validation: true, cacheDirectory: shipped, bakedShaders: empty, compileShaders: false})
    requireError(try coverColor(bare))
    closeTestDevice(bare)

    let writer = expect Prism.openVulkanDevice({validation: true, cacheDirectory: first, bakedShaders: empty, sharedShaders: shared})
    Swag.require((expect coverColor(writer)).argb == Pixel.Argb.Lime)
    Swag.require(writer.stats().shaderCompiles != 0)
    for tier in shadersOf(writer).cookCache().tiers where tier.shared
    {
        tier.work.wait()
    }

    closeTestDevice(writer)

    let reader = expect Prism.openVulkanDevice({validation: true, cacheDirectory: second, bakedShaders: empty, sharedShaders: shared})
    Swag.require((expect coverColor(reader)).argb == Pixel.Argb.Lime)
    Swag.require(reader.stats().shaderCompiles == 0)
    closeTestDevice(reader)
}

// Draws the square with an optional cooked virtual base-color map.
func virtualPackColor(options: VulkanDeviceOptions, scene: *const Scene, pack: string)->Pixel.Color fail
{
    let device = try Prism.openVulkanDevice(options)
    defer closeTestDevice(device)
    let gpu: IDevice = device
    var renderer = try Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    renderer.settings.samples = 1
    renderer.settings.solarSky.enabled = false
    renderer.settings.shadows.enabled = false
    renderer.settings.screenSpace.enabled = false
    renderer.settings.gpuCulling = false
    renderer.settings.toneMapper = .Clamp
    try renderer.upload(scene)
    if pack.count
    {
        try renderer.bindVirtualBaseColor(0, pack, capacity: 9, budget: 4 * 1024 * 1024)
    }

    var world: RenderWorld
    world.extract(scene)
    let target = try gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)
    try renderer.render(ref world, frontCamera(), target, {0, 0, 0, 1})
    if not options.compileShaders
    {
        Swag.require(not shadersOf(device).canCompile())
        Swag.require(device.stats().shaderCompiles == 0)
    }

    return (try Prism.readTarget(gpu, target)).pixelColor(32, 32)
}

// A virtual base-color map and its shaders ship in separate packs. The ordinary shaders cover
// the shared geometry stages. The virtual fragment must be baked for the compilerless player.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let folder = freshDirectory("virtual-install")
    defer catch Directory.delete(folder, recurse: true)
    let baking = Path.combine(folder, "baking")
    let empty  = Path.combine(folder, "empty")
    expect Directory.create(empty, recurse: true)
    let pack  = Path.combine(folder, "base-color.swagpack")
    var image = Pixel.Image.create(256, 8, .RGBA8)
    image.fill(Pixel.Color.fromRgb(0, 255, 0))
    expect Cook.VirtualTexture.cook(pack.toString(), ref image, {usage: .Color})

    var scene: Scene
    scene.materials.add(Material{baseColor: {1, 1, 1, 1}, unlit: true})
    addSquare(ref scene, 1, 0, 0)
    let baker = VulkanDeviceOptions{validation: true, cacheDirectory: baking, bakedShaders: empty}
    let plain = expect virtualPackColor(baker, ref scene, "")
    Swag.require(plain.r > 120 and plain.b > 120)

    let ordinaryInstall = Path.combine(folder, "ordinary-install")
    let baked           = shaderTier(baking)
    var offline         = VulkanDeviceOptions{validation: true, cacheDirectory: ordinaryInstall,
                                              bakedShaders: baked, compileShaders: false}
    Swag.require(expect virtualPackColor(offline, ref scene, "") == plain)
    var missing: String
    catch { discard try virtualPackColor(offline, ref scene, pack) } as error
    {
        missing = Errors.message(error)
    }

    Swag.require(missing.contains("material.Opaque") and missing.contains("(fragment)") and
                 missing.contains("needs a compiler or a cooked stage"), missing)

    let virtual = expect virtualPackColor(baker, ref scene, pack)
    Swag.require(virtual.g > 120 and virtual.r < 5 and virtual.b < 5)
    let completeInstall    = Path.combine(folder, "complete-install")
    offline.cacheDirectory = completeInstall
    Swag.require(expect virtualPackColor(offline, ref scene, pack) == virtual)
}

// Renders the switch from one view at 1x to two composed views at mixed sample counts.
// A fresh install uses the baked tier alone. The reference renderer keeps frame history off.
func bakedViewFrames(options: VulkanDeviceOptions, scene: *const Scene, compositionPack: maybe *String = null,
                     missingComposition = false)->[4] Hash.Sha256.Digest fail
{
    let device = try Prism.openVulkanDevice(options)
    defer closeTestDevice(device)
    let shaders = shadersOf(device)
    if compositionPack
    {
        let pack: *String = compositionPack
        shaders.setPackObserver(func|pack|(source: Gpu.ShaderTextSource, path: string)
        {
            if source.stage == .Fragment and Utf8.startsWith(source.text, "//@swag composeView\n")
            {
                deref pack = String.from(path)
            }
        })
    }
    defer shaders.setPackObserver(null)

    let gpu: IDevice = device
    var renderer = try Renderer.create(gpu, {quality: .Reference, preparePipelines: false, cook: {enabled: false}})
    try renderer.upload(scene)
    var world: RenderWorld
    world.extract(scene)
    let left = try gpu.createTarget({width: 64, height: 64, sampled: true})
    defer gpu.destroyTarget(left)
    let right = try gpu.createTarget({width: 64, height: 64, sampled: true})
    defer gpu.destroyTarget(right)
    let display = try gpu.createTarget({width: 130, height: 64})
    defer gpu.destroyTarget(display)

    let center = frontCamera()
    var away = center
    away.target.x += 1000
    var single = cpuRenderSettings()
    single.shadows.enabled = false
    var multiple = single
    multiple.samples = 4
    var views: [2] RenderView = [
        {view: renderer.createView(), camera: center, target: left, settings: single, background: {0, 0, 0, 1}},
        {view: renderer.createView(), camera: away, target: right, settings: single, background: {0, 0, 0, 1}}]
    let layout: [2] ViewComposition = [
        {source: left, region: {0, 0, 64, 64}},
        {source: right, region: {66, 0, 64, 64}}]
    try renderer.renderViews(ref world, views[0 until 1])
    let first = try Prism.readTarget(gpu, left)
    Swag.require(first.pixelColor(32, 32).g > 120)

    views[0].settings = multiple
    try renderer.renderViews(ref world, views)
    let antialiased = try Prism.readTarget(gpu, left)
    var result: #returntype
    result[0] = Hash.Sha256.compute(first.pixels.toSlice())
    result[1] = Hash.Sha256.compute(antialiased.pixels.toSlice())
    Swag.require(result[0] != result[1], "the diagonal edge must change at four samples")
    if missingComposition
    {
        requireError(try renderer.composeViews(display, layout, {0, 0, 1, 1}), Gpu.ShaderCompilationError,
                     message: "shader 'compose.frag' (fragment): the shader 'fragment' needs a compiler or a cooked stage")
    }
    else
    {
        try renderer.composeViews(display, layout, {0, 0, 1, 1})
        let composite = try Prism.readTarget(gpu, display)
        Swag.require(composite.pixelColor(32, 32).g > 120 and composite.pixelColor(98, 32).g < 15 and
                     composite.pixelColor(65, 32).b == 255)
        result[2] = Hash.Sha256.compute(composite.pixels.toSlice())
        views[0].camera = away
        views[0].settings = single
        views[1].camera = center
        views[1].settings = multiple
        try renderer.renderViews(ref world, views)
        try renderer.composeViews(display, layout, {0, 0, 1, 1})
        let changed = try Prism.readTarget(gpu, display)
        Swag.require(changed.pixelColor(32, 32).g < 15 and changed.pixelColor(98, 32).g > 120 and
                     changed.pixelColor(65, 32).b == 255)
        result[3] = Hash.Sha256.compute(changed.pixels.toSlice())
    }

    if not options.compileShaders
    {
        let stats = device.stats()
        Swag.require(not shaders.canCompile() and stats.shaderCompiles == 0 and stats.shadersFound != 0 and
                     stats.fallbackPipelines == 0 and shaders.stats().cook.published == 0)
    }

    return result
}

// A fresh Vulkan install can change MSAA and compose two cameras using baked shaders.
// Removing the composition fragment still lets both views draw and names the missing stage.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let folder = freshDirectory("view-install")
    defer catch Directory.delete(folder, recurse: true)
    let cooking = Path.combine(folder, "bake")
    let empty   = Path.combine(folder, "empty")
    expect Directory.create(empty)

    var scene: Scene
    scene.materials.add(Material{baseColor: {0, 1, 0, 1}, unlit: true})
    var triangle = primitiveOf(0)
    triangle.positions.add([{-1, -1, 0}, {1, -1, 0}, {0, 1, 0}])
    triangle.indices.add([0_u32, 1, 2])
    var primitives: Array!{Primitive}
    primitives.add(#move triangle)
    placeMesh(ref scene, #move primitives)

    let bake = VulkanDeviceOptions{validation: true, cacheDirectory: cooking, bakedShaders: empty,
                                   shaderFallbacks: false, rayQueries: false}
    var compositionPack: String
    let reference = expect bakedViewFrames(bake, ref scene, ref compositionPack)
    Swag.require(not compositionPack.isEmpty())

    let installed = Path.combine(folder, "installed")
    let baked = shaderTier(cooking)
    var offline = VulkanDeviceOptions{validation: true, cacheDirectory: installed, bakedShaders: baked,
                                      compileShaders: false, shaderFallbacks: false, rayQueries: false}
    Swag.require(expect bakedViewFrames(offline, ref scene) == reference)
    expect File.delete(compositionPack)
    let incomplete = Path.combine(folder, "incomplete")
    offline.cacheDirectory = incomplete
    let surviving = expect bakedViewFrames(offline, ref scene, missingComposition: true)
    Swag.require(surviving[0] == reference[0] and surviving[1] == reference[1])
}

// A pipeline whose shaders no tier holds draws with its fallback at once, and its own shaders
// cook off the frame: no frame compiles. The submission after the cook swaps the pipeline built
// from them in, under the same handle. Without a compiler the fallback stays.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let cache           = freshDirectory("cooking")
    let shipped         = freshDirectory("fallbackonly")
    let empty           = freshDirectory("empty")
    let all: [3] String = [cache, shipped, empty]
    defer deleteDirectories(all)

    let gpu = expect Prism.openVulkanDevice({validation: true, cacheDirectory: cache, bakedShaders: empty})

    // Cooks the fallback, as a baked set would hold it.
    let red = expect createCover(gpu, RedFragment)
    Swag.require((expect drawCover(gpu, red)).argb == Pixel.Argb.Red)
    releasePipeline(gpu, red)

    let blocking = gpu.stats().blockingCompiles
    let lanes = gpu.pipelineConcurrency()
    var pipeline: PipelineHandle
    scope
    {
        gpu.setPipelineConcurrency(0)
        defer gpu.setPipelineConcurrency(lanes)
        pipeline = expect createCover(gpu, PaintSwag, RedFragment)
        Swag.require(gpu.stats().fallbackPipelines == 1)
        Swag.require((expect drawCover(gpu, pipeline)).argb == Pixel.Argb.Red)
    }

    // The pipeline drew in a format its description did not state: the cook thread adds that
    // variant before the swap.
    gpu.waitForShaderCooks()
    let compiles = gpu.stats().shaderCompiles
    Swag.require(gpu.stats().pendingPipelines == 1)
    var color = expect drawCover(gpu, pipeline)
    for _ in 2 where color.argb != Pixel.Argb.Lime
    {
        gpu.waitForShaderCooks()
        color = expect drawCover(gpu, pipeline)
    }

    Swag.require(color.argb == Pixel.Argb.Lime)
    Swag.require(gpu.stats().swappedPipelines == 1)
    Swag.require(gpu.stats().pendingPipelines == 0)
    Swag.require(gpu.stats().shaderCompiles == compiles)
    Swag.require(gpu.stats().blockingCompiles == blocking)
    Swag.require(gpu.stats().failedCooks == 0)
    releasePipeline(gpu, pipeline)
    closeTestDevice(gpu)

    // The cover shaders are cooked now; the fallback-only device reads a tier without them.
    let fallbackTier = freshDirectory("fallbacktier")
    defer catch Directory.delete(fallbackTier, recurse: true)
    let baker = expect Prism.openVulkanDevice({validation: true, cacheDirectory: fallbackTier, bakedShaders: empty})
    let probe = expect createCover(baker, RedFragment)
    releasePipeline(baker, probe)
    closeTestDevice(baker)

    let compilerless = expect Prism.openVulkanDevice({validation: true, cacheDirectory: shipped, bakedShaders: shaderTier(fallbackTier), compileShaders: false})
    let stuck        = expect createCover(compilerless, PaintSwag, RedFragment)
    Swag.require(compilerless.stats().fallbackPipelines == 1)
    Swag.require(compilerless.stats().pendingPipelines == 0)
    Swag.require((expect drawCover(compilerless, stuck)).argb == Pixel.Argb.Red)
    compilerless.waitForShaderCooks()
    Swag.require((expect drawCover(compilerless, stuck)).argb == Pixel.Argb.Red)
    Swag.require(compilerless.stats().shaderCompiles == 0)
    releasePipeline(compilerless, stuck)
    closeTestDevice(compilerless)
}

#static if #os == Swag.TargetOs.Linux
{
    #[Swag.Foreign(module: "libc.so.6", link: "c", callconv: .C)]
    func mkfifo(path: const cstring, mode: u32)->s32
}

// A cached fallback keeps graphics creation off the shared tier. The queued cook
// can still pick up the exact shader there when the share becomes readable.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    #static if #os == Swag.TargetOs.Linux
    {
        let local = freshDirectory("fallback-local")
        let share = freshDirectory("fallback-share")
        let empty = freshDirectory("fallback-empty")
        let baked = freshDirectory("fallback-baker")
        let other = freshDirectory("fallback-other")
        let folders: [5] String = [local, share, empty, baked, other]
        defer deleteDirectories(folders)

        let cover    = CoverScreenSwag.wholeText()
        let vertex   = Gpu.ShaderTextSource{text: cover, stage: .Vertex, fileName: "vertex"}
        let fragment = Gpu.ShaderTextSource{text: PaintSwag, stage: .Fragment, fileName: "fragment"}
        let tiers: [1] Cook.Tier = [{path: baked}]
        var baker: ShaderCache
        baker.open({cook: {tiers: tiers}})
        discard expect baker.load(vertex)
        discard expect baker.load(fragment)
        let packedVertex   = baker.register(vertex, 0)
        let packedFragment = baker.register(fragment, 0)
        baker.unregister(packedVertex.name)
        baker.unregister(packedFragment.name)
        let vertexName   = Cook.Cache.fileName(ShaderCooker, packedVertex.key)
        let fragmentName = Cook.Cache.fileName(ShaderCooker, packedFragment.key)
        let stalled      = Path.combine(share, fragmentName)

        scope
        {
            let gpu = expect Prism.openVulkanDevice({validation: true, cacheDirectory: local, bakedShaders: empty, sharedShaders: share})
            defer closeTestDevice(gpu)
            let red = expect createCover(gpu, RedFragment)
            Swag.require((expect drawCover(gpu, red)).argb == Pixel.Argb.Red)
            releasePipeline(gpu, red)
            Swag.require(mkfifo(stalled.storage(), 0x180) == 0)

            let baseline = gpu.stats()
            let lanes    = gpu.pipelineConcurrency()
            gpu.setPipelineConcurrency(0)
            let green = expect createCover(gpu, PaintSwag, RedFragment)
            defer releasePipeline(gpu, green)
            Swag.require(gpu.stats().fallbackPipelines == 1 and gpu.stats().pendingPipelines == 1)
            Swag.require(shadersOf(gpu).stats().cook.sharedTimeouts == 0)
            Swag.require((expect drawCover(gpu, green)).argb == Pixel.Argb.Red)

            expect File.delete(stalled)
            expect File.duplicate(stalled, Path.combine(baked, fragmentName).toString())
            gpu.setPipelineConcurrency(lanes)
            Threading.waitUntil("the exact stages replace their local fallback", func|gpu, green|()->bool
            {
                gpu.waitForShaderCooks()
                return (expect drawCover(gpu, green)).argb == Pixel.Argb.Lime
            })

            Swag.require(shadersOf(gpu).stats().cook.sharedHits == 1)
            Swag.require(gpu.stats().shaderCompiles == baseline.shaderCompiles)
            Swag.require(gpu.stats().blockingCompiles == baseline.blockingCompiles)
        }

        // Without a local fallback, the shared exact stages can still supply the first draw.
        expect File.duplicate(Path.combine(share, vertexName), Path.combine(baked, vertexName).toString())
        let gpu = expect Prism.openVulkanDevice({validation: true, cacheDirectory: other, bakedShaders: empty, sharedShaders: share})
        defer closeTestDevice(gpu)
        let green = expect createCover(gpu, PaintSwag, RedFragment)
        defer releasePipeline(gpu, green)
        Swag.require((expect drawCover(gpu, green)).argb == Pixel.Argb.Lime)
        Swag.require(gpu.stats().fallbackPipelines == 0 and gpu.stats().shaderCompiles == 0)
        Swag.require(shadersOf(gpu).stats().cook.sharedHits == 2)
    }
    else
    {
        reportSkippedCase()
    }
}

// A streamed material can queue an exact pipeline even when no shaders have been baked.
// The handle becomes drawable once its shaders and attachment variant have cooked.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let cache = freshDirectory("material")
    let empty = freshDirectory("empty")
    let all: [2] String = [cache, empty]
    defer deleteDirectories(all)

    let gpu = expect Prism.openVulkanDevice({validation: true, cacheDirectory: cache, bakedShaders: empty})
    defer closeTestDevice(gpu)
    let before   = gpu.stats()
    let pipeline = expect gpu.queueMaterialPipeline({shaders: {CoverScreenSwag, PaintSwag, name: "test.PaintSwag"}, pushConstantBytes: cast(u32, #sizeof(Vector4)),
                                                     cullMode: .None, depthTest: false, attachments: {samples: 1}})
    defer releasePipeline(gpu, pipeline)
    Swag.require(not (expect gpu.materialPipelineReady(pipeline)))

    gpu.waitForShaderCooks()
    gpu.publishCompletedPipelines()
    Swag.require(expect gpu.materialPipelineReady(pipeline))
    Swag.require((expect drawCover(gpu, pipeline)).argb == Pixel.Argb.Lime)
    let after = gpu.stats()
    Swag.require(after.shaderCompiles > before.shaderCompiles)
    Swag.require(after.blockingCompiles == before.blockingCompiles)
    Swag.require(after.swappedPipelines == 1)
    Swag.require(after.failedCooks == 0)
}

// Lets each optional pass publish between frames. The caller still checks
// that frame rendering itself never waited for those jobs.
func drawFrames(device: *VulkanDevice, renderer: *Renderer, scene: *const Scene)
{
    let gpu:   IDevice = device
    var world: RenderWorld
    world.extract(scene)
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    let target = expect gpu.createTarget({width: 96, height: 64})
    defer gpu.destroyTarget(target)
    for _ in 4
    {
        expect renderer.render(ref world, camera, target, {0, 0, 1, 1})
        device.waitForShaderCooks()
        device.publishCompletedPipelines()
    }

    discard expect Prism.readTarget(gpu, target)
}

// Hold the compute worker while the same device continues to present.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().compute or not Swag.workerCount()
    {
        reportSkippedCase()
        return
    }

    let cover = expect createCover(gpu, PaintSwag)
    defer gpu.destroyPipeline(cover)
    let desc = ComputePipelineDesc{shaders: {compute: #run testStage("doNothing", "#[Swag.Shader.Compute(1)] func doNothing() {}\n"), name: "test.DeferredCompute"}}

    // Install a prepared job with an explicit barrier before it enters the compiler.
    device.waitForShaderCooks()
    var gate = Sync.Event.create()
    let job  = Gpu.Diagnostics.startGatedCompute(device, desc, ref gate)

    scope
    {
        defer
        {
            gate.signal()
            Gpu.Diagnostics.waitForGatedCompute(job)
        }

        let before = device.stats()
        Swag.require(not device.adoptCompute(desc).isValid())
        Swag.require((expect drawCover(gpu, cover)).g > 250)
        let after = device.stats()
        Swag.require(after.blockingCompiles == before.blockingCompiles and after.awaitedPipelines == before.awaitedPipelines)
    }

    let compute = device.adoptCompute(desc)
    Swag.require(compute.isValid())
    gpu.destroyPipeline(compute)
}

// Even a cached mesh shader needs a native pipeline. A camera bucket
// must stay indexed until its depth and shading variants are both published.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().meshShaders
    {
        reportSkippedCase()
        return
    }

    var renderer = expect Renderer.create(gpu, {quality: .Reference, deferMaterialPipelines: true})
    renderer.settings.samples = 1
    var scene = screenCube()
    expect renderer.upload(ref scene)
    let primitive = ref renderer.primitives[0]
    let depth     = expect renderer.pipelineFor(primitive, .Depth, false, false)
    let shading   = expect renderer.pipelineFor(primitive, .Opaque, false, false)
    device.waitForShaderCooks()
    device.publishCompletedPipelines()
    let before  = device.stats().blockingCompiles
    let missing = PipelineCache.Missing
    let indexed = expect renderer.cameraMeshPipelines(depth, shading, missing, missing)
    Swag.require(indexed.depth == missing and indexed.shading == missing)
    device.waitForShaderCooks()
    device.publishCompletedPipelines()
    let meshed = expect renderer.cameraMeshPipelines(depth, shading, missing, missing)
    Swag.require(meshed.depth != missing and meshed.shading != missing)
    Swag.require(device.stats().blockingCompiles == before)
}

// Material cooks go on while the shared pool admits no background work, as it does under memory
// pressure, and a long one does not hold the others back.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    device.waitForShaderCooks()
    let scheduler = Swag.schedulerInstance()
    scheduler.mutex.lock()
    let budget   = scheduler.backgroundBudget
    let sampleAt = scheduler.pressureAt
    scheduler.backgroundBudget.limit = 0
    scheduler.pressureAt = Swag.U64.Max
    scheduler.mutex.unlock()
    defer
    {
        scheduler.mutex.lock()
        scheduler.backgroundBudget = budget
        scheduler.pressureAt       = sampleAt
        scheduler.mutex.unlock()
    }

    // One lane holds a pipeline that never ends.
    var endless: Gpu.Diagnostics.BlockedPipelineLane
    Gpu.Diagnostics.setFirstLaneBlocked(device, ref endless)
    defer Gpu.Diagnostics.setFirstLaneBlocked(device, null)

    let desc = PipelineDesc{shaders: {CoverScreenSwag, PaintSwag, name: "test.MaterialCookAdmission"},
                            pushConstantBytes: 16, cullMode: .None, depthTest: false, attachments: {samples: 1}}
    let material = expect device.queueMaterialPipeline(desc)
    defer gpu.destroyPipeline(material)
    Threading.waitUntil("the queued material pipeline is ready", func|device, material|()->bool
    {
        device.publishCompletedPipelines()
        return expect device.materialPipelineReady(material)
    })

    let before = device.stats()
    Swag.require(expect device.materialPipelineReady(material))
    Swag.require((expect drawCover(gpu, material)).g > 250)
    let after = device.stats()
    Swag.require(after.blockingCompiles == before.blockingCompiles and
                 after.awaitedPipelines == before.awaitedPipelines and
                 after.variantMisses == before.variantMisses)
}

// Hold the pipeline lanes before uploading. The base material alone must make the scene
// drawable, without running any shader cook on the frame.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let cache = freshDirectory("first-material")
    let empty = freshDirectory("first-baked")
    let all: [2] String = [cache, empty]
    defer deleteDirectories(all)
    let gpu = expect Prism.openVulkanDevice({validation: true, cacheDirectory: cache, bakedShaders: empty, shaderFallbacks: true})
    defer closeTestDevice(gpu)
    var renderer = expect Renderer.create(gpu, {quality: .Reference, deferMaterialPipelines: true})
    gpu.waitForShaderCooks()
    gpu.setPipelineConcurrency(0)

    var scene = screenCube()
    scene.materials[0].alphaMode   = .Mask
    scene.materials[0].doubleSided = true
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    let device: IDevice = gpu
    let target = expect device.createTarget({width: 96, height: 64})
    defer device.destroyTarget(target)
    let before = gpu.stats()
    expect renderer.render(ref world, camera, target, {0, 0, 1, 1})
    Gpu.Diagnostics.waitForEssentialMaterialCooks(gpu)

    gpu.publishCompletedPipelines()
    expect renderer.render(ref world, camera, target, {0, 0, 1, 1})
    let image  = expect Prism.readTarget(device, target)
    let center = image.pixelColor(48, 32)
    let corner = image.pixelColor(0, 0)
    Swag.require(center.r != corner.r or center.g != corner.g or center.b != corner.b)

    // A streamed alpha texture changes the exact shader key while the
    // neutral one remains drawable on both sides of that publication.
    let primitive = ref renderer.primitives[0]
    let base      = expect renderer.pipelineFor(primitive, .Opaque, false, false)
    primitive.key |= 1_u64 << cast(u32, TextureSlot.BaseColor)
    let textured = expect renderer.pipelineFor(primitive, .Opaque, false, false)
    Swag.require(textured == base)
    Swag.require(expect renderer.materialPipelineReady(textured, ref renderer.pipelines))

    let after = gpu.stats()
    Swag.require(after.blockingCompiles == before.blockingCompiles and after.awaitedPipelines == before.awaitedPipelines)
}

// A deferred Draco mesh gets its base material before geometry or exact shaders are needed.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let cache = freshDirectory("draco-base")
    let empty = freshDirectory("draco-base-baked")
    let all: [2] String = [cache, empty]
    defer deleteDirectories(all)
    let device = expect Prism.openVulkanDevice({validation: true, cacheDirectory: cache, bakedShaders: empty, shaderFallbacks: true})
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let features     = gpu.features()
    if not ScreenSpaceLighting.supports(features) or
       not features.primitiveIds or
       features.maxColorImages < 4
    {
        return
    }

    var files = documentFiles()
    let bytes = expect File.readAllBytes(testFixturePath("draco-cube.drc"))
    discard files.write("mesh.drc", bytes.toSlice())
    let decoded    = expect Draco.decode(bytes.toSlice())
    var positionId = Swag.U32.Max
    for attribute in decoded.attributes where attribute.type == .Position
    {
        positionId = attribute.uniqueId
        break
    }

    Swag.require(positionId != Swag.U32.Max)
    let json  = Format.toString(#raw """

        {"asset":{"version":"2.0"},"extensionsUsed":["KHR_draco_mesh_compression"],"extensionsRequired":["KHR_draco_mesh_compression"],
        "buffers":[{"uri":"mesh.drc","byteLength":%}],"bufferViews":[{"buffer":0,"byteLength":%}],
        "accessors":[{"componentType":5126,"count":5,"type":"VEC3","min":[-1,-1,-1],"max":[1,1,1]},
        {"componentType":5123,"count":18,"type":"SCALAR"}],
        "materials":[{"alphaMode":"MASK","doubleSided":true}],
        "meshes":[{"primitives":[{"attributes":{"POSITION":0},"indices":1,"material":0,
        "extensions":{"KHR_draco_mesh_compression":{"bufferView":0,"attributes":{"POSITION":%}}}}]}],
        "nodes":[{"mesh":0}],"scenes":[{"nodes":[0]}]}

        """, bytes.count, bytes.count, positionId)
    let path  = files.write("mesh.gltf", cast([..] const u8, json.toSlice()))
    let scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    Swag.require(scene.meshes[0].primitives[0].deferred.recipe.dracoDecoder.type != null)

    var renderer = expect Renderer.create(gpu, {quality: .High, deferMaterialPipelines: true, streamOnUpload: false})
    let before   = device.stats().blockingCompiles
    expect renderer.upload(ref scene)
    device.waitForShaderCooks()
    device.publishCompletedPipelines()
    let primitive = ref renderer.primitives[0]
    Swag.require(not primitive.indexCount)
    for visibility in [false, true]
    {
        renderer.visibilityFrame     = visibility
        renderer.visibilityInGBuffer = visibility
        let pipelines = expect renderer.cameraPipelines(primitive, false, false, false, true, false)
        Swag.require(expect renderer.cameraPipelinesReady(primitive, pipelines),
                     "the compressed primitive has a pending base pipeline before its first draw")
    }

    Swag.require(device.stats().blockingCompiles == before)
}

// A renderer builds the pipelines of its fixed passes on the shared task pool as soon as it is
// created: once they are built, frames in High quality, whose material permutations cook off the
// frame, compile no shader on their thread and take those pipelines built, waiting for none. A
// second run on the same cache directory finds every shader in it and compiles nothing.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let cache = freshDirectory("prepared")
    let empty = freshDirectory("empty")
    let all: [2] String = [cache, empty]
    defer deleteDirectories(all)

    var scene = screenCube()
    scope
    {
        let gpu = expect Prism.openVulkanDevice({validation: true, cacheDirectory: cache, bakedShaders: empty, shaderFallbacks: false})
        defer closeTestDevice(gpu)
        var renderer = expect Renderer.create(gpu, {quality: .Reference, deferMaterialPipelines: true})
        renderer.settings.setQuality(.High)
        expect renderer.upload(ref scene)
        gpu.waitForShaderCooks()
        let before = gpu.stats()
        Swag.require(before.preparedPipelines != 0)
        if renderer.probeRayQueries and renderer.rayStructures.isBuilt()
        {
            let fallback = GlobalIllumination.traceShaders(false, false, factors: true)
            let stage    = RayVertexStorage.stageOf(fallback.compute.wholeText(), gpu.features().maxStorageBufferBytes)
            Swag.require(shadersOf(gpu).find({text: stage, stage: .Compute}).origin == .Found,
                         "scene preparation must cache the software probe fallback before the first frame")
        }
        drawFrames(gpu, ref renderer, ref scene)
        let after = gpu.stats()
        Swag.require(after.blockingCompiles == before.blockingCompiles)
        Swag.require(after.awaitedPipelines == before.awaitedPipelines)
        Swag.require(after.adoptedPipelines > before.adoptedPipelines)
    }

    let gpu = expect Prism.openVulkanDevice({validation: true, cacheDirectory: cache, bakedShaders: empty, shaderFallbacks: false})
    defer closeTestDevice(gpu)
    var renderer = expect Renderer.create(gpu, {quality: .Reference, deferMaterialPipelines: true})
    renderer.settings.setQuality(.High)
    expect renderer.upload(ref scene)
    drawFrames(gpu, ref renderer, ref scene)
    gpu.waitForShaderCooks()
    Swag.require(gpu.stats().shaderCompiles == 0)
    Swag.require(gpu.stats().blockingCompiles == 0)
}
