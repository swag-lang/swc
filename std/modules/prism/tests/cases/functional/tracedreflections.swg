#global private

using Core, Core.Math

// The baked shadow key shares the shape word and must not hide a punctual light from glass.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    let lights = [TracedLight.from(RenderLight.from({kind: .Rect, bakedShadowKey: 3})),
                  TracedLight.from(RenderLight.from({kind: .Point, bakedShadowKey: 1})),
                  TracedLight.from(RenderLight.from({kind: .Spot, bakedShadowKey: 0xFFFFFF}))]
    var lamps: GlassReflectionLights
    defer lamps.data.release(gpu)
    let tree = expect lamps.prepare(gpu, lights)
    Swag.require(tree != 0, "glass has no hierarchy for keyed punctual lights")

    let bytes = device.contents[lamps.data.buffer.id - 1].toSlice()
    let words = cast([*] const u32, bytes.buffer)
    Swag.require(words[11] == 2, "the only leaf should contain the point and the spot")
    let first = words[0] * 4
    Swag.require((words[first] == 1 and words[first + 4] == 2) or (words[first] == 2 and words[first + 4] == 1))
}

// Returns how many live passes of the last frame of `renderer` are named `name`.
func tracedPasses(renderer: *const Renderer, name: string)->u32
{
    var result = 0_u32
    for pass in renderer.graph.passes where pass.live and pass.name == name
    {
        result += 1
    }

    return result
}

// Uploads a scene of one unit cube to `renderer` and renders `frames` frames of it on the
// recording device at a 4:3 aspect ratio.
func renderTracedCube(device: *RecordingDevice, renderer: *Renderer, frames: u32, mirrorLast: bool = false, height: u32 = 24, checkFrameUpload = false, width = 0_u32)
{
    let gpu:       IDevice = device
    var scene:     Scene
    var primitive: Primitive
    for corner in 8
    {
        primitive.positions.add({(corner & 1) ? 0.5 : -0.5, (corner & 2) ? 0.5 : -0.5, (corner & 4) ? 0.5 : -0.5})
    }

    let faces: [36] u32 = [0, 2, 3, 0, 3, 1, 4, 5, 7, 4, 7, 6, 0, 1, 5, 0, 5, 4,
                           2, 6, 7, 2, 7, 3, 0, 4, 6, 0, 6, 2, 1, 3, 7, 1, 7, 5]
    primitive.indices.add(faces)
    var mesh: Mesh
    mesh.primitives.add(#move primitive)
    scene.meshes.add(#move mesh)
    scene.materials.add(Material{baseColor: {0.8, 0.8, 0.8, 1}, roughness: 0.3})
    scene.nodes.add(Node{mesh: 0})
    scene.roots.add(0)

    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    let target = expect gpu.createTarget({width: width ? width : height * 4 / 3, height: height})
    defer gpu.destroyTarget(target)
    for frame in frames
    {
        if mirrorLast and frame + 1 == frames
        {
            scene.nodes[0].scale = {-1, 1, 1}
            world.refresh(ref scene, [0_u32])
        }

        let first = device.bufferWrites.count
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})

        if checkFrameUpload and frame > 0
        {
            let buffer = renderer.rayScene.frameArray.buffer
            var writes = 0_u32
            for write in device.bufferWrites[first until device.bufferWrites.count] where write.buffer == buffer.id
            {
                writes += 1
            }

            Swag.require(writes == 1, "the trace frame constants were uploaded more than once")
            let bytes  = device.contents[buffer.id - 1].toSlice()
            let record = cast(*const Shading.TraceFrame, bytes.buffer)
            Swag.require(record.hasTop() == gpu.features().rayQuery)
            Swag.require(record.top == renderer.rayStructures.frameTopAddress())
        }
    }
}

// With the screen-space lighting, the first frame already traces the reflections: the top level
// of the traced scene is built, then the trace, resolve, shared temporal denoiser and composition
// run after the screen-space passes and before the forward pass, with one history more. The
// recording device checks the state of every resource each pass reads or writes.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Reference})
    renderer.settings.screenSpace.enabled       = true
    renderer.settings.tracedReflections.enabled = true
    renderTracedCube(ref device, ref renderer, 1)

    Swag.require(tracedPasses(ref renderer, "ray scene top") == 1)
    Swag.require(tracedPasses(ref renderer, "traced reflection trace") == 1)
    Swag.require(tracedPasses(ref renderer, "traced reflection resolve") == 1)
    Swag.require(tracedPasses(ref renderer, "traced reflections") == 1)
    Swag.require(tracedPasses(ref renderer, "reflection trace") == 0)
    Swag.require(renderer.graph.historyCount() == 6)

    var order: Array!{string}
    for pass in renderer.graph.passes where pass.live
    {
        order.add(pass.name)
    }

    func indexOf(names: Array!{string}, name: string)->u64
    {
        for item, i in names where item == name
        {
            return i
        }

        return Swag.U64.Max
    }

    Swag.require(indexOf(order, "clear reflection misses") < indexOf(order, "traced reflection screen"))
    Swag.require(indexOf(order, "traced reflection screen") < indexOf(order, "traced reflection trace"))
    Swag.require(indexOf(order, "traced reflection trace") < indexOf(order, "traced reflection resolve"))
    Swag.require(indexOf(order, "traced reflection resolve") < indexOf(order, "traced reflections"))
    Swag.require(indexOf(order, "traced reflections") < indexOf(order, "traced reflection composition"))
    Swag.require(indexOf(order, "traced reflection composition") < indexOf(order, "forward"))

    renderTracedCube(ref device, ref renderer, 2)
    Swag.require(tracedPasses(ref renderer, "ray scene top") == 0, "the static cube reuses its top level")
    Swag.require(tracedPasses(ref renderer, "reflections") == 0)
    Swag.require(tracedPasses(ref renderer, "traced reflection screen") == 1)
    Swag.require(tracedPasses(ref renderer, "traced reflections") == 1)
    Swag.require(tracedPasses(ref renderer, "traced reflection composition") == 1)
    Swag.require(renderer.graph.historyCount() == 6)

    // Mirroring the cube preserves its box but changes its transform.
    renderTracedCube(ref device, ref renderer, 2, true)
    Swag.require(tracedPasses(ref renderer, "ray scene top") == 1, "an instance transform invalidates the top level")
    Swag.require(renderer.rayScene.ordered[0].toWorld[0].x == -1)
}

// A settled frame writes its final tracing constants once in either traversal mode.
#test
{
    for hardware in [true, false]
    {
        var device: RecordingDevice
        device.featureSet.rayQuery = hardware
        let gpu: IDevice = ref device
        var renderer     = expect Renderer.create(gpu, {quality: .Reference})
        renderer.settings.screenSpace.enabled       = true
        renderer.settings.tracedReflections.enabled = true
        renderTracedCube(ref device, ref renderer, 2, checkFrameUpload: true)
    }
}

// A scene drawn before its top level exists starts with the software trace. The frames that have
// one use the hardware trace, and a trace adopted from a background compiler keeps its stand-in.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    for adopted in [false, true]
    {
        var reflections: TracedReflections
        defer reflections.release(gpu)
        expect reflections.prepare(gpu, {enabled: true}, {enabled: true}, 32, 24, false, adopted)
        let software = reflections.traceFor(false)
        Swag.require(software.isValid() and not reflections.traces.find(.Panes, true).isValid())

        expect reflections.prepare(gpu, {enabled: true}, {enabled: true}, 32, 24, true, adopted)
        Swag.require(reflections.traceFor(false) == software)
        Swag.require((reflections.traceFor(true) == software) == adopted, "the software trace stands for the hardware one")
    }
}

// Traced views share the same static punctual table. An authored light edit, a change to the
// sun, or a headlight change in an unlit world needs a new upload.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Reference})
    renderer.settings.screenSpace.enabled       = true
    renderer.settings.tracedReflections.enabled = true
    renderTracedCube(ref device, ref renderer, 1)

    func punctualUploadBytes(device: *RecordingDevice, renderer: *Renderer, world: *const RenderWorld, headlight: TracedLight, sun: RenderLight)->u64
    {
        let gpu: IDevice = device
        let first        = device.bufferWrites.count
        expect renderer.rayScene.prepareFrame(gpu, world, {}, unwrap renderer.frameEnvironment, renderer.clampSampler, renderer.baker.brdfTable, headlight, sun)
        let buffer = renderer.rayScene.punctualArray.buffer.id
        var bytes  = 0_u64
        for write in device.bufferWrites[first until device.bufferWrites.count] where write.buffer == buffer
        {
            bytes += write.size
        }

        return bytes
    }

    const Count = 1024
    var world: RenderWorld
    var last:  LightHandle
    for index in Count
    {
        last = world.addLight({kind: .Point, color: {1, 1, 1}, intensity: 1},
                              Matrix4x4.createTranslation({cast(f32, index), 0, 0}))
    }

    var headlight = TracedLight{direction: {0, 0, -1}, radiance: {1, 1, 1}}
    discard punctualUploadBytes(ref device, ref renderer, ref world, headlight, {})
    headlight.direction = {1, 0, 0}
    Swag.require(punctualUploadBytes(ref device, ref renderer, ref world, headlight, {}) == 0,
                 "camera motion uploaded the static punctual table")
    Swag.require(renderer.rayScene.frame.counts[1] == Count and renderer.rayScene.frame.counts[2] == 0)

    world.setLight(last, {kind: .Point, color: {1, 1, 1}, intensity: 3})
    Swag.require(punctualUploadBytes(ref device, ref renderer, ref world, headlight, {}) == Count * #sizeof(TracedLight))
    Swag.require(renderer.rayScene.punctual.back().radiance.x == 3)

    var sun = RenderLight{live: true, kind: .Directional, direction: {0, -1, 0}, radiance: {1, 1, 1}}
    discard punctualUploadBytes(ref device, ref renderer, ref world, headlight, sun)
    Swag.require(renderer.rayScene.frame.counts[1] == Count + 1 and renderer.rayScene.frame.counts[2] == 1)
    Swag.require(punctualUploadBytes(ref device, ref renderer, ref world, headlight, sun) == 0)
    sun.radiance = {2, 1, 1}
    Swag.require(punctualUploadBytes(ref device, ref renderer, ref world, headlight, sun) == (Count + 1) * #sizeof(TracedLight))
    Swag.require(renderer.rayScene.punctual[0].radiance.x == 2)

    var empty: RenderWorld
    discard punctualUploadBytes(ref device, ref renderer, ref empty, headlight, {})
    headlight.direction = {-1, 0, 0}
    Swag.require(punctualUploadBytes(ref device, ref renderer, ref empty, headlight, {}) == #sizeof(TracedLight))
    Swag.require(renderer.rayScene.frame.counts[1] == 1 and renderer.rayScene.frame.counts[2] == 1)
    Swag.require(renderer.rayScene.punctual[0].direction.x == -1)
}

// An abandoned graph must not consume pending builds. The next graph builds both levels,
// and a third graph can import the top level without adding any passes.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Reference})
    renderer.settings.screenSpace.enabled       = true
    renderer.settings.tracedReflections.enabled = true
    renderTracedCube(ref device, ref renderer, 1)

    var structures: RayTracingScene
    defer structures.release(gpu)
    expect structures.build(gpu, ref renderer.rayScene)
    var graph: RenderGraph
    defer graph.release(gpu)
    var recorders: Array!{IRenderPass}
    let before = device.builds
    for attempt in 3
    {
        graph.begin()
        recorders.clear()
        expect structures.prepareFrame(gpu, ref renderer.rayScene)
        let top = structures.declare(ref graph, ref recorders)
        Swag.require(top.isValid() and graph.accelerationStructure(top).id == structures.top.id)
        Swag.require(recorders.count == (attempt < 2 ? 2 : 0))
        if attempt == 0
        {
            continue
        }

        expect graph.execute(gpu, recorders.toSlice())
        structures.submitted()
        Swag.require(device.builds == before + 2)
    }
}

// A top level larger than one batch of records receives every record at its own place, in leaf order.
#test
{
    const Count = 8192 + 40
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Reference})
    renderer.settings.screenSpace.enabled       = true
    renderer.settings.tracedReflections.enabled = true
    renderTracedCube(ref device, ref renderer, 1)

    let rays = ref renderer.rayScene
    var world: RenderWorld
    let scene = screenCube()
    world.extract(ref scene)
    for index in cast(u32, world.slotCount()) until Count
    {
        discard world.add(0, Matrix4x4.createTranslation({cast(f32, index % 97) * 3, cast(f32, index / 97) * 3, 0}))
    }

    rays.place(ref world)
    var structures: RayTracingScene
    defer structures.release(gpu)
    expect structures.build(gpu, rays)
    expect structures.prepareFrame(gpu, rays)
    Swag.require(structures.placed == Count and rays.placedCount() == Count)
    let bytes   = device.contents[structures.instanceBuffer.id - 1].toSlice()
    let records = cast([*] const AccelerationInstance, bytes.buffer)
    for index in Count
    {
        let row = rays.ordered[index].toWorld[1]
        Swag.require((records[index].customIndexMask & 0xFFFFFF) == index)
        Swag.require(records[index].transform[3] == rays.ordered[index].toWorld[0].w and records[index].transform[7] == row.w)
    }
}

// Probe and reflection updates share the persistent radiance cache with graph-ordered writes.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Reference})
    renderer.settings.screenSpace.enabled        = true
    renderer.settings.tracedReflections.enabled  = true
    renderer.settings.globalIllumination.enabled = true
    renderer.settings.globalIllumination.useRadianceCache = true
    renderTracedCube(ref device, ref renderer, 1)

    var cacheWriters: Array!{string}
    for pass in renderer.graph.passes where pass.live
    {
        for access in renderer.graph.accesses[pass.firstAccess until pass.firstAccess + pass.accessCount]
        {
            if access.usage == .StorageWrite and renderer.graph.resources[access.resource].name == "probe radiance cache"
            {
                cacheWriters.add(pass.name)
            }
        }
    }

    Swag.require(cacheWriters.contains("probe radiance cache"))
    Swag.require(cacheWriters.contains("traced reflection trace"))

    // The probes may write on the compute queue. The cache then reaches the reflections through a
    // handoff to the graphics queue: each barrier continues from the state the previous one left.
    var state        = ResourceState.ShaderWrite
    var queue        = QueueKind.Graphics
    var written      = false
    var cacheOrdered = false
    let cacheBuffer  = renderer.globalIllumination.cache.buffer
    for pass, i in renderer.graph.passes where pass.live
    {
        for barrier in renderer.graph.barriersBefore({cast(u32, i + 1)}) where written and barrier.resource == .Buffer and barrier.buffer.id == cacheBuffer.id
        {
            Swag.require(barrier.before == state and barrier.fromQueue == queue, "a barrier of the cache skips a state")
            state        = barrier.after
            queue        = barrier.toQueue
            cacheOrdered = pass.name == "traced reflection trace" and state == .ShaderWrite
        }

        if pass.name == "probe radiance cache"
        {
            written = true
            queue   = pass.queue
        }
    }

    Swag.require(cacheOrdered, "no barrier orders the probe and reflection writes to the cache")
}

// Global illumination still builds and traces the software BVH when ray queries are unavailable.
#test
{
    var device: RecordingDevice
    device.featureSet.rayQuery = false
    let gpu: IDevice = ref device
    var renderer     = expect Renderer.create(gpu, {quality: .Reference})
    renderer.settings.globalIllumination.enabled = true
    renderer.settings.globalIllumination.useRadianceCache = true
    renderTracedCube(ref device, ref renderer, 1)

    Swag.require(renderer.globalIllumination.active)
    Swag.require(tracedPasses(ref renderer, "probe trace") == 1)
    Swag.require(tracedPasses(ref renderer, "probe radiance cache") == 1)
    Swag.require(not renderer.rayStructures.isBuilt())
}

// At half resolution the traced reflections share the screen-space passes' guide of their rays;
// at full resolution, which no screen-space signal uses by default, the full-resolution guide is
// declared for them, after the trace and before the resolve.
#test
{
    for variant in 2
    {
        var device: RecordingDevice
        let gpu:    IDevice = ref device
        var renderer        = expect Renderer.create(gpu, {quality: .Reference})
        renderer.settings.screenSpace.enabled          = true
        renderer.settings.tracedReflections.enabled    = true
        renderer.settings.tracedReflections.resolution = variant == 1 ? .Full : .Half
        renderTracedCube(ref device, ref renderer, 2, height: 960)
        Swag.require(tracedPasses(ref renderer, "signal guide") == variant)
        Swag.require(tracedPasses(ref renderer, "traced reflection resolve") == 1)
        if variant == 1
        {
            var trace, guide, resolve: u64
            for pass, i in renderer.graph.passes where pass.live
            {
                if pass.name == "traced reflection trace"
                {
                    trace = i
                }
                else if pass.name == "signal guide"
                {
                    guide = i
                }
                else if pass.name == "traced reflection resolve"
                {
                    resolve = i
                }
            }

            Swag.require(trace < guide and guide < resolve)
        }
    }
}

// A full DCI 4K frame fits its miss list in a 128 MiB storage range. A tighter
// limit is checked before reflection passes declare an oversized resource.
#test
{
    var device: RecordingDevice
    device.featureSet.maxStorageBufferBytes = 128 * 1024 * 1024
    let gpu: IDevice = ref device
    var renderer = expect Renderer.create(gpu, {quality: .Reference})
    renderer.settings.resolution.maxPixels  = 0
    renderer.settings.screenSpace.enabled = true
    renderer.settings.tracedReflections   = {enabled: true, resolution: .Full}
    const Width  = 4096_u32
    const Height = 2160_u32
    const Bytes  = 16 + cast(u64, Width) * Height * 4
    renderTracedCube(ref device, ref renderer, 1, height: Height, width: Width)
    Swag.require(tracedPasses(ref renderer, "traced reflection trace") == 1)
    Swag.require(tracedPasses(ref renderer, "size reflection miss dispatch") == 1)

    var checked = false
    for resource in renderer.graph.resources where resource.name == "reflection screen misses"
    {
        Swag.require(resource.bufferDesc.size == Bytes, Format.toString("miss buffer has % bytes, expected %", resource.bufferDesc.size, Bytes))
        checked = true
    }

    Swag.require(checked)
    device.featureSet.maxStorageBufferBytes = Bytes - 1
    var refused = false
    catch renderer.tracedReflections.prepare(gpu, renderer.settings.tracedReflections, renderer.settings.screenSpace, Width, Height, false, false)
    {
        refused = true
    }

    Swag.require(refused)

    device.featureSet.maxStorageBufferBytes = 128 * 1024 * 1024
    renderer.settings.tracedReflections.resolution = .Half
    renderTracedCube(ref device, ref renderer, 1, height: Height, width: Width)
    Swag.require(tracedPasses(ref renderer, "traced reflection trace") == 1)
    Swag.require(tracedPasses(ref renderer, "size reflection miss dispatch") == 0)
}

// Without hardware ray queries the compute BVH traces from the first frame.
// Screen hits feed the shared reflection history once previous lighting is available.
#test
{
    var device: RecordingDevice
    device.featureSet.rayQuery = false
    let gpu: IDevice = ref device
    var renderer     = expect Renderer.create(gpu, {quality: .Reference})
    renderer.settings.screenSpace.enabled       = true
    renderer.settings.tracedReflections.enabled = true
    renderTracedCube(ref device, ref renderer, 1)

    Swag.require(tracedPasses(ref renderer, "ray scene top") == 0)
    Swag.require(tracedPasses(ref renderer, "traced reflection trace") == 1)
    Swag.require(tracedPasses(ref renderer, "traced reflection resolve") == 1)
    Swag.require(tracedPasses(ref renderer, "traced reflections") == 1)
    Swag.require(tracedPasses(ref renderer, "reflection trace") == 0)

    renderTracedCube(ref device, ref renderer, 2)
    Swag.require(tracedPasses(ref renderer, "ray scene top") == 0)
    Swag.require(tracedPasses(ref renderer, "reflections") == 0)
    Swag.require(tracedPasses(ref renderer, "traced reflection screen") == 1)
    Swag.require(tracedPasses(ref renderer, "traced reflections") == 1)
    Swag.require(tracedPasses(ref renderer, "traced reflection composition") == 1)
}

// Tracing requires the setting, the screen-space G-buffer and compute support.
#test
{
    for variant in 3
    {
        var device: RecordingDevice
        if variant == 2
        {
            device.featureSet.compute = false
        }

        let gpu: IDevice = ref device
        var renderer     = expect Renderer.create(gpu, {quality: .Reference})
        renderer.settings.screenSpace.enabled       = variant != 1
        renderer.settings.tracedReflections.enabled = variant != 0
        renderTracedCube(ref device, ref renderer, 2)
        Swag.require(tracedPasses(ref renderer, "traced reflection trace") == 0)
        Swag.require(tracedPasses(ref renderer, "traced reflections") == 0)
        Swag.require(tracedPasses(ref renderer, "ray scene top") == 0)
    }
}

// A traced hit samples the view binding with its raster transform and display decoding.
#test
{
    const Stage = #run testStage("viewHitColors", """
        struct HitColorsPush
        {
            scene: TraceScene
            tables, params: U32x4
        }

        #[Swag.Shader.Compute(1)]
        func viewHitColors(push: HitColorsPush)
        {
            let at = TraceCoordinates{uv: [0.25, 0.5]}
            let mask = push.scene.viewColorMask(0)
            let output = writableAt!{F32x4}(push.tables.x)
            output[0] = push.scene.hitColor(0, 0, ref at, .BaseColor, MapBaseColor, push.tables.y, push.tables.z, mask)
            output[1] = push.scene.hitColor(0, 0, ref at, .Emissive, MapEmissive, push.tables.y, push.tables.z, mask)
            output[2] = push.scene.hitColor(1, 0, ref at, .BaseColor, MapBaseColor, push.tables.y, push.tables.z, push.scene.viewColorMask(1))
        }
        """, files: [SwagScreenSpace, RayScene.SwagRays, RayScene.SwagSurface])
    const Base = cast(u32, Shading.SurfaceMap.BaseColor)
    const Emission = cast(u32, Shading.SurfaceMap.Emissive)
    const MapWords = cast(u32, #offsetof(Shading.MaterialConstants.maps) / 4)
    var materials: [2] Shading.MaterialConstants
    materials[0].emissive.w = cast #bit (f32, (1_u32 << Base) | (1_u32 << Emission))
    materials[0].mappings[Base * 2] = [1, 0, 0.5, 0]
    materials[0].mappings[Base * 2 + 1] = [0, 1, 0, 0]
    materials[0].mappings[Emission * 2] = [1, 0, 0, 0]
    materials[0].mappings[Emission * 2 + 1] = [0, 1, 0, 0]
    var frame: Shading.TraceFrame
    frame.counts.w = Shading.FrameViewTextures
    var trial: StageTrial
    trial.add([frame])
    trial.add(materials)
    trial.addEmpty(3 * 16)
    trial.addTexture(2, 1, .Rgba32Float, cast([2] Shading.F32x4, [[0, 0.5, 0, 1], [0.5, 0, 0, 1]]))
    trial.addTexture(1, 1, .Rgba32Float, cast([1] Shading.F32x4, [[0, 0, 0.4, 1]]))
    trial.links.add({0, #offsetof(Shading.TraceFrame.materialTable) / 4, 1})
    for slot in [Base, Emission]
    {
        trial.links.add({1, MapWords + 2 * slot, 3})
        trial.links.add({1, MapWords + 2 * slot + 1, 5})
    }

    trial.run!{TestTracePush}({compute: Stage, name: "test.viewHitColors"}, {}, func(push: *TestTracePush, tables: [..] const u32)
    {
        push.scene.world.w = tables[0]
        push.tables = [tables[2], tables[4], tables[5], 0]
    })
    let colors = cast([*] const Shading.F32x4, trial.results[2].toSlice().buffer)
    const LinearHalf = 0.21404114_f32
    Swag.require(Swag.vecAll(Swag.abs(colors[0] - cast(Shading.F32x4, [LinearHalf, 0, 0, 1])) < 1e-5))
    Swag.require(Swag.vecAll(Swag.abs(colors[1] - cast(Shading.F32x4, [0, LinearHalf, 0, 1])) < 1e-5))
    Swag.require(Swag.vecAll(colors[2] == cast(Shading.F32x4, [0, 0, 0.4, 1])))
}

// Imported view textures are available to both the async probes and the graphics reflection trace.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    renderer.settings.screenSpace.enabled = true
    renderer.settings.globalIllumination.enabled = true
    renderer.settings.tracedReflections.enabled = true
    let scene = screenCube()
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    let feed = expect gpu.createTarget({width: 16, height: 16, sampled: true})
    let output = expect gpu.createTarget({width: 24, height: 16})
    defer gpu.destroyTarget(output)
    defer gpu.destroyTarget(feed)
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    let binding: [1] ViewTexture = [{material: 0, target: feed}]
    var request: [1] RenderView = [{view: renderer.createView(), camera: camera, target: output, settings: renderer.settings, textures: binding}]
    expect renderer.renderViews(ref world, request)
    Swag.require((renderer.rayScene.frame.counts.w & Shading.FrameViewTextures) != 0)
    var probe, reflection: bool
    for pass in renderer.graph.passes where pass.live
    {
        for access in renderer.graph.accesses[pass.firstAccess until pass.firstAccess + pass.accessCount]
        where access.usage == .Sampled and renderer.graph.resources[access.resource].name == "view texture"
        {
            let probePass = pass.name == "probe trace" or pass.name == "probe trace (hardware)"
            probe      = probe or probePass and pass.queue == .Compute
            reflection = reflection or pass.name == "traced reflection trace" and pass.queue == .Graphics
        }
    }

    Swag.require(probe and reflection, "both queues must declare the view texture before sampling it")
    request[0].textures = []
    expect renderer.renderViews(ref world, request)
    Swag.require((renderer.rayScene.frame.counts.w & Shading.FrameViewTextures) == 0)
    for resource in renderer.graph.resources
    {
        Swag.require(resource.name != "view texture")
    }
}
