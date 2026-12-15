#global private

using Core, Core.Math

// The push constants of the mesh test pipelines: a color, the buffer table entry of the corners
// of a triangle, and how many mesh workgroups the task stage launches.
struct MeshTestConstants
{
    color:     Vector4
    positions: u32
    halves:    u32
    unused:    [2] u32
}

// One triangle whose clip corners a storage buffer holds, drawn in the pushed color.
const TriangleMesh = """
    #version 450
    layout(local_size_x = 1) in;
    layout(triangles, max_vertices = 3, max_primitives = 1) out;
    PRISM_PUSH_CONSTANTS { vec4 color; uint positions; uint halves; } push;
    PRISM_BUFFER(MeshCorners) { vec4 corners[]; } PRISM_BUFFER_INSTANCE(meshCorners);
    layout(location = 0) out vec4 meshColor[];
    void main()
    {
        SetMeshOutputsEXT(3, 1);
        for (uint corner = 0u; corner < 3u; ++corner)
        {
            gl_MeshVerticesEXT[corner].gl_Position = prismBuffer(meshCorners, push.positions).corners[corner];
            meshColor[corner] = push.color;
        }
        gl_PrimitiveTriangleIndicesEXT[0] = uvec3(0u, 1u, 2u);
    }
    """

// Launches one mesh workgroup per vertical band of the view, as many as the push constants say.
const BandsTask = """
    #version 450
    layout(local_size_x = 1) in;
    PRISM_PUSH_CONSTANTS { vec4 color; uint positions; uint halves; } push;
    taskPayloadSharedEXT uint bandCount;
    void main()
    {
        bandCount = push.halves;
        EmitMeshTasksEXT(push.halves, 1u, 1u);
    }
    """

// Covers band `gl_WorkGroupID.x` of the view with two triangles, red for the first band and lime
// for the others.
const BandsMesh = """
    #version 450
    layout(local_size_x = 4) in;
    layout(triangles, max_vertices = 4, max_primitives = 2) out;
    taskPayloadSharedEXT uint bandCount;
    layout(location = 0) out vec4 meshColor[];
    void main()
    {
        SetMeshOutputsEXT(4, 2);
        uint  corner = gl_LocalInvocationID.x;
        float width  = 2.0 / float(bandCount);
        float x      = -1.0 + width * float(gl_WorkGroupID.x + (corner & 1u));
        float y      = (corner & 2u) != 0u ? 1.0 : -1.0;
        gl_MeshVerticesEXT[corner].gl_Position = vec4(x, y, 0.0, 1.0);
        meshColor[corner] = gl_WorkGroupID.x == 0u ? vec4(1.0, 0.0, 0.0, 1.0) : vec4(0.0, 1.0, 0.0, 1.0);
        if (corner == 0u)
        {
            gl_PrimitiveTriangleIndicesEXT[0] = uvec3(0u, 1u, 2u);
            gl_PrimitiveTriangleIndicesEXT[1] = uvec3(1u, 3u, 2u);
        }
    }
    """

const MeshColorFragment = """
    #version 450
    layout(location = 0) in vec4 meshColor;
    layout(location = 0) out vec4 fragment;
    void main() { fragment = meshColor; }
    """

// Draws into `target` after clearing it to blue, with `record` recording the draw, and returns
// the colors of the left and right quarters of the middle row.
func drawMeshes(gpu: IDevice, target: TargetHandle, pipeline: PipelineHandle, constants: MeshTestConstants, record: func||(*CommandList))->{left: u32, right: u32}
{
    var commands: CommandList
    commands.beginPass(target, {0, 0, 1, 1})
    commands.setPipeline(pipeline)
    commands.setPushConstants(constants)
    record(ref commands)
    commands.endPass()
    discard expect submitList(gpu, ref commands)
    let image = expect gpu.readTarget(target)
    return {image.pixelColor(4, 8).argb, image.pixelColor(12, 8).argb}
}

// A device with mesh shaders reports their limits and draws with task and mesh stages: a mesh
// stage alone reads a storage buffer of the tables, a task stage hands its mesh workgroups a
// payload, and the indirect draws read their grid, and their count, from buffers. A device without
// them refuses a mesh pipeline. The validation layer reports nothing.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let features     = gpu.features()
    if not features.meshShaders
    {
        var error: Swag.Error
        discard catch gpu.createPipeline({shaders: {glslMesh: TriangleMesh, glslFragment: MeshColorFragment}}) into error
        Swag.require(error.value() != null)
        return
    }

    // The forward cluster path draws up to 64 triangles of 192 corners per mesh workgroup.
    Swag.require(features.maxMeshOutputVertices >= 192 and features.maxMeshOutputPrimitives >= 64)
    Swag.require(features.maxMeshWorkGroupInvocations >= 64 and features.maxTaskWorkGroupInvocations >= 32)
    Swag.require(features.maxTaskPayloadBytes >= 1024 and features.maxMeshTaskGroups >= 65535)

    let target = expect gpu.createTarget({width: 16, height: 16})
    defer gpu.destroyTarget(target)
    let corners: [12] f32 = [-1, -1, 0, 1,
                             3, -1, 0, 1,
                             -1, 3, 0, 1]
    let positions = expect gpu.createBuffer(BufferDesc{size: 48, usage: .Storage}, bytesOf(corners))
    defer gpu.destroyBuffer(positions)
    let entry = expect gpu.createBufferDescriptor(positions, 0, 0)
    defer gpu.destroyDescriptor(entry)

    let triangle = expect gpu.createPipeline({shaders: {glslMesh: TriangleMesh, glslFragment: MeshColorFragment},
                                              cullMode: .None,
                                              depthTest: false,
                                              pushConstantBytes: cast(u32, #sizeof(MeshTestConstants))})
    defer gpu.destroyPipeline(triangle)
    let bands = expect gpu.createPipeline({shaders: {glslTask: BandsTask, glslMesh: BandsMesh, glslFragment: MeshColorFragment},
                                           cullMode: .None,
                                           depthTest: false,
                                           pushConstantBytes: cast(u32, #sizeof(MeshTestConstants))})
    defer gpu.destroyPipeline(bands)

    // A mesh pipeline reads no vertex attribute.
    var refused: Swag.Error
    discard catch gpu.createPipeline({shaders: {glslMesh: TriangleMesh, glslFragment: MeshColorFragment},
                                      attributes: [VertexAttribute{location: 0, format: .Float3}]}) into refused
    Swag.require(refused.value() != null)

    // The mesh stage alone covers the view with the triangle of the buffer.
    let yellow = MeshTestConstants{color: {1, 1, 0, 1}, positions: entry.index}
    let direct = drawMeshes(gpu, target, triangle, yellow, func||(commands: *CommandList) { commands.drawMeshTasks(1) })
    Swag.require(direct.left == Pixel.Argb.Yellow and direct.right == Pixel.Argb.Yellow)

    // The task stage launches one mesh workgroup per band.
    var split = yellow
    split.halves = 2
    let halves = drawMeshes(gpu, target, bands, split, func||(commands: *CommandList) { commands.drawMeshTasks(1) })
    Swag.require(halves.left == Pixel.Argb.Red and halves.right == Pixel.Argb.Lime)
    split.halves = 1
    let whole = drawMeshes(gpu, target, bands, split, func||(commands: *CommandList) { commands.drawMeshTasks(1) })
    Swag.require(whole.left == Pixel.Argb.Red and whole.right == Pixel.Argb.Red)

    // Indirect grids, then a count of zero, which draws nothing, and of one.
    let grid: [4] u32 = [1, 1, 1, 0]
    let zero: [1] u32 = [0]
    let one:  [1] u32 = [1]
    let arguments = expect gpu.createBuffer(BufferDesc{size: 16, usage: .Indirect}, Swag.makeSlice(cast([*] const u8, ref grid[0]), 16))
    let none      = expect gpu.createBuffer(BufferDesc{size: 4, usage: .Indirect}, Swag.makeSlice(cast([*] const u8, ref zero[0]), 4))
    let single    = expect gpu.createBuffer(BufferDesc{size: 4, usage: .Indirect}, Swag.makeSlice(cast([*] const u8, ref one[0]), 4))
    defer
    {
        gpu.destroyBuffer(arguments)
        gpu.destroyBuffer(none)
        gpu.destroyBuffer(single)
    }

    split.halves = 2
    let indirect = drawMeshes(gpu, target, bands, split, func|arguments|(commands: *CommandList) { commands.drawMeshTasksIndirect(arguments, 0, 1) })
    Swag.require(indirect.left == Pixel.Argb.Red and indirect.right == Pixel.Argb.Lime)
    let counted = drawMeshes(gpu, target, bands, split, func|arguments, single|(commands: *CommandList) { commands.drawMeshTasksIndirectCount(arguments, 0, single, 0, 1) })
    Swag.require(counted.left == Pixel.Argb.Red and counted.right == Pixel.Argb.Lime)
    let skipped = drawMeshes(gpu, target, bands, split, func|arguments, none|(commands: *CommandList) { commands.drawMeshTasksIndirectCount(arguments, 0, none, 0, 1) })
    Swag.require(skipped.left == Pixel.Argb.Blue and skipped.right == Pixel.Argb.Blue)
}

// Returns a renderer of the deferred waves of `scene` that cooks into `directory` and draws them
// at full detail from their cluster pages, without shadows or screen-space passes, with the
// cluster draws through the mesh stages when `meshShaders` is set.
func clusterRenderer(gpu: IDevice, scene: *const Scene, directory: string, meshShaders: bool)->Renderer
{
    var result = expect Renderer.create(gpu, {cook: {directory: directory, racyWindow: 0}})
    result.settings.toneMapper          = .Clamp
    result.settings.screenSpace.enabled = false
    result.settings.solarSky.enabled    = false
    result.settings.shadows.enabled     = false
    result.settings.meshShaders         = meshShaders
    expect result.upload(scene)
    result.setMeshLevelError(0)
    result.setMeshLevelFade(0)
    return result
}

// Draws one frame of `world` into `target` with `renderer` and returns it, with the draws the
// device recorded for it.
func clusterFrame(device: *VulkanDevice, renderer: *Renderer, world: *const RenderWorld, camera: OrbitCamera, target: TargetHandle)->{image: Pixel.Image, draws: u64}
{
    let gpu: IDevice = device
    let before = device.stats().draws
    expect renderer.render(world, camera, target, {0, 0, 0, 1})
    let draws = device.stats().draws - before
    return {expect gpu.readTarget(target), draws}
}

// The clusters of the waves drawn through the task and mesh stages cover the pixels of their
// indexed draws with the same colors, in fewer draws.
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

    let target = expect gpu.createTarget({width: 96, height: 96})
    defer gpu.destroyTarget(target)
    var files     = documentFiles()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path   = writeWavesDocument(ref files, 144, 0.025)
    let camera = OrbitCamera{target: {0, 0, 0}, distance: 0.12, sceneRadius: 2, pitch: Angle.fromDegrees(75)}
    let scene  = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    var world: RenderWorld
    world.extract(ref scene)

    var indexed = clusterRenderer(gpu, ref scene, directory.toString(), false)
    drawMeshesUntil(ref indexed, ref world, camera, target, func(renderer: *Renderer)->bool => renderer.meshStreamingStats().drawnRegions > 0)
    let expected = clusterFrame(device, ref indexed, ref world, camera, target)

    var meshed = clusterRenderer(gpu, ref scene, directory.toString(), true)
    drawMeshesUntil(ref meshed, ref world, camera, target, func(renderer: *Renderer)->bool => renderer.meshStreamingStats().drawnRegions > 0)
    let drawn = clusterFrame(device, ref meshed, ref world, camera, target)
    Swag.require(meshed.meshPipelines.count() > 0, "no cluster took the mesh stages")
    Swag.require(indexed.meshPipelines.count() == 0)
    Swag.require(meshed.meshStreamingStats().drawnRegions == indexed.meshStreamingStats().drawnRegions)

    var covered, differ = 0_u32
    var largest = 0_s32
    for y in 96
    {
        for x in 96
        {
            let p = expected.image.pixelColor(x, y)
            let q = drawn.image.pixelColor(x, y)
            if p.r or p.g or p.b
            {
                covered += 1
            }

            let distance = Math.max(Math.abs(cast(s32, p.r) - q.r), Math.max(Math.abs(cast(s32, p.g) - q.g), Math.abs(cast(s32, p.b) - q.b)))
            if distance
            {
                differ  += 1
                largest = Math.max(largest, distance)
            }
        }
    }

    Console.printf("mesh clusters: % regions, % pixels covered, % differ by up to %, % draws indexed, % through the mesh stages\n",
                   meshed.meshStreamingStats().drawnRegions,
                   covered,
                   differ,
                   largest,
                   expected.draws,
                   drawn.draws)
    Swag.require(covered > 96 * 96 / 2, "the waves do not cover the view: the test shows nothing")
    Swag.require(differ == 0, "the mesh stages draw other pixels than the indexed draws")
    Swag.require(drawn.draws < expected.draws, "the mesh stages do not merge the cluster draws")
    Swag.require(device.stats().validationMessages == 0)
}

// Returns a renderer of the deferred waves of `scene` whose camera clusters the GPU cuts, at
// `levelError`, drawn through the mesh stages when `meshShaders` is set.
func cutRenderer(gpu: IDevice, scene: *const Scene, directory: string, meshShaders: bool, levelError: f32)->Renderer
{
    var result = expect Renderer.create(gpu, {cook: {directory: directory, racyWindow: 0}})
    result.settings.toneMapper          = .Clamp
    result.settings.screenSpace.enabled = false
    result.settings.solarSky.enabled    = false
    result.settings.shadows.enabled     = false
    result.settings.gpuCulling          = true
    result.settings.meshShaders         = meshShaders
    expect result.upload(scene)
    result.setMeshLevelError(levelError)
    result.setMeshLevelFade(0)
    return result
}

// Draws frames until the GPU cuts clusters and a settled run of frames loads and releases none,
// then four more.
func settleCut(renderer: *Renderer, world: *const RenderWorld, camera: OrbitCamera, target: TargetHandle)
{
    for 100
    {
        drawMeshesUntil(renderer, world, camera, target, func(renderer: *Renderer)->bool => renderer.viewState.gpuCulling.buckets.count > 0)
        let before = renderer.meshStreamingStats()
        drawMeshesUntil(renderer, world, camera, target, func(renderer: *Renderer)->bool => renderer.viewState.gpuCulling.buckets.count > 0)
        let after = renderer.meshStreamingStats()
        if after.loadedRegions == before.loadedRegions and after.releasedRegions == before.releasedRegions
        {
            break
        }
    }

    for 4
    {
        expect renderer.render(world, camera, target, {0, 0, 0, 1})
    }
}

// Returns how many buckets of the GPU cut of the last frame of `renderer` draw through the mesh
// stages.
func meshBuckets(renderer: *const Renderer)->u64
{
    var result = 0_u64
    for bucket in renderer.viewState.gpuCulling.buckets where bucket.meshDepth != PipelineCache.Missing and bucket.meshShading != PipelineCache.Missing
    {
        result += 1
    }

    return result
}

// The clusters the GPU cuts, drawn by the task and mesh stages from the cut's own draws, cover
// the pixels of the cut's indexed indirect draws with the same colors, from up close at full
// detail and from afar, where the cut mixes levels.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().meshShaders or not gpu.features().indirectCount
    {
        return
    }

    let target = expect gpu.createTarget({width: 96, height: 96})
    defer gpu.destroyTarget(target)
    var files     = documentFiles()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path  = writeWavesDocument(ref files, 144, 0.025)
    let scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    var world: RenderWorld
    world.extract(ref scene)

    let cameras: [2] OrbitCamera = [{target: {0, 0, 0}, distance: 0.12, sceneRadius: 2, pitch: Angle.fromDegrees(75)},
                                    {target: {0, 0, 0}, distance: 1.5, sceneRadius: 2, pitch: Angle.fromDegrees(40)}]
    let errors: [2] f32 = [0, 1]
    for camera, index in cameras
    {
        var indexed = cutRenderer(gpu, ref scene, directory.toString(), false, errors[index])
        settleCut(ref indexed, ref world, camera, target)
        let expected = clusterFrame(device, ref indexed, ref world, camera, target)
        Swag.require(indexed.viewState.gpuCulling.clusters and meshBuckets(ref indexed) == 0)

        var meshed = cutRenderer(gpu, ref scene, directory.toString(), true, errors[index])
        settleCut(ref meshed, ref world, camera, target)
        let drawn = clusterFrame(device, ref meshed, ref world, camera, target)
        Swag.require(meshed.viewState.gpuCulling.clusters, "the GPU cuts no cluster")
        let buckets = meshBuckets(ref meshed)
        Swag.require(buckets > 0 and buckets == meshed.viewState.gpuCulling.buckets.count, "a bucket of the cut does not take the mesh stages")

        var covered = 0_u32
        for y in 96
        {
            for x in 96
            {
                let p = expected.image.pixelColor(x, y)
                if p.r or p.g or p.b
                {
                    covered += 1
                }
            }
        }

        Console.printf("mesh cut: camera %, % buckets, % pixels covered, % draws indexed, % through the mesh stages\n", index, buckets, covered, expected.draws, drawn.draws)
        Swag.require(covered > 0, "the waves are not in view: the test shows nothing")
        Swag.require(drawn.image.pixels.toSlice() == expected.image.pixels.toSlice(), "the mesh stages draw other pixels than the cut's indexed draws")
    }

    Swag.require(device.stats().validationMessages == 0)
}
