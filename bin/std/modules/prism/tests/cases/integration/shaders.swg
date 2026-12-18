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

// Builds the textured square scene with a red image.
func redSquare()->Prism.Scene
{
    var result      = texturedSquare(Prism.Sampler{})
    let red: [4] u8 = [255, 0, 0, 255]
    result.images.add(Pixel.Image.create(1, 1, .RGBA8, red))
    return result
}

// Returns whether the center of `frame` shows the red texture.
func showsTexture(frame: Pixel.Image)->bool
{
    let center = frame.pixelColor(32, 32)
    return center.r > 128 and center.g < 64 and center.b < 64
}

// Draws `scene` from the front on blue into a new target and returns the frame.
func drawScene(gpu: IDevice, renderer: *Renderer, scene: *const Prism.Scene, picking = false)->Pixel.Image fail
{
    var world: RenderWorld
    world.extract(scene)
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    let target = try gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)
    if picking
    {
        let frame = try renderer.renderPicking(ref world, camera, target, {0, 0, 1, 1})
        Swag.require(frame.hit(32, 32).isValid())
    }
    else
    {
        try renderer.render(ref world, camera, target, {0, 0, 1, 1})
    }

    return try gpu.readTarget(target)
}

// Bakes the shaders of a renderer into the local tier of `cacheDirectory`: its passes, its
// neutral permutations and a frame of `scene`.
func bakeRenderer(cacheDirectory, empty: String, scene: *Prism.Scene)
{
    let gpu = expect VulkanDevice.open({validation: true, cacheDirectory: cacheDirectory, bakedShaders: empty})
    defer closeTestDevice(gpu)
    var renderer = expect Renderer.create(gpu, {quality: .Reference})
    expect renderer.bakeFallbacks()
    expect renderer.upload(scene)
    discard expect drawScene(gpu, ref renderer, scene)
}

// Draws `scene` on a device without a compiler that reads the baked tier `baked`.
func drawWithoutCompiler(cacheDirectory, baked: String, scene: *Prism.Scene)
{
    let gpu = expect VulkanDevice.open({validation: true, cacheDirectory: cacheDirectory, bakedShaders: baked, compileShaders: false})
    defer closeTestDevice(gpu)
    var renderer = expect Renderer.create(gpu, {quality: .Reference})
    expect renderer.upload(scene)
    let frame = expect drawScene(gpu, ref renderer, scene, picking: true)
    Swag.require(frame.pixelColor(32, 32).argb != frame.pixelColor(0, 0).argb)
    Swag.require(showsTexture(frame))
    Swag.require(gpu.stats().fallbackPipelines != 0)
    Swag.require(gpu.stats().shaderCompiles == 0)
}

// Draws `scene` on a device with a compiler that reads the baked tier `baked`, until its own
// shaders are cooked, and returns the fallback pipelines it created.
func drawCooking(cacheDirectory, baked: String, scene: *Prism.Scene)->u32
{
    let gpu = expect VulkanDevice.open({validation: true, cacheDirectory: cacheDirectory, bakedShaders: baked})
    defer closeTestDevice(gpu)
    var renderer = expect Renderer.create(gpu, {quality: .Reference})
    expect renderer.upload(scene)
    let frame = expect drawScene(gpu, ref renderer, scene)
    Swag.require(showsTexture(frame))
    Swag.require(gpu.stats().blockingCompiles == 0)
    let result = gpu.stats().fallbackPipelines
    if result == 0
    {
        Swag.require(gpu.stats().shaderCompiles == 0)
        return result
    }

    // Both the fallback and the specialized pipeline use the texture.
    Swag.require(frame.pixelColor(32, 32).argb != frame.pixelColor(0, 0).argb)
    gpu.waitForShaderCooks()
    let compiles = gpu.stats().shaderCompiles
    Swag.require(compiles != 0)
    var cooked = expect drawScene(gpu, ref renderer, scene)
    for 2 where gpu.stats().pendingPipelines != 0
    {
        gpu.waitForShaderCooks()
        cooked = expect drawScene(gpu, ref renderer, scene)
    }

    Swag.require(gpu.stats().pendingPipelines == 0)
    Swag.require(gpu.stats().swappedPipelines == result)
    Swag.require(gpu.stats().shaderCompiles == compiles)
    Swag.require(gpu.stats().blockingCompiles == 0)
    Swag.require(showsTexture(cooked))
    return result
}

// A baking run creates the renderer, its neutral permutations and a frame of a plain material
// into its local tier: the baked set. A device without a compiler draws a textured material from
// that set with the neutral permutation of its pass, compiling nothing. A device with a compiler
// draws it the same way at once, cooks its own permutation off the frame and swaps it in. Opened
// again, it finds everything.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let baking          = freshDirectory("rendererbake")
    let shipped         = freshDirectory("renderershipped")
    let cooking         = freshDirectory("renderercooking")
    let empty           = freshDirectory("empty")
    let all: [4] String = [baking, shipped, cooking, empty]
    defer deleteDirectories(all)

    var plain = redSquare()
    plain.materials[0] = Prism.Material{unlit: true}
    bakeRenderer(baking, empty, ref plain)

    let baked = shaderTier(baking)
    var scene = redSquare()
    drawWithoutCompiler(shipped, baked, ref scene)
    Swag.require(drawCooking(cooking, baked, ref scene) != 0)
    Swag.require(drawCooking(cooking, baked, ref scene) == 0)
}

// Draws three frames of `scene` into a new target.
func drawFrames(gpu: IDevice, renderer: *Renderer, scene: *const Prism.Scene)
{
    var world: RenderWorld
    world.extract(scene)
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    let target = expect gpu.createTarget({width: 96, height: 64})
    defer gpu.destroyTarget(target)
    for 3
    {
        expect renderer.render(ref world, camera, target, {0, 0, 1, 1})
    }

    discard expect gpu.readTarget(target)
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
