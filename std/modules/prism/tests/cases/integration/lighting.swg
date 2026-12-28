#global private

using Core, Core.Math

// Push constants of the shaders of these tests: descriptor indices and one value.
struct LightingConstants
{
    first:  u32
    second: u32
    third:  u32
    fourth: u32
}

struct RayQueryConstants
{
    topAddress:  [2] u32
    resultIndex: u32
}

// Stores a gradient into a 16-bit float storage texture and a count into an integer one.
const StoreCompute = #run testStage("storeTexels", """
    struct TestPush
    {
        first:  u32
        second: u32
        third:  u32
        fourth: u32
    }

    #[Swag.Shader(.Compute), Swag.Workgroup(4, 4)]
    func storeTexels(push: TestPush)
    {
        let at    = cast(S32x2, Swag.Gpu.globalInvocationId().xy)
        let place = cast(F32x2, at)
        Swag.Gpu.store(imageAt!{.Rgba16F}(push.first), at, [place.x * 0.25, place.y * 0.25, 0.5, 1])
        Swag.Gpu.store(imageAt!{.R32F}(push.second), at, splat4(place.y * 4 + place.x + 100))
    }
    """)

// Loads one texel of a texture without a sampler.
const FetchFragment = #run testStage("fetchOne", """
    struct TestPush
    {
        first:  u32
        second: u32
        third:  u32
        fourth: u32
    }

    #[Swag.Shader(.Fragment)]
    func fetchOne(push: TestPush)->F32x4 => fetchTexel(push.first, [cast(s32, push.second), cast(s32, push.third)])
    """)

// Fills a storage texture with one value.
const FillCompute = #run testStage("fillImage", """
    struct TestPush
    {
        first:  u32
        second: u32
        third:  u32
        fourth: u32
    }

    #[Swag.Shader(.Compute), Swag.Workgroup(8, 8)]
    func fillImage(push: TestPush)
    {
        Swag.Gpu.store(imageAt!{.Rgba16F}(push.first), cast(S32x2, Swag.Gpu.globalInvocationId().xy), splat4(cast(f32, push.second)))
    }
    """)

// Copies a sampled texture into a storage texture.
const CopyCompute = #run testStage("copyTexture", """
    struct TestPush
    {
        first:  u32
        second: u32
        third:  u32
        fourth: u32
    }

    #[Swag.Shader(.Compute), Swag.Workgroup(8, 8)]
    func copyTexture(push: TestPush)
    {
        let at = cast(S32x2, Swag.Gpu.globalInvocationId().xy)
        Swag.Gpu.store(imageAt!{.Rgba16F}(push.first), at, fetchTexel(push.second, at))
    }
    """)

// Writes a color to output zero and a value to output one.
const TwoOutputsFragment = #run testStage("paintTwo", """
    struct TwoColors
    {
        color: F32x4
        extra: F32x4
    }

    #[Swag.Shader(.Fragment)]
    func paintTwo()->TwoColors => {[0, 1, 0, 1], [0.25, 0.75, 0, 1]}
    """)

// Reads color image one of a target and its depth image at the center.
const ResolveFragment = #run testStage("sampleDepth", """
    struct TestPush
    {
        first:  u32
        second: u32
        third:  u32
        fourth: u32
    }

    #[Swag.Shader(.Fragment)]
    func sampleDepth(push: TestPush)->F32x4
    {
        let extra = sampleTexture(push.first, push.third, [0.5, 0.5])
        return [extra.x, extra.y, sampleTexture(push.second, push.third, [0.5, 0.5]).x, 1]
    }
    """)

// Samples a slice of a 3D texture, or a layer of a 2D array, by its push constants.
const VolumeFragment = #run testStage("sampleSlice", """
    struct TestPush
    {
        first:  u32
        second: u32
        third:  u32
        fourth: u32
    }

    #[Swag.Shader(.Fragment)]
    func sampleSlice(push: TestPush)->F32x4
    {
        let slice   = cast(f32, push.third)
        let sampler = samplerAt(push.second)
        if push.fourth != 0
        {
            return Swag.Gpu.sampleLevel(Swag.Gpu.texture2DArray(TableSet, TextureTable, push.first), sampler, cast(F32x3, [0.5, 0.5, slice]), 0)
        }

        return Swag.Gpu.sampleLevel(Swag.Gpu.texture3D(TableSet, TextureTable, push.first), sampler, cast(F32x3, [0.5, 0.5, (slice + 0.5) / 4]), 0)
    }
    """)

// Traces two rays along +z: one through the triangle of the scene, one beside it. Each writes its
// distance, the custom index of the instance hit and the barycentrics of the hit, or -1.
const TraceCompute = #run testStage("traceTwo", """
    struct RayPush
    {
        top:    U32x2
        result: u32
    }

    #[Swag.Shader(.Compute), Swag.Workgroup(2)]
    func traceTwo(push: RayPush)
    {
        let ray = Swag.Gpu.globalInvocationId().x
        let origin: F32x3 = ray == 0 ? [0.25, 0.25, -1] : [5, 5, -1]
        var query: Swag.Gpu.RayQuery
        Swag.Gpu.startRay(ref query, cast(u64, push.top.x) | (cast(u64, push.top.y) << 32), .Opaque, 0xFF, origin, 0, [0, 0, 1], 100)
        while Swag.Gpu.nextCandidate(ref query)
        {
        }

        var hit = splat4(-1)
        if Swag.Gpu.hitKind(ref query, .Committed) == .Triangle
        {
            let weights = Swag.Gpu.hitWeights(ref query, .Committed)
            hit = [Swag.Gpu.hitDistance(ref query, .Committed), cast(f32, Swag.Gpu.hitCustomIndex(ref query, .Committed)), weights.x, weights.y]
        }

        writableAt!{F32x4}(push.result)[ray] = hit
    }
    """)

// Draws a full screen triangle with `pipeline` into a 1 by 1 texture and returns its texel.
func drawTexel(gpu: IDevice, pipeline: PipelineHandle, constants: LightingConstants)->Vector4
{
    let output = expect gpu.createTexture({width: 1, height: 1, format: .Rgba32Float, mipmaps: false, renderable: true}, [])
    defer gpu.destroyTexture(output)
    var commands: CommandList
    commands.barrier(Barrier.ofTexture(output, .ShaderRead, .ColorTarget))
    commands.beginTexturePass({output}, {0, 0, 0, 0})
    commands.setPipeline(pipeline)
    commands.setPushConstants(constants)
    commands.draw(3)
    commands.endPass()
    commands.barrier(Barrier.ofTexture(output, .ColorTarget, .ShaderRead))
    discard expect submitList(gpu, ref commands)
    return texelAt(expect Prism.readTexture(gpu, {output}), 0, 0)
}

// Returns a pipeline drawing `fragment` over a full screen triangle into a 32-bit float texture.
func texelPipeline(gpu: IDevice, fragment: string)->PipelineHandle
{
    return expect gpu.createPipeline({shaders: {CoverScreenSwag, fragment, name: "test.CoverScreenSwag"},
                                      cullMode: .None,
                                      depthTest: false,
                                      pushConstantBytes: cast(u32, #sizeof(LightingConstants)),
                                      attachments: {color: .Rgba32Float, samples: 1, depth: false}})
}

// Requires `actual` to equal `expected` within a small tolerance.
func requireNear(actual, expected: Vector4)
{
    if Math.abs(actual.x - expected.x) > 0.002 or
       Math.abs(actual.y - expected.y) > 0.002 or
       Math.abs(actual.z - expected.z) > 0.002 or
       Math.abs(actual.w - expected.w) > 0.002
    {
        Console.printf("texel % % % % expected % % % %\n", actual.x, actual.y, actual.z, actual.w, expected.x, expected.y, expected.z, expected.w)
        Swag.require(false, "a texel differs from its expected value")
    }
}

// The device reports the resources of the lighting it has: 3D textures, 2D arrays, sampled depth
// and four color images everywhere Vulkan 1.3 runs, storage textures and ray queries where the
// driver offers them.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let features     = gpu.features()
    Console.printf("prism lighting: storage textures %, ray queries %, color images %, storage table %, structure table %\n",
                   features.storageTextures,
                   features.rayQuery,
                   features.maxColorImages,
                   features.maxBindlessStorageTextures,
                   features.maxBindlessAccelerationStructures)
    Swag.require(features.volumeTextures and features.arrayTextures and features.sampledDepth)
    Swag.require(features.maxColorImages >= 1 and features.maxColorImages <= MaxColorImages)
    Swag.require(features.storageTextures == (features.maxBindlessStorageTextures > 0))
    Swag.require(features.rayQuery == (features.maxBindlessAccelerationStructures > 0))
}

// A compute shader stores into a float and an integer storage texture through their descriptors,
// between explicit barriers, and the texels read back. A fragment shader then loads the float
// texture through its sampled descriptor, in the state the barriers left it.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().storageTextures
    {
        requireError(try gpu.createTexture({width: 4, height: 4, format: .Rgba16Float, mipmaps: false, storage: true}, []))
        return
    }

    let gradient      = expect gpu.createTexture({width: 4, height: 4, format: .Rgba16Float, mipmaps: false, storage: true}, [])
    let counts        = expect gpu.createTexture({width: 4, height: 4, format: .R32Float, mipmaps: false, storage: true}, [])
    let gradientEntry = expect gpu.createStorageTextureDescriptor(gradient, 0)
    let countEntry    = expect gpu.createStorageTextureDescriptor(counts, 0)
    Swag.require(gradientEntry.kind == .StorageTexture and countEntry.index != gradientEntry.index)
    let store = expect gpu.createComputePipeline({shaders: {compute: StoreCompute, name: "test.StoreCompute"}, pushConstantBytes: cast(u32, #sizeof(LightingConstants))})

    var commands: CommandList
    commands.barrier(Barrier.ofTexture(gradient, .ShaderRead, .ShaderWrite))
    commands.barrier(Barrier.ofTexture(counts, .ShaderRead, .ShaderWrite))
    commands.setPipeline(store)
    commands.setPushConstants(LightingConstants{gradientEntry.index, countEntry.index})
    commands.dispatch(1)
    commands.barrier(Barrier.ofTexture(gradient, .ShaderWrite, .ShaderRead))
    commands.barrier(Barrier.ofTexture(counts, .ShaderWrite, .ShaderRead))
    discard expect submitList(gpu, ref commands)
    Swag.require(device.stats().stateMismatches == 0)

    let stored  = expect Prism.readTexture(gpu, {gradient})
    let counted = expect Prism.readTexture(gpu, {counts})
    for row in 4
    {
        for x in 4
        {
            requireTexel(stored, cast(s32, x), cast(s32, row), {cast(f32, x) * 0.25, cast(f32, row) * 0.25, 0.5, 1})
            requireTexel(counted, cast(s32, x), cast(s32, row), {cast(f32, row * 4 + x + 100), 0, 0, 1})
        }
    }

    let sampled = expect gpu.createTextureDescriptor(gradient)
    let fetch   = texelPipeline(gpu, FetchFragment)
    requireNear(drawTexel(gpu, fetch, {sampled.index, 3, 1}), {0.75, 0.25, 0.5, 1})

    gpu.destroyDescriptor(sampled)
    gpu.destroyDescriptor(gradientEntry)
    gpu.destroyDescriptor(countEntry)
}

// A storage texture is filled, sampled, filled again and sampled again in one command list. The
// second sample reads the second value in every texel: the barrier between the write and the read
// drops what the texture caches kept from the first sample.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().storageTextures
    {
        reportSkippedCase()
        return
    }

    const Size   = 256_u32
    const Groups = Size / 8
    let desc      = TextureDesc{width: Size, height: Size, format: .Rgba16Float, mipmaps: false, storage: true}
    let filled    = expect gpu.createTexture(desc, [])
    let copied    = expect gpu.createTexture(desc, [])
    let fillEntry = expect gpu.createStorageTextureDescriptor(filled, 0)
    let copyEntry = expect gpu.createStorageTextureDescriptor(copied, 0)
    let sampled   = expect gpu.createTextureDescriptor(filled)
    let pushBytes = cast(u32, #sizeof(LightingConstants))
    let fill      = expect gpu.createComputePipeline({shaders: {compute: FillCompute, name: "test.FillCompute"}, pushConstantBytes: pushBytes})
    let copy      = expect gpu.createComputePipeline({shaders: {compute: CopyCompute, name: "test.CopyCompute"}, pushConstantBytes: pushBytes})

    var stale = 0
    for _ in 8
    {
        var commands: CommandList
        for value in 1_u32 to 2
        {
            commands.barrier(Barrier.ofTexture(filled, .ShaderRead, .ShaderWrite))
            commands.setPipeline(fill)
            commands.setPushConstants(LightingConstants{fillEntry.index, value})
            commands.dispatch(Groups, Groups)
            commands.barriers([Barrier.ofTexture(filled, .ShaderWrite, .ShaderRead), Barrier.ofTexture(copied, .ShaderRead, .ShaderWrite)])
            commands.setPipeline(copy)
            commands.setPushConstants(LightingConstants{copyEntry.index, sampled.index})
            commands.dispatch(Groups, Groups)
            commands.barrier(Barrier.ofTexture(copied, .ShaderWrite, .ShaderRead))
        }

        discard expect submitList(gpu, ref commands)
        let image = expect Prism.readTexture(gpu, {copied})
        for row in Size
        {
            for x in Size where texelAt(image, cast(s32, x), cast(s32, row)).x != 2
            {
                stale += 1
            }
        }
    }

    Swag.require(stale == 0, Format.toString("% texels keep the value sampled before the last write", stale))
    gpu.destroyDescriptor(sampled)
    gpu.destroyDescriptor(fillEntry)
    gpu.destroyDescriptor(copyEntry)
}

// One pass draws two outputs into two textures, and another into the two color images of a
// target whose depth image is sampled; a later pass reads color image one and the depth through
// their descriptors after explicit barriers.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if gpu.features().maxColorImages < 2
    {
        requireError(try gpu.createTarget({width: 4, height: 4, colorCount: 2}))
        return
    }

    let extraColors: [3] TextureFormat = [.Rg16Float, .Rgba8, .Rgba8]
    let twoOutputs = expect gpu.createPipeline({shaders: {CoverScreenSwag, TwoOutputsFragment, name: "test.TwoOutputsFragment"},
                                                cullMode: .None,
                                                depthTest: false,
                                                attachments: {color: .Rgba8, samples: 1, depth: false, colorCount: 2, extraColors: extraColors}})

    // Two textures, one view each.
    let first  = expect gpu.createTexture({width: 2, height: 2, format: .Rgba8, mipmaps: false, renderable: true}, [])
    let second = expect gpu.createTexture({width: 2, height: 2, format: .Rg16Float, mipmaps: false, renderable: true}, [])
    let views:    [2] TextureView = [{first}, {second}]
    var commands: CommandList
    commands.barriers([Barrier.ofTexture(first, .ShaderRead, .ColorTarget), Barrier.ofTexture(second, .ShaderRead, .ColorTarget)])
    commands.beginTexturePass(views, {0, 0, 0, 0})
    commands.setPipeline(twoOutputs)
    commands.draw(3)
    commands.endPass()
    commands.barriers([Barrier.ofTexture(first, .ColorTarget, .ShaderRead), Barrier.ofTexture(second, .ColorTarget, .ShaderRead)])
    discard expect submitList(gpu, ref commands)
    requireTexel(expect Prism.readTexture(gpu, {first}), 1, 1, {0, 1, 0, 1})
    requireTexel(expect Prism.readTexture(gpu, {second}), 0, 1, {0.25, 0.75, 0, 1})

    // A target of two color images and a sampled depth image, drawn at depth one half.
    let target      = expect gpu.createTarget({width: 4, height: 4, format: .Rgba8, sampled: true, colorCount: 2, extraFormats: extraColors, sampledDepth: true})
    let depthTested = expect gpu.createPipeline({shaders: {CoverScreenSwag, TwoOutputsFragment, name: "test.TwoOutputsFragment"},
                                                 cullMode: .None,
                                                 attachments: {color: .Rgba8, samples: 1, colorCount: 2, extraColors: extraColors}})
    let colorEntry   = expect gpu.createTargetColorDescriptor(target, 1)
    let depthEntry   = expect gpu.createTargetDepthDescriptor(target)
    let sampler      = expect gpu.createSampler({magFilter: .Nearest, minFilter: .Nearest, mipFilter: .None})
    let samplerEntry = expect gpu.createSamplerDescriptor(sampler)
    let resolve      = texelPipeline(gpu, ResolveFragment)
    let output       = expect gpu.createTexture({width: 1, height: 1, format: .Rgba32Float, mipmaps: false, renderable: true}, [])

    commands.clear()
    commands.beginPass(target, {0, 0, 0, 1})
    commands.setPipeline(depthTested)
    commands.draw(3)
    commands.endPass()
    commands.barrier(Barrier.ofTarget(target, .Color, .ColorTarget, .ShaderRead))
    commands.barrier(Barrier.ofTarget(target, .Depth, .DepthWrite, .DepthRead))
    commands.barrier(Barrier.ofTexture(output, .ShaderRead, .ColorTarget))
    commands.beginTexturePass({output}, {0, 0, 0, 0})
    commands.setPipeline(resolve)
    commands.setPushConstants(LightingConstants{colorEntry.index, depthEntry.index, samplerEntry.index})
    commands.draw(3)
    commands.endPass()
    commands.barrier(Barrier.ofTexture(output, .ColorTarget, .ShaderRead))
    commands.barrier(Barrier.ofTarget(target, .Color, .ShaderRead, .ColorTarget))
    commands.barrier(Barrier.ofTarget(target, .Depth, .DepthRead, .DepthWrite))
    discard expect submitList(gpu, ref commands)
    Swag.require(device.stats().stateMismatches == 0)

    requireTexel(expect Prism.readTexture(gpu, {output}), 0, 0, {0.25, 0.75, 0.5, 1})
    Swag.require((expect Prism.readTarget(gpu, target)).pixelColor(2, 2).argb == Pixel.Argb.Lime)

    gpu.destroyDescriptor(colorEntry)
    gpu.destroyDescriptor(depthEntry)
    gpu.destroyDescriptor(samplerEntry)
}

// A 3D texture and a 2D array are sampled by slice and layer, and read back by slice and layer;
// a write replaces one layer of the array.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device

    // Four slices of one texel: red, green, blue and white.
    let slices: [16] u8 = [255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 255, 255, 255, 255]
    let volume          = expect gpu.createTexture({width: 1, height: 1, depth: 4, format: .Rgba8, mipmaps: false, dimension: .Texture3D}, slices)
    let layers          = expect gpu.createTexture({width: 1, height: 1, layers: 3, format: .Rgba8, mipmaps: false, dimension: .Array2D}, slices[0 until 12])
    let volumeEntry     = expect gpu.createTextureDescriptor(volume)
    let layersEntry     = expect gpu.createTextureDescriptor(layers)
    let sampler         = expect gpu.createSampler({magFilter: .Nearest, minFilter: .Nearest, mipFilter: .None, addressU: .ClampToEdge, addressV: .ClampToEdge, addressW: .ClampToEdge})
    let samplerEntry    = expect gpu.createSamplerDescriptor(sampler)
    let sample          = texelPipeline(gpu, VolumeFragment)

    requireNear(drawTexel(gpu, sample, {volumeEntry.index, samplerEntry.index, 1, 0}), {0, 1, 0, 1})
    requireNear(drawTexel(gpu, sample, {volumeEntry.index, samplerEntry.index, 3, 0}), {1, 1, 1, 1})
    requireNear(drawTexel(gpu, sample, {layersEntry.index, samplerEntry.index, 2, 1}), {0, 0, 1, 1})
    requireTexel(expect Prism.readTexture(gpu, {volume, 0, 0, 2}), 0, 0, {0, 0, 1, 1})
    requireTexel(expect Prism.readTexture(gpu, {layers, 0, 0, 1}), 0, 0, {0, 1, 0, 1})

    let white: [4] u8 = [255, 255, 255, 255]
    expect gpu.writeTexture({layers, 0, 0, 1}, white)
    requireNear(drawTexel(gpu, sample, {layersEntry.index, samplerEntry.index, 1, 1}), {1, 1, 1, 1})
    requireNear(drawTexel(gpu, sample, {layersEntry.index, samplerEntry.index, 0, 1}), {1, 0, 0, 1})

    // A view past the slices or the layers is refused.
    requireError(try Prism.readTexture(gpu, {layers, 0, 0, 3}))

    gpu.destroyDescriptor(volumeEntry)
    gpu.destroyDescriptor(layersEntry)
    gpu.destroyDescriptor(samplerEntry)
}

// A bottom level holds one triangle and a top level one instance of it: a ray query finds the
// triangle at distance one with the instance's custom index, and misses beside it. Moving the
// instance and updating the top level in a second list moves the hit.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().rayQuery
    {
        requireError(try gpu.createAccelerationStructure({level: .Top, maxInstances: 1}))
        return
    }

    let positions:  [9] f32 = [0, 0, 0, 1, 0, 0, 0, 1, 0]
    let indices:    [3] u32 = [0, 1, 2]
    let vertices            = expect gpu.createBuffer(BufferDesc{size: 36, usage: .AccelerationInput}, Swag.makeSlice(cast([*] const u8, ref positions[0]), 36))
    let triangles           = expect gpu.createBuffer(BufferDesc{size: 12, usage: .AccelerationInput}, Swag.makeSlice(cast([*] const u8, ref indices[0]), 12))
    let geometries: [1] AccelerationGeometry = [{vertexBuffer: vertices, vertexCount: 3, indexBuffer: triangles, indexCount: 3}]
    let bottom              = expect gpu.createAccelerationStructure({level: .Bottom, geometries: geometries})
    Swag.require(gpu.accelerationStructureAddress(bottom) != 0)

    let instances = expect gpu.createBuffer(BufferDesc{size: 64, usage: .AccelerationInput, memory: .Upload}, [])

    func place(gpu: IDevice, instances: BufferHandle, bottom: AccelerationStructureHandle, offset: Vector3)
    {
        let instance = AccelerationInstance.from(Matrix4x4.createTranslation(offset), gpu.accelerationStructureAddress(bottom), 7)
        var bytes    = expect gpu.mapBuffer(instances)
        Memory.copy(bytes.buffer, ref instance, 64)
        expect gpu.flushBuffer(instances, 0, 64)
    }

    place(gpu, instances, bottom, {0, 0, 0})
    let top     = expect gpu.createAccelerationStructure({level: .Top, instanceBuffer: instances, maxInstances: 1, allowUpdate: true})
    let address = gpu.accelerationStructureAddress(top)
    Swag.require(address != 0)

    let initial: [2] Vector4 = [{-99, -99, -99, -99}, {-99, -99, -99, -99}]
    let results     = expect gpu.createBuffer(BufferDesc{size: 32, usage: .Storage | .CopySource}, Swag.makeSlice(cast([*] const u8, ref initial[0]), 32))
    let readback    = expect gpu.createBuffer(BufferDesc{size: 32, usage: .CopyDest, memory: .Readback}, [])
    let resultEntry = expect gpu.createBufferDescriptor(results, 0, 0)
    let trace       = expect gpu.createComputePipeline({shaders: {compute: TraceCompute, name: "test.TraceCompute"}, pushConstantBytes: cast(u32, #sizeof(RayQueryConstants))})
    let tracePush   = RayQueryConstants{[cast(u32, address & 0xFFFFFFFF), cast(u32, address >> 32)], resultEntry.index}

    // Submits `commands`, waits for them, and returns the two hits the trace wrote.
    func traceHits(gpu: IDevice, commands: *const CommandList, readback: BufferHandle)->[2] Vector4
    {
        let lists: [1] *const CommandList = [commands]
        expect gpu.wait(expect gpu.submit(SubmitDesc{lists: lists}))
        expect gpu.invalidateBuffer(readback, 0, 32)
        let bytes = expect gpu.mapBuffer(readback)
        var result: [2] Vector4
        Memory.copy(ref result, bytes.buffer, 32)
        return result
    }

    // One list builds both levels, then traces.
    var commands: CommandList
    commands.barriers([Barrier.ofBuffer(vertices, .AnyRead, .AccelerationInput),
                       Barrier.ofBuffer(triangles, .AnyRead, .AccelerationInput),
                       Barrier.ofAccelerationStructure(bottom, .AccelerationRead, .AccelerationWrite)])
    commands.buildAccelerationStructure(bottom)
    commands.barriers([Barrier.ofAccelerationStructure(bottom, .AccelerationWrite, .AccelerationRead),
                       Barrier.ofBuffer(instances, .AnyRead, .AccelerationInput),
                       Barrier.ofAccelerationStructure(top, .AccelerationRead, .AccelerationWrite)])
    commands.buildAccelerationStructure(top)
    commands.barriers([Barrier.ofAccelerationStructure(top, .AccelerationWrite, .AccelerationRead),
                       Barrier.ofBuffer(vertices, .AccelerationInput, .AnyRead),
                       Barrier.ofBuffer(triangles, .AccelerationInput, .AnyRead),
                       Barrier.ofBuffer(instances, .AccelerationInput, .AnyRead),
                       Barrier.ofBuffer(results, .AnyRead, .ShaderWrite)])
    commands.setPipeline(trace)
    commands.setPushConstants(tracePush)
    commands.dispatch(1)
    commands.barrier(Barrier.ofBuffer(results, .ShaderWrite, .CopySource))
    commands.copyBuffer(results, 0, readback, 0, 32)
    commands.barrier(Barrier.ofBuffer(results, .CopySource, .AnyRead))
    var found = traceHits(gpu, ref commands, readback)
    requireNear(found[0], {1, 7, 0.25, 0.25})
    requireNear(found[1], {-1, -1, -1, -1})

    // Restore both levels to new addresses and trace the same triangle without building either.
    let original: [2] AccelerationStructureHandle = [bottom, top]
    var blobs = expect device.serializeAcceleration(original)
    let restoredBottom = expect gpu.createAccelerationStructure({level: .Bottom, geometries: geometries})
    defer gpu.destroyAccelerationStructure(restoredBottom)
    let restoredTop = expect gpu.createAccelerationStructure({level: .Top, instanceBuffer: instances, maxInstances: 1, allowUpdate: true})
    defer gpu.destroyAccelerationStructure(restoredTop)
    let restored: [2] AccelerationStructureHandle = [restoredBottom, restoredTop]
    let restoredAddress = gpu.accelerationStructureAddress(restoredTop)
    Swag.require(restoredAddress != address and gpu.accelerationStructureAddress(restoredBottom) != gpu.accelerationStructureAddress(bottom))
    let data: [2] [..] const u8 = [blobs[0].toSlice(), blobs[1].toSlice()]
    let topData = blobs[1].toSlice()
    const FirstChildIndex = 56_u64
    let child = Gpu.accelerationWord(topData, FirstChildIndex)
    let invalidChild = 2_u64
    Memory.copy(topData.buffer + FirstChildIndex, ref invalidChild, #sizeof(u64))
    requireError(try device.deserializeAcceleration(restored, data))
    Memory.copy(topData.buffer + FirstChildIndex, ref child, #sizeof(u64))
    expect device.deserializeAcceleration(restored, data)

    commands.clear()
    commands.barrier(Barrier.ofBuffer(results, .AnyRead, .ShaderWrite))
    commands.setPipeline(trace)
    commands.setPushConstants(RayQueryConstants{[cast(u32, restoredAddress & 0xFFFFFFFF), cast(u32, restoredAddress >> 32)], resultEntry.index})
    commands.dispatch(1)
    commands.barrier(Barrier.ofBuffer(results, .ShaderWrite, .CopySource))
    commands.copyBuffer(results, 0, readback, 0, 32)
    commands.barrier(Barrier.ofBuffer(results, .CopySource, .AnyRead))
    found = traceHits(gpu, ref commands, readback)
    requireNear(found[0], {1, 7, 0.25, 0.25})
    requireNear(found[1], {-1, -1, -1, -1})

    // The instance moves two units away; a list updates the top level and traces again.
    place(gpu, instances, bottom, {0, 0, 2})
    commands.clear()
    commands.barrier(Barrier.ofBuffer(instances, .AnyRead, .AccelerationInput))
    commands.barrier(Barrier.ofAccelerationStructure(top, .AccelerationRead, .AccelerationWrite))
    commands.updateAccelerationStructure(top)
    commands.barrier(Barrier.ofAccelerationStructure(top, .AccelerationWrite, .AccelerationRead))
    commands.barrier(Barrier.ofBuffer(instances, .AccelerationInput, .AnyRead))
    commands.barrier(Barrier.ofBuffer(results, .AnyRead, .ShaderWrite))
    commands.setPipeline(trace)
    commands.setPushConstants(tracePush)
    commands.dispatch(1)
    commands.barrier(Barrier.ofBuffer(results, .ShaderWrite, .CopySource))
    commands.copyBuffer(results, 0, readback, 0, 32)
    commands.barrier(Barrier.ofBuffer(results, .CopySource, .AnyRead))
    found = traceHits(gpu, ref commands, readback)
    Swag.require(device.stats().stateMismatches == 0)
    requireNear(found[0], {3, 7, 0.25, 0.25})
    requireNear(found[1], {-1, -1, -1, -1})

    gpu.destroyDescriptor(resultEntry)
    gpu.destroyAccelerationStructure(top)
    gpu.destroyAccelerationStructure(bottom)
}
