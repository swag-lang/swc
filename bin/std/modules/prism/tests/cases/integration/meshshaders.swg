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
        discard catch gpu.createPipeline({shaders: {glslMesh: TriangleMesh, glslFragment: MeshColorFragment, name: "test.MeshColorFragment"}}) into error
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

    let triangle = expect gpu.createPipeline({shaders: {glslMesh: TriangleMesh, glslFragment: MeshColorFragment, name: "test.MeshColorFragment"},
                                              cullMode: .None,
                                              depthTest: false,
                                              pushConstantBytes: cast(u32, #sizeof(MeshTestConstants))})
    defer gpu.destroyPipeline(triangle)
    let bands = expect gpu.createPipeline({shaders: {glslTask: BandsTask, glslMesh: BandsMesh, glslFragment: MeshColorFragment, name: "test.MeshColorFragment"},
                                           cullMode: .None,
                                           depthTest: false,
                                           pushConstantBytes: cast(u32, #sizeof(MeshTestConstants))})
    defer gpu.destroyPipeline(bands)

    // A mesh pipeline reads no vertex attribute.
    var refused: Swag.Error
    discard catch gpu.createPipeline({shaders: {glslMesh: TriangleMesh, glslFragment: MeshColorFragment, name: "test.MeshColorFragment"},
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
    let arguments     = expect gpu.createBuffer(BufferDesc{size: 16, usage: .Indirect}, Swag.makeSlice(cast([*] const u8, ref grid[0]), 16))
    let none          = expect gpu.createBuffer(BufferDesc{size: 4, usage: .Indirect}, Swag.makeSlice(cast([*] const u8, ref zero[0]), 4))
    let single        = expect gpu.createBuffer(BufferDesc{size: 4, usage: .Indirect}, Swag.makeSlice(cast([*] const u8, ref one[0]), 4))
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
    var result = expect Renderer.create(gpu, {quality: .Reference, cook: {directory: directory, racyWindow: 0}})
    result.settings.toneMapper       = .Clamp
    result.settings.solarSky.enabled = false
    result.settings.shadows.enabled  = false
    result.settings.meshShaders      = meshShaders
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
    let before       = device.stats().draws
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
    let camera = OrbitCamera{target: {0, 0, 0}, distance: 0.68, sceneRadius: 2, pitch: Angle.fromDegrees(75)}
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
    var largest         = 0_s32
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

    device.caps.maxMeshTaskGroups = 1
    let split = clusterFrame(device, ref meshed, ref world, camera, target)
    Swag.require(split.draws > drawn.draws, "the task run was not split at the device limit")
    Swag.require(split.image.pixels.toSlice() == drawn.image.pixels.toSlice(), "splitting a task run changes its coverage")
    Swag.require(device.stats().validationMessages == 0)
}

// Returns a renderer of the deferred waves of `scene` whose camera clusters the GPU cuts, at
// `levelError`, drawn through the mesh stages when `meshShaders` is set.
func cutRenderer(gpu: IDevice, scene: *const Scene, directory: string, meshShaders: bool, levelError: f32)->Renderer
{
    var result = expect Renderer.create(gpu, {quality: .Reference, cook: {directory: directory, racyWindow: 0}})
    result.settings.toneMapper       = .Clamp
    result.settings.solarSky.enabled = false
    result.settings.shadows.enabled  = false
    result.settings.gpuCulling       = true
    result.settings.meshShaders      = meshShaders
    expect result.upload(scene)
    result.setMeshLevelError(levelError)
    result.setMeshLevelFade(0)
    return result
}

// Draws frames until the GPU cuts clusters and a settled run of frames loads and releases none,
// then four more.
func settleCut(renderer: *Renderer, world: *const RenderWorld, camera: OrbitCamera, target: TargetHandle)
{
    var settled = false
    for 100
    {
        drawMeshesUntil(renderer, world, camera, target, func(renderer: *Renderer)->bool => renderer.viewState.gpuCulling.buckets.count > 0)
        let before = renderer.meshStreamingStats()
        drawMeshesUntil(renderer, world, camera, target, func(renderer: *Renderer)->bool => renderer.viewState.gpuCulling.buckets.count > 0)
        let after = renderer.meshStreamingStats()
        if after.loadedRegions == before.loadedRegions and after.releasedRegions == before.releasedRegions
        {
            settled = true
            break
        }
    }

    Swag.require(settled, "the GPU cut did not settle")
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
        var cut     = 0_u64
        for bucket in meshed.viewState.gpuCulling.buckets where bucket.level == NoLevel
        {
            cut += 1
        }

        Swag.require(buckets > 0 and buckets == cut, "a bucket of the cut's clusters does not take the mesh stages")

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

        let groups = device.meshLimits.maxTaskWorkGroupTotalCount
        device.meshLimits.maxTaskWorkGroupTotalCount = 1
        device.describe()
        Swag.require(device.caps.maxMeshTaskGroups == 1)
        let bounded = clusterFrame(device, ref meshed, ref world, camera, target)
        device.meshLimits.maxTaskWorkGroupTotalCount = groups
        device.describe()
        Swag.require(meshed.viewState.gpuCulling.clusters and meshBuckets(ref meshed) == 0,
                     "oversized cluster buckets did not use indexed draws")
        Swag.require(bounded.image.pixels.toSlice() == expected.image.pixels.toSlice(), "indexed fallback changes the cut's coverage")
    }

    Swag.require(device.stats().validationMessages == 0)
}

// The passes a frame of the waves takes in [[pathRenderer]]: the visibility buffer, the
// screen-space path, or both.
struct MeshPath
{
    name:        string
    visibility:  bool
    screenSpace: bool
}

const MeshPaths: [3] MeshPath = [{"visibility buffer", true, false},
                                 {"screen space", false, true},
                                 {"visibility buffer and screen space", true, true}]

// Returns a renderer of the deferred waves of `scene` that cooks into `directory`, single-sampled,
// at full detail, through `path`, its clusters cut on the GPU with `gpuCut`, and drawn through the
// mesh stages with `meshShaders`. The screen-space path keeps no history: its effects are off, so
// that its G-buffer feeds the shading and the debug views alone.
func pathRenderer(gpu: IDevice, scene: *const Scene, directory: string, path: MeshPath, gpuCut, meshShaders: bool)->Renderer
{
    var result = expect Renderer.create(gpu, {quality: .Reference, cook: {directory: directory, racyWindow: 0}})
    with result.settings
    {
        .samples                          = 1
        .toneMapper                       = .Clamp
        .solarSky.enabled                 = false
        .shadows.enabled                  = false
        .gpuCulling                       = gpuCut
        .meshShaders                      = meshShaders
        .visibilityBuffer                 = path.visibility
        .screenSpace.enabled              = path.screenSpace
        .screenSpace.occlusion.enabled    = false
        .screenSpace.reflections.enabled  = false
        .screenSpace.diffuse.enabled      = false
        .screenSpace.antiAliasing.enabled = false
        .screenSpace.temporal.jitter      = false
    }

    expect result.upload(scene)
    result.setMeshLevelError(0)
    result.setMeshLevelFade(0)
    return result
}

// Draws the frames of a comparison of `path` with `renderer`, settled at `start`, then at `moved`,
// and returns them: the lit frame, and in the screen-space path the normals and the motion of the
// G-buffer. The motion is that of the first frame at `moved`, whose previous frame was at `start`.
func pathFrames(device: *VulkanDevice, renderer: *Renderer, world: *const RenderWorld, start, moved: OrbitCamera, target: TargetHandle, path: MeshPath, gpuCut: bool)->Array!{Pixel.Image}
{
    if gpuCut
    {
        settleCut(renderer, world, start, target)
    }
    else
    {
        drawMeshesUntil(renderer, world, start, target, func(renderer: *Renderer)->bool => renderer.meshStreamingStats().drawnRegions > 0)
    }

    var result: #returntype
    let views:  [3] ScreenSpaceDebugView = [.MotionVectors, .Normals, .None]
    for view in views
    {
        if view != .None and not path.screenSpace
        {
            continue
        }

        renderer.settings.screenSpace.debugView = view
        result.add(clusterFrame(device, renderer, world, moved, target).image)
    }

    renderer.settings.screenSpace.debugView = .None
    return result
}

// Requires that the last frame of `renderer` drew through `path`, and that its clusters took the
// mesh stages in each pass of the path when `meshed` is set, none otherwise: for the CPU cut, the
// draws of the frame; for the GPU cut, its buckets, of which one at least the visibility buffer
// resolves.
func requireMeshPath(renderer: *const Renderer, path: MeshPath, gpuCut, meshed: bool)
{
    discard requireVisibilityPath(renderer, path.screenSpace, path.visibility)
    Swag.require(livePasses(renderer, "g-buffer") == (path.screenSpace ? 1 : 0), "the frame does not take the screen-space path as asked")
    var visibility, gbuffer, resolved = 0_u64
    if gpuCut
    {
        Swag.require(renderer.viewState.gpuCulling.clusters, "the GPU cuts no cluster")
        for bucket in renderer.viewState.gpuCulling.buckets
        {
            visibility += (bucket.meshVisibility != PipelineCache.Missing) ? 1 : 0
            gbuffer    += (bucket.meshGBuffer != PipelineCache.Missing) ? 1 : 0
            resolved   += (bucket.resolve != PipelineCache.Missing) ? 1 : 0
        }

        Swag.require(not path.visibility or resolved > 0, "the visibility buffer resolves no bucket of the cut")
    }
    else
    {
        for state in renderer.recordedDraws.pipelines
        {
            visibility += (state.meshVisibility != PipelineCache.Missing) ? 1 : 0
            gbuffer    += (state.meshGBuffer != PipelineCache.Missing) ? 1 : 0
        }
    }

    Swag.require((visibility > 0) == (meshed and path.visibility), "the visibility pass does not draw the clusters through the mesh stages")
    Swag.require((gbuffer > 0) == (meshed and path.screenSpace), "the G-buffer pass does not draw the clusters through the mesh stages")
}

// Compares, for each path of `MeshPaths`, the frames of the waves whose clusters the mesh stages
// draw with those of their indexed draws, cut on the GPU with `gpuCut`, pixel for pixel.
func compareMeshPaths(gpuCut: bool)
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().meshShaders or
       not gpu.features().primitiveIds or
       (gpuCut and not gpu.features().indirectCount)
    {
        return
    }

    let target = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)
    var files     = documentFiles()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let document = writeWavesDocument(ref files, 144, 0.025)
    let scene    = expect Scene.load(document.toString(), {deferMeshBuffers: true})
    var world: RenderWorld
    world.extract(ref scene)

    let start = OrbitCamera{target: {0, 0, 0}, distance: 0.12, sceneRadius: 2, pitch: Angle.fromDegrees(75)}
    var moved = start
    moved.yaw = Angle.fromDegrees(2)
    for path in MeshPaths
    {
        var indexed  = pathRenderer(gpu, ref scene, directory.toString(), path, gpuCut, false)
        let expected = pathFrames(device, ref indexed, ref world, start, moved, target, path, gpuCut)
        requireMeshPath(ref indexed, path, gpuCut, false)
        Swag.require(indexed.meshPipelines.count() == 0)

        var meshed = pathRenderer(gpu, ref scene, directory.toString(), path, gpuCut, true)
        let drawn  = pathFrames(device, ref meshed, ref world, start, moved, target, path, gpuCut)
        requireMeshPath(ref meshed, path, gpuCut, true)
        Swag.require(meshed.meshPipelines.count() > 0, "no cluster took the mesh stages")

        var covered = 0_u32
        for y in 64
        {
            for x in 64
            {
                let p = expected.back().pixelColor(x, y)
                covered += (p.r or p.g or p.b) ? 1 : 0
            }
        }

        Console.printf("mesh path: %, % cut, % pixels covered, % frames\n", path.name, gpuCut ? "GPU" : "CPU", covered, expected.count)
        Swag.require(covered > 64 * 64 / 2, "the waves do not cover the view: the test shows nothing")
        Swag.require(drawn.count == expected.count)
        for image, index in expected
        {
            Swag.require(drawn[index].pixels.toSlice() == image.pixels.toSlice(), "the mesh stages draw other pixels than the indexed draws")
        }
    }

    Swag.require(device.stats().validationMessages == 0)
}

// The clusters of the CPU cut drawn through the task and mesh stages into the visibility buffer
// and the G-buffer, separately and together, give the frames of their indexed draws: the lit
// frame, the normals of the G-buffer and its motion after the camera turned.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    compareMeshPaths(false)
}

// The clusters the GPU cuts drawn through the task and mesh stages into the visibility buffer,
// which names them as the cut's indexed draws do for its resolve, and into the G-buffer give the
// frames of the cut's indexed draws.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    compareMeshPaths(true)
}

// Returns the counts of the task stage of `renderer` once its frames are complete
// ([[MeshClusterTable.counters]]).
func meshCounts(gpu: IDevice, renderer: *Renderer)->MeshClusterCounts
{
    renderer.finishFrames()
    if not renderer.meshClusters.counters.isValid()
    {
        return {}
    }

    let words = readFloats(gpu, renderer.meshClusters.counters, 0, 4)
    return {cast #bit (u32, words[0]), cast #bit (u32, words[1]), cast #bit (u32, words[2]), cast #bit (u32, words[3])}
}

// The task stage skips the clusters of the steep waves that face away from the camera, by their
// normal cones, and, in the opaque pass, those that the crests before them hide, against the
// depth pyramid of the frame: the frames are those of the indexed draws, which draw every cluster
// of the cut. The camera grazes the waves from above, then looks up at them from below.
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

    let target = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)
    var files     = documentFiles()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path  = writeWavesDocument(ref files, 144, 0.25)
    let scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    var world: RenderWorld
    world.extract(ref scene)

    var indexed = clusterRenderer(gpu, ref scene, directory.toString(), false)
    var meshed  = clusterRenderer(gpu, ref scene, directory.toString(), true)
    let cameras: [2] OrbitCamera = [{target: {0, 0.25, 0.3}, distance: 0.8, sceneRadius: 2, pitch: Angle.fromDegrees(3)},
                                    {target: {0, -0.25, 0.3}, distance: 0.8, sceneRadius: 2, pitch: Angle.fromDegrees(-20)}]
    var culled: [2] MeshClusterCounts
    for camera, index in cameras
    {
        drawMeshesUntil(ref indexed, ref world, camera, target, func(renderer: *Renderer)->bool => renderer.meshStreamingStats().drawnRegions > 0)
        let expected = clusterFrame(device, ref indexed, ref world, camera, target)
        drawMeshesUntil(ref meshed, ref world, camera, target, func(renderer: *Renderer)->bool => renderer.meshStreamingStats().drawnRegions > 0)
        let before = meshCounts(gpu, ref meshed)
        let drawn  = clusterFrame(device, ref meshed, ref world, camera, target)
        let after  = meshCounts(gpu, ref meshed)
        Swag.require(meshed.meshRuns > 0, "no cluster took the mesh stages")
        Swag.require(livePasses(ref meshed, "occlusion depth pyramid") > 0, "the frame builds no depth pyramid for the task stage")

        var covered = 0_u32
        for y in 64
        {
            for x in 64
            {
                let p = expected.image.pixelColor(x, y)
                covered += (p.r or p.g or p.b) ? 1 : 0
            }
        }

        let counts = MeshClusterCounts{after.launched - before.launched, after.outside - before.outside, after.backFaces - before.backFaces, after.occluded - before.occluded}
        culled[index] = counts
        Console.printf("mesh culling, camera %: % clusters launched in the frame's passes, % outside, % back faces, % occluded; % pixels covered\n",
                       index,
                       counts.launched,
                       counts.outside,
                       counts.backFaces,
                       counts.occluded,
                       covered)
        Swag.require(covered > 64 * 64 / 8, "the waves are not in view: the test shows nothing")
        Swag.require(drawn.image.pixels.toSlice() == expected.image.pixels.toSlice(), "the culled clusters change the frame")
    }

    Swag.require(culled[0].occluded > 0, "the depth pyramid culls no cluster")
    Swag.require(culled[1].backFaces > 0, "the normal cones cull no cluster")
    Swag.require(device.stats().validationMessages == 0)
}

// The normal cones of the task stage cull the clusters that face away from the camera, and skip
// those of a double-sided material, whose back faces are drawn: seen from below the steep waves,
// the frames are those of the indexed draws, the one-sided waves with clusters culled by their
// cones and the double-sided waves with none, placed as they are or mirrored by one axis, whose
// front faces wind the other way on screen.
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

    let target = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)
    var files     = documentFiles()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path   = writeWavesDocument(ref files, 144, 0.25)
    let camera = OrbitCamera{target: {0, -0.25, 0.3}, distance: 0.8, sceneRadius: 2, pitch: Angle.fromDegrees(-20)}
    for variant in 4
    {
        let doubleSided = (variant & 1) != 0
        let mirrored    = (variant & 2) != 0
        var scene       = expect Scene.load(path.toString(), {deferMeshBuffers: true})
        if doubleSided
        {
            scene.materials.add(Material{baseColor: {0.8, 0.6, 0.2, 1}, doubleSided: true})
            scene.meshes[0].primitives[0].material = 0
        }

        if mirrored
        {
            scene.nodes[0].scale = {-1, 1, 1}
        }

        var world: RenderWorld
        world.extract(ref scene)
        var indexed = clusterRenderer(gpu, ref scene, directory.toString(), false)
        var meshed  = clusterRenderer(gpu, ref scene, directory.toString(), true)
        drawMeshesUntil(ref indexed, ref world, camera, target, func(renderer: *Renderer)->bool => renderer.meshStreamingStats().drawnRegions > 0)
        let expected = clusterFrame(device, ref indexed, ref world, camera, target)
        drawMeshesUntil(ref meshed, ref world, camera, target, func(renderer: *Renderer)->bool => renderer.meshStreamingStats().drawnRegions > 0)
        let before = meshCounts(gpu, ref meshed)
        let drawn  = clusterFrame(device, ref meshed, ref world, camera, target)
        let after  = meshCounts(gpu, ref meshed)
        Swag.require(meshed.meshRuns > 0, "no cluster took the mesh stages")
        Swag.require(world.mirrored[0] == mirrored)

        var covered = 0_u32
        for y in 64
        {
            for x in 64
            {
                let p = expected.image.pixelColor(x, y)
                covered += (p.r or p.g or p.b) ? 1 : 0
            }
        }

        let backFaces = after.backFaces - before.backFaces
        Console.printf("mesh cones, %, %: % clusters launched, % back faces; % pixels covered\n",
                       doubleSided ? "double-sided" : "one-sided",
                       mirrored ? "mirrored" : "unmirrored",
                       after.launched - before.launched,
                       backFaces,
                       covered)
        Swag.require(covered > 64 * 64 / 8, "the waves are not in view: the test shows nothing")
        Swag.require(drawn.image.pixels.toSlice() == expected.image.pixels.toSlice(), "the culled clusters change the frame")
        Swag.require((backFaces > 0) == not doubleSided, "the normal cones cull the wrong clusters")

        // Select the neutral variants deterministically while keeping the same draw records.
        meshed.finishFrames()
        for index in meshed.meshPipelines.count()
        {
            let pipeline = cast(u32, index)
            if meshed.meshPipelines.canonicalIndex(pipeline) != pipeline
            {
                continue
            }

            let key      = meshed.meshPipelines.key(pipeline)
            let neutral  = expect meshed.compile(ShaderKey{key.bits | ShaderKey.NeutralBit}, mesh: true)
            gpu.destroyPipeline(meshed.meshPipelines.replace(pipeline, neutral))
        }

        let neutral = clusterFrame(device, ref meshed, ref world, camera, target)
        let cones   = meshCounts(gpu, ref meshed).backFaces - after.backFaces
        Swag.require((cones > 0) == not doubleSided, "neutral task stages culled the wrong clusters")
        for y in 64
        {
            for x in 64
            {
                let exact = expected.image.pixelColor(x, y)
                let rough = neutral.image.pixelColor(x, y)
                Swag.require((exact.r or exact.g or exact.b) == (rough.r or rough.g or rough.b),
                             "neutral mesh stages changed coverage from behind")
            }
        }
    }

    Swag.require(device.stats().validationMessages == 0)
}

// The waves mirrored by one axis, which the GPU cuts into buckets of mirrored draws, give through
// the task and mesh stages the frames of the cut's indexed draws, one-sided and double-sided,
// from above and from below.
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

    let target = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)
    var files     = documentFiles()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path = writeWavesDocument(ref files, 144, 0.25)
    let cameras: [2] OrbitCamera = [{target: {0, 0.25, 0.3}, distance: 0.8, sceneRadius: 2, pitch: Angle.fromDegrees(3)},
                                    {target: {0, -0.25, 0.3}, distance: 0.8, sceneRadius: 2, pitch: Angle.fromDegrees(-20)}]
    for doubleSided in [false, true]
    {
        var scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
        scene.nodes[0].scale = {-1, 1, 1}
        if doubleSided
        {
            scene.materials.add(Material{baseColor: {0.8, 0.6, 0.2, 1}, doubleSided: true})
            scene.meshes[0].primitives[0].material = 0
        }

        var world: RenderWorld
        world.extract(ref scene)
        Swag.require(world.mirrored[0])
        var indexed = cutRenderer(gpu, ref scene, directory.toString(), false, 0)
        var meshed  = cutRenderer(gpu, ref scene, directory.toString(), true, 0)
        for camera, index in cameras
        {
            settleCut(ref indexed, ref world, camera, target)
            let expected = clusterFrame(device, ref indexed, ref world, camera, target)
            Swag.require(indexed.viewState.gpuCulling.clusters and meshBuckets(ref indexed) == 0)
            settleCut(ref meshed, ref world, camera, target)
            let drawn = clusterFrame(device, ref meshed, ref world, camera, target)
            Swag.require(meshed.viewState.gpuCulling.clusters, "the GPU cuts no cluster")
            Swag.require(meshBuckets(ref meshed) > 0, "no bucket of the cut takes the mesh stages")

            var covered = 0_u32
            for y in 64
            {
                for x in 64
                {
                    let p = expected.image.pixelColor(x, y)
                    covered += (p.r or p.g or p.b) ? 1 : 0
                }
            }

            Console.printf("mesh cut, mirrored, %, camera %: % buckets, % pixels covered\n", doubleSided ? "double-sided" : "one-sided", index, meshBuckets(ref meshed), covered)
            Swag.require(covered > 64 * 64 / 8, "the waves are not in view: the test shows nothing")
            Swag.require(drawn.image.pixels.toSlice() == expected.image.pixels.toSlice(), "the mesh stages draw the mirrored waves otherwise than the cut's indexed draws")
        }
    }

    Swag.require(device.stats().validationMessages == 0)
}

// The triangle of `TriangleMesh`, counter-clockwise on screen, drawn by a vertex stage.
const FacingVertex = """
    #version 450
    void main() { gl_Position = vec4(vec2((gl_VertexIndex << 1) & 2, gl_VertexIndex & 2) * 2.0 - 1.0, 0.0, 1.0); }
    """

// Lime where the triangle is front facing, red where it is not.
const FacingFragment = """
    #version 450
    layout(location = 0) out vec4 fragment;
    void main() { fragment = gl_FrontFacing ? vec4(0.0, 1.0, 0.0, 1.0) : vec4(1.0, 0.0, 0.0, 1.0); }
    """

// A mesh pipeline takes the front face of its description as a vertex pipeline does: the same
// triangle drawn by each stage is culled, and faces the camera, alike for both windings.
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

    let target = expect gpu.createTarget({width: 16, height: 16})
    defer gpu.destroyTarget(target)
    let corners: [12] f32 = [-1, -1, 0, 1,
                             3, -1, 0, 1,
                             -1, 3, 0, 1]
    let positions = expect gpu.createBuffer(BufferDesc{size: 48, usage: .Storage}, bytesOf(corners))
    defer gpu.destroyBuffer(positions)
    let entry = expect gpu.createBufferDescriptor(positions, 0, 0)
    defer gpu.destroyDescriptor(entry)
    let constants = MeshTestConstants{color: {1, 1, 0, 1}, positions: entry.index}

    for frontFace in [FrontFace.CounterClockwise, .Clockwise]
    {
        for cullMode in [CullMode.None, .Back]
        {
            let vertexed = expect gpu.createPipeline({shaders: {glslVertex: FacingVertex, glslFragment: FacingFragment, name: "test.FacingFragment"},
                                                      cullMode: cullMode,
                                                      frontFace: frontFace,
                                                      depthTest: false,
                                                      pushConstantBytes: cast(u32, #sizeof(MeshTestConstants))})
            defer gpu.destroyPipeline(vertexed)
            let meshed = expect gpu.createPipeline({shaders: {glslMesh: TriangleMesh, glslFragment: FacingFragment, name: "test.FacingFragment"},
                                                    cullMode: cullMode,
                                                    frontFace: frontFace,
                                                    depthTest: false,
                                                    pushConstantBytes: cast(u32, #sizeof(MeshTestConstants))})
            defer gpu.destroyPipeline(meshed)
            let tasked = expect gpu.createPipeline({shaders: {glslTask: BandsTask, glslMesh: BandsMesh, glslFragment: FacingFragment, name: "test.FacingFragment"},
                                                    cullMode: cullMode,
                                                    frontFace: frontFace,
                                                    depthTest: false,
                                                    pushConstantBytes: cast(u32, #sizeof(MeshTestConstants))})
            defer gpu.destroyPipeline(tasked)

            var bands = constants
            bands.halves = 2
            let expected = drawMeshes(gpu, target, vertexed, constants, func||(commands: *CommandList) { commands.draw(3) })
            let drawn    = drawMeshes(gpu, target, meshed, constants, func||(commands: *CommandList) { commands.drawMeshTasks(1) })
            let launched = drawMeshes(gpu, target, tasked, bands, func||(commands: *CommandList) { commands.drawMeshTasks(1) })
            Console.printf("mesh facing, front %, cull %: vertex stage %{X08}, mesh stage %{X08}, task stage %{X08} %{X08}\n", frontFace, cullMode, expected.left, drawn.left, launched.left, launched.right)
            Swag.require(expected.left == (frontFace == .CounterClockwise ? Pixel.Argb.Lime : (cullMode == .Back ? Pixel.Argb.Blue : Pixel.Argb.Red)))
            Swag.require(drawn.left == expected.left, "the mesh stage takes another front face than the vertex stage")
            Swag.require(launched.left == expected.left and launched.right == expected.left, "a task and mesh pipeline takes another front face than the vertex stage")
        }
    }

    Swag.require(device.stats().validationMessages == 0)
}
