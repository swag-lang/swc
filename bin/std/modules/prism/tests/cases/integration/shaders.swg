#global private

using Core, Core.Math

const CoverVertex = """
    #version 450
    void main() { gl_Position = vec4(vec2((gl_VertexIndex << 1) & 2, gl_VertexIndex & 2) * 2.0 - 1.0, 0.0, 1.0); }
    """

const CoverFragment = """
    #version 450
    PRISM_PUSH_CONSTANTS { vec4 color; } paint;
    out vec4 fragment;
    void main() { fragment = paint.color; }
    """

// Reads the same push constants as the cover fragment and draws its green channel in red: the
// fallback of the cover pipeline.
const RedFragment = """
    #version 450
    PRISM_PUSH_CONSTANTS { vec4 color; } paint;
    out vec4 fragment;
    void main() { fragment = vec4(paint.color.g, 0.0, 0.0, 1.0); }
    """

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
    return (try gpu.readTarget(target)).pixelColor(2, 2)
}

// Creates the cover pipeline drawing `fragment`, with `fallback` as its fallback fragment.
func createCover(gpu: IDevice, fragment: string, fallback: string = "")->PipelineHandle fail
{
    var desc = PipelineDesc{shaders: {CoverVertex, fragment, name: "test.CoverVertex"}, pushConstantBytes: cast(u32, #sizeof(Vector4)), cullMode: .None, depthTest: false}
    if fallback.count
    {
        desc.fallback = {CoverVertex, fallback}
    }

    return try gpu.createPipeline(desc)
}

// Destroys `pipeline` of `gpu`.
func releasePipeline(gpu: IDevice, pipeline: PipelineHandle) => gpu.destroyPipeline(pipeline)

// Draws the cover pipeline in green and returns the center pixel.
func coverColor(gpu: IDevice)->Pixel.Color fail
{
    let pipeline = try createCover(gpu, CoverFragment)
    defer gpu.destroyPipeline(pipeline)
    return try drawCover(gpu, pipeline)
}

// A device cooks every shader it compiles into the `shaders` directory of its cache directory.
// That directory, as the baked tier of a device without a compiler, is all it needs to open
// and draw; without it, such a device cannot open. Opened again on the same directory, a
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

    let cold = expect VulkanDevice.open({validation: true, cacheDirectory: baking, bakedShaders: empty})
    Swag.require((expect coverColor(cold)).argb == Pixel.Argb.Lime)
    Swag.require(cold.stats().shaderCompiles != 0)
    Swag.require(cold.stats().blockingCompiles == cold.stats().shaderCompiles)
    closeTestDevice(cold)

    let warm = expect VulkanDevice.open({validation: true, cacheDirectory: baking, bakedShaders: empty})
    Swag.require((expect coverColor(warm)).argb == Pixel.Argb.Lime)
    Swag.require(warm.stats().shaderCompiles == 0)
    Swag.require(warm.stats().shadersFound != 0)
    closeTestDevice(warm)

    let baked        = shaderTier(baking)
    let compilerless = expect VulkanDevice.open({validation: true, cacheDirectory: shipped, bakedShaders: baked, compileShaders: false})
    Swag.require(not compilerless.shaders().canCompile())
    Swag.require((expect coverColor(compilerless)).argb == Pixel.Argb.Lime)
    Swag.require(compilerless.stats().shaderCompiles == 0)
    closeTestDevice(compilerless)

    var error: Swag.Error
    discard catch VulkanDevice.open({cacheDirectory: shipped, bakedShaders: empty, compileShaders: false}) into error
    Swag.require(error.value() != null)

    let writer = expect VulkanDevice.open({validation: true, cacheDirectory: first, bakedShaders: empty, sharedShaders: shared})
    Swag.require((expect coverColor(writer)).argb == Pixel.Argb.Lime)
    Swag.require(writer.stats().shaderCompiles != 0)
    closeTestDevice(writer)

    let reader = expect VulkanDevice.open({validation: true, cacheDirectory: second, bakedShaders: empty, sharedShaders: shared})
    Swag.require((expect coverColor(reader)).argb == Pixel.Argb.Lime)
    Swag.require(reader.stats().shaderCompiles == 0)
    closeTestDevice(reader)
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

    let gpu = expect VulkanDevice.open({validation: true, cacheDirectory: cache, bakedShaders: empty})

    // Cooks the fallback, as a baked set would hold it.
    let red = expect createCover(gpu, RedFragment)
    Swag.require((expect drawCover(gpu, red)).argb == Pixel.Argb.Red)
    releasePipeline(gpu, red)

    let blocking = gpu.stats().blockingCompiles
    let pipeline = expect createCover(gpu, CoverFragment, RedFragment)
    Swag.require(gpu.stats().fallbackPipelines == 1)
    Swag.require((expect drawCover(gpu, pipeline)).argb == Pixel.Argb.Red)

    // The pipeline drew in a format its description did not state: the cook thread adds that
    // variant before the swap.
    gpu.waitForShaderCooks()
    let compiles = gpu.stats().shaderCompiles
    Swag.require(gpu.stats().pendingPipelines == 1)
    var color = expect drawCover(gpu, pipeline)
    for 2 where color.argb != Pixel.Argb.Lime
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
    let baker = expect VulkanDevice.open({validation: true, cacheDirectory: fallbackTier, bakedShaders: empty})
    let probe = expect createCover(baker, RedFragment)
    releasePipeline(baker, probe)
    closeTestDevice(baker)

    let compilerless = expect VulkanDevice.open({validation: true, cacheDirectory: shipped, bakedShaders: shaderTier(fallbackTier), compileShaders: false})
    let stuck        = expect createCover(compilerless, CoverFragment, RedFragment)
    Swag.require(compilerless.stats().fallbackPipelines == 1)
    Swag.require(compilerless.stats().pendingPipelines == 0)
    Swag.require((expect drawCover(compilerless, stuck)).argb == Pixel.Argb.Red)
    compilerless.waitForShaderCooks()
    Swag.require((expect drawCover(compilerless, stuck)).argb == Pixel.Argb.Red)
    Swag.require(compilerless.stats().shaderCompiles == 0)
    releasePipeline(compilerless, stuck)
    closeTestDevice(compilerless)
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

    let gpu = expect VulkanDevice.open({validation: true, cacheDirectory: cache, bakedShaders: empty})
    defer closeTestDevice(gpu)
    let before   = gpu.stats()
    let pipeline = expect gpu.queueMaterialPipeline({shaders: {CoverVertex, CoverFragment, name: "test.CoverFragment"}, pushConstantBytes: cast(u32, #sizeof(Vector4)),
                                                     cullMode: .None, depthTest: false, attachments: {samples: 1}})
    defer releasePipeline(gpu, pipeline)
    Swag.require(not (expect gpu.materialPipelineReady(pipeline)))

    gpu.waitForShaderCooks()
    gpu.swapCooked()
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
    for 4
    {
        expect renderer.render(ref world, camera, target, {0, 0, 1, 1})
        device.waitForShaderCooks()
        device.swapCooked()
    }

    discard expect gpu.readTarget(target)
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
        return
    }

    let cover = expect createCover(gpu, CoverFragment)
    defer gpu.destroyPipeline(cover)
    let desc = ComputePipelineDesc{shaders: {glslCompute: "#version 450\nlayout(local_size_x = 1) in;\nvoid main() {}", name: "test.DeferredCompute"}}

    // Install a prepared job with an explicit barrier before it enters the compiler.
    device.waitForShaderCooks()
    Swag.require(not device.preparedQueued)
    device.preparedQueued = true
    let job = unwrap device.queueComputePipeline(desc)
    job.started = true
    device.preparedQueued = false
    var gate = Sync.Event.create()
    var timedOut: Swag.AtomicFlag
    job.work.submit(func|job, ref gate, ref timedOut|()
    {
        if not (expect gate.waitFor(5_000_ms))
        {
            discard timedOut.raise()
        }

        job.run()
    },
                    .Background)

    scope
    {
        defer
        {
            gate.signal()
            job.work.wait()
        }

        let before = device.stats()
        Swag.require(not device.adoptCompute(desc).isValid())
        Swag.require((expect drawCover(gpu, cover)).g > 250)
        let after = device.stats()
        Swag.require(not timedOut.isRaised())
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
    device.swapCooked()
    let before  = device.stats().blockingCompiles
    let missing = PipelineCache.Missing
    let indexed = expect renderer.cameraMeshPipelines(depth, shading, missing, missing)
    Swag.require(indexed.depth == missing and indexed.shading == missing)
    device.waitForShaderCooks()
    device.swapCooked()
    let meshed = expect renderer.cameraMeshPipelines(depth, shading, missing, missing)
    Swag.require(meshed.depth != missing and meshed.shading != missing)
    Swag.require(device.stats().blockingCompiles == before)
}

// Exact material cooks can enter the worker pool while another background task is running.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu:  IDevice = device
    var gate          = Sync.Event.create()
    var entered       = Sync.Event.create()
    var held: Swag.Work
    held.submit(func|ref gate, ref entered|()
    {
        entered.signal()
        discard expect gate.waitFor(5_000_ms)
    },
                .Background)
    defer
    {
        gate.signal()
        held.wait()
    }

    Swag.require(expect entered.waitFor(5_000_ms))

    let desc = PipelineDesc{shaders: {CoverVertex, CoverFragment, name: "test.MaterialCookAdmission"},
                            pushConstantBytes: 16, cullMode: .None, depthTest: false, attachments: {samples: 1}}
    let material = expect device.queueMaterialPipeline(desc)
    defer gpu.destroyPipeline(material)
    let work = ref device.cookJobs[0].compile
    for 500 where not (work.isPending() or work.isDone())
    {
        Threading.Thread.sleep(1_ms)
    }

    Swag.require(held.isPending())
    Swag.require(work.isPending() or work.isDone())
    gate.signal()
    device.waitForShaderCooks()
    device.swapCooked()
    let before = device.stats()
    Swag.require(expect device.materialPipelineReady(material))
    Swag.require((expect drawCover(gpu, material)).g > 250)
    let after = device.stats()
    Swag.require(after.blockingCompiles == before.blockingCompiles and
                 after.awaitedPipelines == before.awaitedPipelines and
                 after.variantMisses == before.variantMisses)
}

// Block the exact material dispatcher before uploading. The neutral worker
// must make the scene drawable without running any shader cook on the frame.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let cache = freshDirectory("first-material")
    let empty = freshDirectory("first-baked")
    let all: [2] String = [cache, empty]
    defer deleteDirectories(all)
    let gpu = expect VulkanDevice.open({validation: true, cacheDirectory: cache, bakedShaders: empty, shaderFallbacks: true})
    defer closeTestDevice(gpu)
    var renderer = expect Renderer.create(gpu, {quality: .Reference, deferMaterialPipelines: true})
    gpu.waitForShaderCooks()
    var gate = Sync.Event.create()
    var timedOut:   Swag.AtomicFlag
    var exactQueue: Swag.Work
    exactQueue.submit(func|ref gate, ref timedOut|()
    {
        if not (expect gate.waitFor(15_000_ms))
        {
            discard timedOut.raise()
        }
    },
                      .Background,
                      ref gpu.cookDispatcher)
    defer
    {
        gate.signal()
        exactQueue.wait()
    }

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
    var baseQueue: Swag.Work
    baseQueue.submit(func||() {}, .Background, ref gpu.baseCookThread)
    baseQueue.wait()
    gpu.swapCooked()
    expect renderer.render(ref world, camera, target, {0, 0, 1, 1})
    let image  = expect device.readTarget(target)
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

    Swag.require(not timedOut.isRaised() and exactQueue.isPending())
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
    let device = expect VulkanDevice.open({validation: true, cacheDirectory: cache, bakedShaders: empty, shaderFallbacks: true})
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
    Swag.require(scene.meshes[0].primitives[0].deferred.recipe.dracoDecoder != null)

    var renderer = expect Renderer.create(gpu, {quality: .High, deferMaterialPipelines: true, streamOnUpload: false})
    let before   = device.stats().blockingCompiles
    expect renderer.upload(ref scene)
    device.waitForShaderCooks()
    device.swapCooked()
    let primitive = ref renderer.primitives[0]
    Swag.require(not primitive.indexCount)
    for visibility in [false, true]
    {
        renderer.visibilityFrame     = visibility
        renderer.visibilityInGBuffer = visibility
        let pipelines = expect renderer.cameraPipelines(primitive, false, false, false, true, false)
        Swag.require(expect renderer.cameraPipelinesReady(pipelines),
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
        let gpu = expect VulkanDevice.open({validation: true, cacheDirectory: cache, bakedShaders: empty, shaderFallbacks: false})
        defer closeTestDevice(gpu)
        var renderer = expect Renderer.create(gpu, {quality: .Reference, deferMaterialPipelines: true})
        renderer.settings.setQuality(.High)
        expect renderer.upload(ref scene)
        gpu.waitForShaderCooks()
        let before = gpu.stats()
        Swag.require(before.preparedPipelines != 0)
        drawFrames(gpu, ref renderer, ref scene)
        let after = gpu.stats()
        Swag.require(after.blockingCompiles == before.blockingCompiles)
        Swag.require(after.awaitedPipelines == before.awaitedPipelines)
        Swag.require(after.adoptedPipelines > before.adoptedPipelines)
    }

    let gpu = expect VulkanDevice.open({validation: true, cacheDirectory: cache, bakedShaders: empty, shaderFallbacks: false})
    defer closeTestDevice(gpu)
    var renderer = expect Renderer.create(gpu, {quality: .Reference, deferMaterialPipelines: true})
    renderer.settings.setQuality(.High)
    expect renderer.upload(ref scene)
    drawFrames(gpu, ref renderer, ref scene)
    gpu.waitForShaderCooks()
    Swag.require(gpu.stats().shaderCompiles == 0)
    Swag.require(gpu.stats().blockingCompiles == 0)
}
