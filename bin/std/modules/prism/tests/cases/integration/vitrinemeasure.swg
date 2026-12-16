#global private

using Core, Core.Math

// Measures Vitrine along one camera path that approaches the chessboard, orbits it and pulls back:
// the cluster hierarchies of its dense primitives against their classic levels (std.prism.012),
// GPU instance and shadow culling with two-phase occlusion against CPU culling, and the visibility
// buffer against the forward pass (std.prism.028). It prints `measure` lines, which
// `docs/reports/prism/lavapipe-clusters.md` records, and runs only when its tag is selected.

const MeasureWidth   = 640_u32
const MeasureHeight  = 360_u32
const ApproachFrames = 12_u32
const OrbitFrames    = 24_u32
const PullFrames     = 12_u32
const PathFrames     = ApproachFrames + OrbitFrames + PullFrames

// Frames a jump to the close view may take to settle before the measure gives up.
const SettleLimit = 400_u32

// The forward-transparency camera of the render benchmark, seen from the front.
func farCamera()->OrbitCamera
{
    return {target: {0, 1.05, 0},
            distance: 3.8,
            pitch: Angle.fromDegrees(8),
            verticalFov: Angle.fromDegrees(46),
            sceneRadius: 3.1}
}

// The chessboard on the display table, from 35 cm above its center and in front of it.
func closeCamera()->OrbitCamera
{
    var result = farCamera()
    result.target   = {-0.11, 0.82, 0.36}
    result.distance = 0.35
    result.pitch    = Angle.fromDegrees(35)
    return result
}

// The camera of frame `frame` of the path: an approach from the far view to the close view, an
// orbit of 90 degrees around the board, then a pull back to the far view turned by 28 degrees.
func pathCamera(frame: u32)->OrbitCamera
{
    func blend(a, b: OrbitCamera, t: f32)->OrbitCamera
    {
        let eased  = t * t * (3 - 2 * t)
        var result = a
        result.target   = Vector3.lerp(a.target, b.target, eased)
        result.distance = a.distance * Math.pow(b.distance / a.distance, eased)
        result.yaw      = Angle.fromDegrees(Math.lerp(a.yaw.toDegrees(), b.yaw.toDegrees(), eased))
        result.pitch    = Angle.fromDegrees(Math.lerp(a.pitch.toDegrees(), b.pitch.toDegrees(), eased))
        return result
    }

    let far   = farCamera()
    let close = closeCamera()
    if frame < ApproachFrames
    {
        return blend(far, close, cast(f32, frame + 1) / ApproachFrames)
    }

    var turned = close
    turned.yaw = Angle.fromDegrees(90)
    if frame < ApproachFrames + OrbitFrames
    {
        return blend(close, turned, cast(f32, frame + 1 - ApproachFrames) / OrbitFrames)
    }

    var back = far
    back.yaw = Angle.fromDegrees(28)
    return blend(turned, back, cast(f32, frame + 1 - ApproachFrames - OrbitFrames) / PullFrames)
}

// Adds a sun that casts four cascades over the table, Vitrine having no light of its own.
func addSun(world: *RenderWorld)
{
    let sun = Matrix4x4.createLookAt({0, 0, 0}, {0.4, -1, -0.5}, {0, 1, 0}).inverted()
    discard world.addLight(Light{kind: .Directional, intensity: 3}, sun)
}

// Largest side of the textures the measures upload. Vitrine's 69 images decode to 950 MB, which
// lavapipe would hold again in host memory with their levels; the measures count geometry.
const TextureSide = 512_s32

// Loads Vitrine with its textures reduced to `TextureSide`.
func loadVitrine(path: string, options: ImportOptions = {})->Scene
{
    var result = expect Scene.load(path, options)
    for ref image in result.images where image.width > TextureSide or image.height > TextureSide
    {
        if image.width >= image.height
        {
            image.resize(TextureSide, 0, .Area)
        }
        else
        {
            image.resize(0, TextureSide, .Area)
        }
    }

    return result
}

// Applies the settings every measured renderer shares: one sample, shadows, no screen-space pass.
func measureSettings(renderer: *Renderer)
{
    renderer.settings.screenSpace.enabled = false
    renderer.settings.solarSky.enabled    = false
    renderer.settings.shadows.enabled     = true
    renderer.settings.samples             = 1
}

// Durations of the jobs or passes of one name over the measured frames.
struct TimingSeries
{
    name:   String
    values: Array!{f64}
}

// Collects the job and pass durations of the frames of one run, by name.
struct RunTimings
{
    jobs:   Array!{TimingSeries}
    passes: Array!{TimingSeries}
}

impl RunTimings
{
    func addTo(series: *Array!{TimingSeries}, name: string, value: f64)
    {
        for ref entry in deref series where entry.name == name
        {
            entry.values.add(value)
            return
        }

        var entry = TimingSeries{name: name}
        entry.values.add(value)
        series.add(#move entry)
    }

    // Adds the jobs of the frame and the passes the profiler timed for it.
    mtd add(stats: FrameStats)
    {
        for job in stats.jobs where not job.waits
        {
            var name = String.from(job.name)
            if job.parent
            {
                name = Format.toString("%/%", stats.jobs[job.parent - 1].name, job.name)
            }

            addTo(ref .jobs, name, job.cpuMs)
        }

        for pass in stats.passes
        {
            addTo(ref .passes, pass.name, pass.gpuMs)
        }
    }

    // Prints the median and mean of each series, in milliseconds.
    mtd print(label: string)
    {
        func printSeries(label, kind: string, series: [..] const TimingSeries)
        {
            for entry in series
            {
                var values = entry.values
                values.sort()
                var sum: f64 = 0
                for value in values
                {
                    sum += value
                }

                Console.printf("measure % % \"%\" frames=% median_ms=%{f4} mean_ms=%{f4}\n", label, kind, entry.name, values.count, values[values.count / 2], sum / cast(f64, values.count))
            }
        }

        printSeries(label, "job", .jobs.toSlice())
        printSeries(label, "pass", .passes.toSlice())
    }
}

// Prints how the pixels of `image` differ from those of `reference`, over the color channels,
// and returns how many differ.
func printDifference(label: string, frame: u32, image, reference: Pixel.Image)->u32
{
    Swag.require(image.width == reference.width and image.height == reference.height)
    let a          = image.pixels.toSlice()
    let b          = reference.pixels.toSlice()
    let pixels     = cast(u64, image.width * image.height)
    let pixelBytes = a.count / pixels
    var differing, beyond8, largest = 0_u32
    var sum        = 0_u64
    for pixel in pixels
    {
        var worst = 0_u32
        for channel in 3
        {
            let offset = pixel * pixelBytes + channel
            let delta  = cast(u32, Math.abs(cast(s32, a[offset]) - cast(s32, b[offset])))
            sum   += delta
            worst = Math.max(worst, delta)
        }

        if worst

        {
            differing += 1
        }

        if worst > 8
        {
            beyond8 += 1
        }

        largest = Math.max(largest, worst)
    }

    let channels = cast(f64, pixels * 3)
    Console.printf("measure % frame=% differing=% beyond8=% max=% mean=%{f4}\n", label, frame, differing, beyond8, largest, cast(f64, sum) / channels)
    return differing
}

// Prints the dense primitives of the scene, those whose cook adds a cluster hierarchy, and times
// both cooks of each: the classic chain of levels and the hierarchy, with the bytes of each.
func measureCooks(path: string)
{
    var watch: Time.Stopwatch
    watch.start()
    let scene = expect Scene.load(path, {deferImageFiles: true})
    watch.stop()
    Console.printf("measure load_ms=%\n", watch.elapsedMilliseconds())
    for mesh, meshIndex in scene.meshes
    {
        for primitive, primitiveIndex in mesh.primitives
        {
            let triangles = primitive.indices.count / 3
            if triangles < MeshPageCook.MinTriangles
            {
                continue
            }

            let material    = scene.materials[primitive.material]
            let transparent = material.alphaMode == .Blend or (not material.unlit and material.transmission > 0)
            let paged       = not mesh.isSkinned() and not mesh.targetCount() and not transparent
            watch.reset()
            watch.start()
            let classic = MeshCook.cook(primitive)
            watch.stop()
            let classicTime = watch.elapsedMicroseconds()

            var classicBytes = 0_u64
            for level in classic.levels
            {
                classicBytes += level.count
            }

            watch.reset()
            watch.start()
            let streams = GeometryStreams.build(primitive)
            let dag     = MeshPageCook.build(primitive, geometryHead(primitive, streams), streams.view(primitive.indices.toSlice()))
            watch.stop()

            var dagBytes  = MeshPageCook.descriptorOf(dag).count
            var zeroBytes = 0_u64
            for cluster in dag.clusters
            {
                dagBytes += cluster.bytes
                if cluster.source == MeshPageCook.NoGroup
                {
                    zeroBytes += cluster.bytes
                }
            }

            let root      = dag.groups.back()
            var rootBytes = 0_u64
            for index in root.firstChild until root.firstChild + root.childCount
            {
                rootBytes += dag.clusters[index].bytes
            }

            Console.printf("measure cook mesh=% primitive=% name=\"%\" triangles=% paged=% classic_levels=% classic_us=% classic_bytes=% level0_bytes=% dag_us=% groups=% clusters=% dag_bytes=% zero_bytes=% root_bytes=%\n",
                           meshIndex,
                           primitiveIndex,
                           mesh.name,
                           triangles,
                           paged,
                           classic.levels.count,
                           classicTime,
                           classicBytes,
                           classic.levels[0].count,
                           watch.elapsedMicroseconds(),
                           dag.groups.count,
                           dag.clusters.count,
                           dagBytes,
                           zeroBytes,
                           rootBytes)
        }
    }
}

// The cut of the camera's last frame over the dense primitives: how far the error of what it
// drew projects on the screen, for cluster draws and for the classic levels of those primitives.
struct CutError
{
    clusterDraws:       u32
    clusterError:       f32        // Largest projected error of a drawn cluster, in pixels.
    classicDraws:       u32        // Draws of a classic level of a primitive that has a hierarchy.
    classicError:       f32        // Largest projected error of those draws, in pixels.
    clusteredInstances: u32        // Instances drawn through their hierarchy.
    classicWorst:       String     // The classic draw of the largest error: primitive, level, finest resident level, pixels per unit.
}

// Measures the drawn cut of the last frame of `renderer`, seen through `camera`.
func cutError(renderer: *Renderer, world: *const RenderWorld, camera: OrbitCamera)->CutError
{
    var result: #returntype
    let streaming      = unwrap renderer.meshStreaming
    let viewProjection = camera.viewMatrix().multiplied(camera.projectionMatrix(cast(f32, MeasureWidth) / MeasureHeight))

    // The cluster each level slot holds: its streamed primitive, then its index.
    var owners: Array!{u64}
    owners.resize(renderer.meshLevels.count)
    for ref owner in owners
    {
        deref owner = Swag.U64.Max
    }

    for streamed, meshIndex in streaming.meshes
    {
        for cluster, clusterIndex in streamed.clusters.clusters
        {
            // A cluster keeps its slot once given one; the plan at the end of a frame may have
            // released the page of a cluster the frame drew.
            if cluster.slot != NoLevel
            {
                owners[cluster.slot] = (cast(u64, meshIndex) << 32) | clusterIndex
            }
        }
    }

    // The lists the last frame held while its passes recorded: the renderer's own lists may
    // already be those of an earlier frame. The camera's draws come first, shadow casters after.
    let frame       = ref renderer.frameSlots[renderer.frameSlot]
    let cameraDraws = frame.keys.count + frame.transparentKeys.count
    var instances: Array!{u32}
    for item, index in frame.items[0 until cameraDraws]
    {
        if item.primitive >= streaming.byPrimitive.count
        {
            continue
        }

        let meshIndex = streaming.byPrimitive[item.primitive]
        let level     = frame.pipelines[index].level
        if meshIndex == MeshStreaming.NotStreamed or
           level == NoLevel or
           streaming.meshes[meshIndex].clusters.isEmpty()
        {
            continue
        }

        let transform = world.transforms[item.instance]
        let scale     = largestScale(transform)
        let owner     = owners[level]
        if owner == Swag.U64.Max
        {
            let measure = renderer.screenMeasure(world, item.instance, item.primitive, renderer.lodEye, renderer.lodPixels, 1)
            let error   = renderer.meshLevels[level].error * measure.scale
            result.classicDraws += 1
            if error > result.classicError
            {
                let gpu = renderer.primitives[item.primitive]
                result.classicError = error
                result.classicWorst = Format.toString("%:%/%:%:%{f1}", item.primitive, level - gpu.levelFirst, gpu.levelCount, gpu.levelResident, measure.scale)
            }

            continue
        }

        let dag     = ref streaming.meshes[cast(u32, owner >> 32)].clusters
        let cluster = dag.clusters[cast(u32, owner & 0xFFFF_FFFF)]
        result.clusterDraws += 1
        if not instances.contains(item.instance)
        {
            instances.add(item.instance)
        }

        if cluster.source != MeshPageCook.NoGroup
        {
            let view = MeshClusterView{frustum: Frustum3.fromMatrix(transform.multiplied(viewProjection)),
                                       transform: transform,
                                       eye: renderer.lodEye,
                                       pixels: renderer.lodPixels,
                                       scale: scale,
                                       error: streaming.levelError}
            result.clusterError = Math.max(result.clusterError, dag.projectedError(dag.groups[cluster.source], view))
        }
    }

    result.clusteredInstances = cast(u32, instances.count)
    return result
}

// Clusters on the GPU, and those that arrived or left since `previous` was taken.
struct PageCounts
{
    resident: u32
    bytes:    u64
    loaded:   u32
    evicted:  u32
}

func pageCounts(streaming: *const MeshStreaming, previous: *Array!{bool})->PageCounts
{
    var result: #returntype
    var index = 0_u64
    for streamed in streaming.meshes
    {
        for cluster in streamed.clusters.clusters
        {
            if index == previous.count
            {
                previous.add(false)
            }

            if cluster.resident
            {
                result.resident += 1
                result.bytes    += cluster.bytes
            }

            if cluster.resident and not previous[index]

            {
                result.loaded += 1
            }

            if not cluster.resident and previous[index]
            {
                result.evicted += 1
            }

            previous[index] = cluster.resident
            index += 1
        }
    }

    return result
}

// Whether the loader of the streamed primitives holds no work.
func loaderIdle(renderer: *Renderer)->bool
{
    let stats = renderer.meshStreamingStats()
    return stats.loader.queued == 0 and
           stats.loader.reading == 0 and
           stats.loader.waiting == 0 and
           stats.loader.decoding == 0 and
           stats.loader.ready == 0 and
           stats.fading == 0
}

// Renders one frame of `camera` and prints what the cluster path drew and streamed.
func measureStreamedFrame(label: string, frame: u32, gpu: *VulkanDevice, renderer: *Renderer, world: *const RenderWorld, camera: OrbitCamera, target: TargetHandle, pages: *Array!{bool})->CutError
{
    let before = renderer.meshStreamingStats()
    let draws  = gpu.stats().draws
    expect renderer.render(world, camera, target, {0, 0, 0, 1})
    let stats  = renderer.meshStreamingStats()
    let counts = pageCounts(unwrap renderer.meshStreaming, pages)
    let cut    = cutError(renderer, world, camera)
    Console.printf("measure % frame=% distance=%{f3} yaw=%{f1} regions=% instances=% triangles=% shadow_triangles=% cluster_error=%{f3} classic_draws=% classic_error=%{f3} classic_worst=% pages=% page_bytes=% loaded=% evicted=% read=% resident_bytes=% levels=% draws=% idle=%\n",
                   label,
                   frame,
                   camera.distance,
                   camera.yaw.toDegrees(),
                   stats.drawnRegions,
                   cut.clusteredInstances,
                   stats.drawnTriangles,
                   stats.shadowTriangles,
                   cut.clusterError,
                   cut.classicDraws,
                   cut.classicError,
                   cut.classicWorst,
                   counts.resident,
                   counts.bytes,
                   counts.loaded,
                   counts.evicted,
                   stats.loader.bytesRead - before.loader.bytesRead,
                   stats.residentBytes,
                   stats.residentLevels,
                   gpu.stats().draws - draws,
                   loaderIdle(renderer))
    Swag.require(cut.clusterDraws == stats.drawnRegions, "the measured cut does not match the cluster draws of the frame")
    return cut
}

// Renders until the streaming of the view settles, and returns the frames it took.
func settleView(renderer: *Renderer, world: *const RenderWorld, camera: OrbitCamera, target: TargetHandle)->u32
{
    for frame in SettleLimit
    {
        expect renderer.render(world, camera, target, {0, 0, 0, 1})
        if frame >= 2 and loaderIdle(renderer)
        {
            return cast(u32, frame + 1)
        }

        Threading.Thread.sleep(Time.Duration.fromMilliseconds(1))
    }

    return SettleLimit
}

// Streams Vitrine's geometry from a new cook directory and measures the path through the cluster
// hierarchies, then with them turned off, so that the dense primitives draw their classic levels.
func measureClusters(gpu: *VulkanDevice, path: string)
{
    let device: IDevice = gpu
    let directory       = cookDirectory()
    defer catch Directory.delete(directory, true)
    let target = expect device.createTarget({width: MeasureWidth, height: MeasureHeight})
    defer device.destroyTarget(target)
    var scene = loadVitrine(path, {deferMeshBuffers: true})
    var world: RenderWorld
    world.extract(ref scene)
    addSun(ref world)

    // The last run cuts the camera's and the shadows' clusters on the GPU, and streams what the
    // GPU's cut asks for. Its measures see only the draws the CPU records: the clusters the GPU
    // draws count neither in its triangles nor in its cluster error.
    for run in 4
    {
        let clusters = run != 1
        let label    = run == 0 ? "clusters-cold" : (run == 3 ? "clusters-gpu" : (clusters ? "clusters" : "classic"))
        var renderer = expect Renderer.create(device, {cook: {directory: directory, racyWindow: 0}})
        measureSettings(ref renderer)
        renderer.settings.gpuCulling       = run == 3
        renderer.settings.gpuShadowCulling = run == 3
        renderer.setMeshLevelFade(0)

        var watch: Time.Stopwatch
        watch.start()
        expect renderer.upload(ref scene)
        let settle = settleView(ref renderer, ref world, farCamera(), target)
        watch.stop()
        let streaming = unwrap renderer.meshStreaming
        if not clusters
        {
            for ref streamed in streaming.meshes
            {
                streamed.clustersFailed = true
            }
        }

        var paged, hierarchies, groups = 0_u32
        for streamed in streaming.meshes
        {
            if streamed.cook.paged
            {
                paged += 1
            }

            if not streamed.clusters.isEmpty()
            {
                hierarchies += 1
                groups      += cast(u32, streamed.clusters.groups.count)
            }
        }

        Console.printf("measure % upload_to_settled_ms=% frames=% streamed=% paged=% hierarchies=% groups=% regions=% read=%\n",
                       label,
                       watch.elapsedMilliseconds(),
                       settle,
                       streaming.meshes.count,
                       paged,
                       hierarchies,
                       groups,
                       renderer.meshStreamingStats().regions,
                       renderer.meshStreamingStats().loader.bytesRead)
        if run == 0
        {
            // The cold run only cooks; its packs serve the measured runs.
            continue
        }

        var pages: Array!{bool}
        discard pageCounts(streaming, ref pages)
        for frame in PathFrames
        {
            discard measureStreamedFrame(label, frame, gpu, ref renderer, ref world, pathCamera(frame), target, ref pages)
        }

        // Settled views of the path: what the cut asks for once every page it wants arrived.
        let views: [4] u32 = [5, ApproachFrames - 1, ApproachFrames + OrbitFrames / 2, ApproachFrames + OrbitFrames - 1]
        for frame in views
        {
            discard settleView(ref renderer, ref world, pathCamera(frame), target)
            let cut = measureStreamedFrame(Format.toString("%-settled", label), frame, gpu, ref renderer, ref world, pathCamera(frame), target, ref pages)
            Swag.require(cut.clusterError <= streaming.levelError, "a settled cut draws beyond its error")
        }

        // A jump from the settled far view to the close view: frames until the cut stops changing
        // and draws within its error.
        discard settleView(ref renderer, ref world, farCamera(), target)
        discard pageCounts(streaming, ref pages)
        var watchJump: Time.Stopwatch
        watchJump.start()
        for frame in SettleLimit
        {
            let cut = measureStreamedFrame(Format.toString("%-jump", label), frame, gpu, ref renderer, ref world, closeCamera(), target, ref pages)
            if frame >= 2 and loaderIdle(ref renderer) and cut.clusterError <= streaming.levelError
            {
                watchJump.stop()
                Console.printf("measure %-jump settled_frames=% settled_ms=%\n", label, frame + 1, watchJump.elapsedMilliseconds())
                break
            }
        }

        let totals = renderer.meshStreamingStats()
        Console.printf("measure % evicted_levels=% released_levels=% frames=%\n", label, totals.evicted, totals.released, renderer.frameStats().frameIndex)
    }

    var cookBytes = 0_u64
    let files     = expect Directory.enumerateFiles(directory, recurse: true)
    for file in files
    {
        cookBytes += file.size
    }

    Console.printf("measure cook-directory files=% bytes=%\n", files.count, cookBytes)
}

// What the GPU culled in the last frame: the instances each occlusion phase drew.
func culledPhases(gpu: IDevice, renderer: *Renderer)->{first: u32, second: u32}
{
    let culled   = renderer.gpuCulling.captured()
    let size     = renderer.gpuCulling.buffers[renderer.gpuCulling.current].outputCapacity * 4
    let readback = expect gpu.createBuffer(BufferDesc{size: size, usage: .CopyDest, memory: .Readback}, [])
    defer gpu.destroyBuffer(readback)

    var commands: CommandList
    commands.barrier(Barrier.ofBuffer(culled.buffer, .AnyRead, .CopySource))
    commands.copyBuffer(culled.buffer, 0, readback, 0, size)
    commands.barrier(Barrier.ofBuffer(culled.buffer, .CopySource, .AnyRead))
    let lists: [1] *const CommandList = [ref commands]
    let ticket = expect gpu.submit(SubmitDesc{lists: lists})
    expect gpu.wait(ticket)
    expect gpu.invalidateBuffer(readback, 0, size)
    let bytes = expect gpu.mapBuffer(readback)
    let words = cast([*] const u32, bytes.buffer)

    var result: #returntype
    for bucket in culled.buckets
    {
        result.first += words[bucket.arguments + 1]
        if renderer.gpuCulling.occludes
        {
            result.second += words[bucket.secondArguments + 1]
        }
    }

    return result
}

// Uploads Vitrine whole, without streaming, and measures the path with CPU culling, with GPU
// culling of the instances and shadow casters in two phases, and through the visibility buffer,
// comparing the images of the last two with the first.
func measureCulling(gpu: *VulkanDevice, path: string)
{
    let device: IDevice = gpu
    let target = expect device.createTarget({width: MeasureWidth, height: MeasureHeight})
    defer device.destroyTarget(target)
    var scene = loadVitrine(path)
    var world: RenderWorld
    world.extract(ref scene)
    addSun(ref world)
    Console.printf("measure scene instances=% slots=% primitive_ids=%\n", world.instanceCount(), world.slotCount(), device.features().primitiveIds)

    var reference: Array!{Pixel.Image}
    let labels:    [4] string = ["cpu", "gpu", "gpu-frustum", "visibility"]
    for label, run in labels
    {
        if run == 3 and not device.features().primitiveIds
        {
            continue
        }

        var renderer = expect Renderer.create(device)
        measureSettings(ref renderer)
        renderer.settings.gpuCulling       = run == 1 or run == 2
        renderer.settings.gpuOcclusion     = run == 1
        renderer.settings.gpuShadowCulling = true
        renderer.settings.visibilityBuffer = run == 3
        expect renderer.upload(ref scene)

        // Pipelines and the first frames out of the measure.
        for frame in 3
        {
            expect renderer.render(ref world, frame == 1 ? closeCamera() : farCamera(), target, {0, 0, 0, 1})
        }

        renderer.viewState.restart()
        var timings: RunTimings
        for frame in PathFrames
        {
            let draws = gpu.stats().draws
            expect renderer.render(ref world, pathCamera(frame), target, {0, 0, 0, 1})
            let image = expect device.readTarget(target)
            timings.add(renderer.frameStats())
            var phases: {first: u32, second: u32}
            if renderer.settings.gpuCulling
            {
                phases = culledPhases(device, ref renderer)
            }

            Console.printf("measure % frame=% draws=% cpu_draws=% first_phase=% second_phase=% triangles=% shadow_views=%\n",
                           label,
                           frame,
                           gpu.stats().draws - draws,
                           renderer.frameSlots[renderer.frameSlot].keys.count,
                           phases.first,
                           phases.second,
                           renderer.meshStreamingStats().drawnTriangles,
                           renderer.shadows.viewCount)
            if run == 0
            {
                reference.add(image)
            }
            else
            {
                let differing = printDifference(Format.toString("%-image", label), frame, image, reference[frame])
                Swag.require(run == 3 or differing == 0, "GPU culling changed the image")
            }
        }

        timings.print(label)
    }
}

#[Swag.TestTag("integration.renderer.vulkan.vitrine")]
#test
{
    let vulkan = expect VulkanDevice.open({shaderFallbacks: false})
    defer VulkanDevice.close(vulkan)
    let device: IDevice = vulkan
    let path = testFixturePath("transparency-vitrine.glb")
    Console.printf("measure device %\n", device.features().identity)
    measureCooks(path)

    measureClusters(vulkan, path)
    measureCulling(vulkan, path)
}
