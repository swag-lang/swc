#global private

using Core, Core.Math, Gpu.Vulkan

// Returns the shadow views of the last frame of `renderer` that it drew.
func drawnShadowViews(renderer: *const Renderer)->u32
{
    var result = 0_u32
    for index in renderer.shadows.viewCount where not renderer.shadows.views[index].retained
    {
        result += 1
    }

    return result
}

// Draws frames until `renderer` retains every shadow view, and returns whether it did.
func retainShadows(renderer: *Renderer, world: *const RenderWorld, camera: OrbitCamera, target: TargetHandle)->bool
{
    for _ in 2 * ShadowView.SettledDraws
    {
        expect renderer.render(world, camera, target, {0, 0, 0, 1})
        if not drawnShadowViews(renderer)
        {
            return true
        }
    }

    return false
}

// Adds to `world` a spot light three meters above `ground`, shining down on what stands there.
func addSpotOver(world: *RenderWorld, ground: Vector3)
{
    let place = Matrix4x4.createLookAt(ground + {0, 3, 0}, ground, {0, 0, 1}).inverted()
    discard world.addLight({kind: .Spot, intensity: 10, range: 6, outerConeAngle: Angle.fromDegrees(25)}, place)
}

// A mask arriving on already resident geometry changes all the shadow
// levels of its instances. The atlas and the pages consume it separately.
#test
{
    var scene = expect Scene.load(testFixturePath("cube.glb"))
    scene.materials[0].alphaMode = .Mask
    var world: RenderWorld
    world.extract(ref scene)
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var renderer = expect Renderer.create(gpu, {quality: .Reference})
    expect renderer.upload(ref scene)
    settleUploadedImages(ref renderer)
    Swag.require(not renderer.meshStreaming)
    renderer.shadows.virtual.serial = 1
    let material = renderer.primitives[0].material
    renderer.retextureCaster(material, cast(u32, TextureSlot.Normal))
    renderer.retextureCaster(material, cast(u32, TextureSlot.MetallicRoughness))
    Swag.require(not renderer.retexturedCasters.count and not renderer.shadows.virtual.retextured.count)
    renderer.retextureCaster(material, cast(u32, TextureSlot.BaseColor))
    Swag.require(renderer.shadows.virtual.retextured.contains(material))
    renderer.retextureCaster(material, cast(u32, TextureSlot.Opacity))
    renderer.streamedCasterChanges(ref world)
    Swag.require(renderer.shadows.virtual.streamed.count == 1)
    Swag.require(renderer.shadows.virtual.streamedParts.count == 1)
    Swag.require(renderer.shadows.virtual.streamedParts[0].levels == Swag.U32.Max)
    Swag.require(renderer.retexturedCasters.contains(material))
    renderer.streamedCasterChanges(ref world)
    Swag.require(not renderer.shadows.virtual.streamedParts.count)

    var expired: StreamingFrameBudget
    expired.clock.start()
    // An arrival during the sweep must revisit placements already consumed.
    renderer.retextureCaster(material, cast(u32, TextureSlot.BaseColor))
    renderer.streamedCasterChanges(ref world, expired)
    Swag.require(renderer.shadows.virtual.streamedParts.count == 1)
    renderer.retextureCaster(material, cast(u32, TextureSlot.Opacity))
    renderer.streamedCasterChanges(ref world, expired)
    Swag.require(not renderer.shadows.virtual.streamedParts.count)
    renderer.streamedCasterChanges(ref world, expired)
    Swag.require(renderer.shadows.virtual.streamedParts.count == 1)
    renderer.streamedCasterChanges(ref world, expired)
    Swag.require(not renderer.shadows.virtual.streamLevels.count)
}

// A stream of many parts must not hold its storage once an update consumed it. A small one keeps it.
#test
{
    let scene = expect Scene.load(testFixturePath("cube.glb"))
    var world: RenderWorld
    world.extract(ref scene)
    var virtual: VirtualShadowMaps
    let part = VirtualPlacement{{}, Matrix4x4.createIdentity(), 0}
    virtual.streamedParts.add(part)
    virtual.update(ref world, {pixelScale: 1}, [], {})
    Swag.require(not virtual.streamedParts.count and virtual.streamedParts.capacity != 0)
    virtual.streamedParts.resize(VirtualShadowMaps.HeldStreamedParts + 1)
    virtual.update(ref world, {pixelScale: 1}, [], {})
    Swag.require(not virtual.streamedParts.count and not virtual.streamedParts.capacity)

    // A small table doubles. A large one reserves only an eighth more than it needs.
    Swag.require(reservedTableRecords(4096, 5000, 4096) == 8192 and reservedTableRecords(0, 65, 64) == 128)
    Swag.require(reservedTableRecords(0, 800_000, 64) == 900_000)
}

// Logical views have separate atlases. A still caster can reuse both tiles,
// but moving it or changing one view's depth bias invalidates its old depth.
#test
{
    let scene = expect Scene.load(testFixturePath("cube.glb"))
    var world: RenderWorld
    world.extract(ref scene)
    addSpotOver(ref world, {})

    var device: RecordingDevice
    let gpu: IDevice = ref device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    expect renderer.upload(ref scene)
    settleUploadedImages(ref renderer)
    var settings = renderer.settings
    settings.solarSky.enabled = false
    settings.shadows.atlasSize = 128
    settings.shadows.localMinSize = 64
    settings.shadows.localMaxSize = 64
    let targetA = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(targetA)
    let targetB = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(targetB)
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    var requests: [2] RenderView = [{view: renderer.createView(), camera: camera, target: targetA, settings: settings},
                                     {view: renderer.createView(), camera: camera, target: targetB, settings: settings}]
    let a = unwrap renderer.stateOf(requests[0].view)
    let b = unwrap renderer.stateOf(requests[1].view)
    expect renderer.renderViews(ref world, requests)
    Swag.require(a.shadows.viewCount == 1 and b.shadows.viewCount == 1)
    Swag.require(not a.shadows.views[0].retained and not b.shadows.views[0].retained)

    requests[1].camera.yaw = Angle.fromDegrees(13)
    expect renderer.renderViews(ref world, requests)
    Swag.require(a.shadows.views[0].retained and b.shadows.views[0].retained)

    let caster = world.instancesOf(0)[0]
    let moved = Matrix4x4.createTranslation({0.2, 0, 0})
    let bounds = world.boxes[caster.slot]
    let moving = world.isMoving(caster.slot)
    let unchanged: [2] InstanceTransformEdit = [{caster, moved}, {caster, world.transform(caster)}]
    Swag.require(world.setTransforms(unchanged) == 0)
    Swag.require(world.boxes[caster.slot].center == bounds.center and world.boxes[caster.slot].extent == bounds.extent)
    Swag.require(world.isMoving(caster.slot) == moving)
    expect renderer.renderViews(ref world, requests)
    Swag.require(a.shadows.views[0].retained and b.shadows.views[0].retained)

    let changed: [1] InstanceTransformEdit = [{caster, moved}]
    Swag.require(world.setTransforms(changed) == 1)
    expect renderer.renderViews(ref world, requests)
    Swag.require(not a.shadows.views[0].retained and not b.shadows.views[0].retained)

    requests[0].settings.shadows.depthBias += 1
    expect renderer.renderViews(ref world, requests)
    Swag.require(not a.shadows.views[0].retained and b.shadows.views[0].retained)
}

// Runs the single-view frame graph with its normal hand-off and alternating mirrors.
func drawRelayedShadows(renderer: *Renderer, worlds: *ViewWorlds, view: *View, request: RenderView)->Pixel.Image
{
    var work  = ViewSceneWork{}
    let world = worlds.nextWorld(renderer, true, ref work)
    let prepare = func|worlds, view, renderer|(_: Threading.TaskJob) fail
    {
        worlds.prepare(view, renderer, true)
    }
    expect renderer.renderPrepared(world, prepare, request)
    return expect Prism.readTarget(renderer.device, request.target)
}

// Fog and light color changes retain identical shadow depths. A moved caster redraws in
// the same frame that receives the new placement, including when a different mirror is used.
#test
{
    var rig = expect GoldenRig.open(checked: true)
    defer rig.close()
    let scene = screenCube()
    expect rig.renderer.upload(ref scene)
    settleUploadedImages(ref rig.renderer)
    var source: RenderWorld
    source.extract(ref scene)
    var spot = Light{kind: .Spot, intensity: 10, range: 6, outerConeAngle: Angle.fromDegrees(25)}
    let place = Matrix4x4.createLookAt({0, 3, 0}, {}, {0, 0, 1}).inverted()
    let light = source.addLight(spot, place)
    var handoff: WorldHandoff
    var view: View
    var worlds: ViewWorlds
    view.attachWorld(ref handoff)
    let target = expect rig.gpu.createTarget({width: 64, height: 64})
    defer rig.gpu.destroyTarget(target)
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    var settings = rig.renderer.settings
    settings.shadows = {enabled: true, atlasSize: 128, localMinSize: 64, localMaxSize: 64}
    let request = RenderView{camera: camera, target: target, settings: settings}
    rig.renderer.retainShadowAtlas = true
    Swag.require(handoff.publish(ref source))
    for _ in 3
    {
        discard drawRelayedShadows(rig.renderer, ref worlds, ref view, request)
    }
    Swag.require(rig.renderer.shadows.viewCount == 1 and drawnShadowViews(rig.renderer) == 0)

    discard source.addFogVolume({density: 0.1}, Matrix4x4.createIdentity())
    spot.color = {1, 0.6, 0.3}
    source.setLight(light, spot)
    Swag.require(handoff.publish(ref source))
    for _ in 2
    {
        discard drawRelayedShadows(rig.renderer, ref worlds, ref view, request)
        Swag.require(drawnShadowViews(rig.renderer) == 0, "a fog or light color update redrew an unchanged shadow view")
    }

    source.setTransform(source.instanceOf(0), Matrix4x4.createTranslation({0.2, 0, 0}))
    Swag.require(handoff.publish(ref source))
    let moved = drawRelayedShadows(rig.renderer, ref worlds, ref view, request)
    Swag.require(drawnShadowViews(rig.renderer) == 1, "the caster moved but the frame reused its previous depth")
    rig.renderer.dropRetainedShadows = true
    let fresh = drawRelayedShadows(rig.renderer, ref worlds, ref view, request)
    Swag.require(moved.pixels.toSlice() == fresh.pixels.toSlice())
}

// A streamed scene at rest retains its shadow views although its streaming stays active. The
// casters keep asking for their levels while no view draws them: none leaves over several times
// the plans an unused level stays. A change of the geometry of one caster draws again only the
// view that sees it, and finer levels that arrive draw their views again.
#test
{
    var files     = documentFiles()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path  = writeSpheresDocument(ref files, 2, 4)
    var scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    var world: RenderWorld
    world.extract(ref scene)
    addSpotOver(ref world, {})
    addSpotOver(ref world, {SphereSpacing, 0, 0})

    var device: RecordingDevice
    let gpu:    IDevice = ref device
    let target = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)

    // From far away the camera needs coarse levels, and the shadow views finer ones.
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    camera.distance *= 20
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {directory: directory, racyWindow: 0}})
    renderer.retainShadowAtlas                = true
    renderer.settings.solarSky.enabled        = false
    renderer.settings.shadows.enabled         = true
    renderer.settings.shadows.virtual.enabled = false
    renderer.settings.shadows.localMinSize    = 256
    renderer.setMeshLevelFade(0)
    renderer.setMeshShadowLevelError(1)
    expect renderer.upload(ref scene)
    settleUploadedImages(ref renderer)
    drawMeshesUntil(ref renderer, ref world, camera, target, func(r: *Renderer)->bool => r.meshStreamingStats().resident == 2)
    Swag.require(renderer.shadows.viewCount == 2 and retainShadows(ref renderer, ref world, camera, target))
    Swag.require(renderer.shadowTriangles == 0)

    let mesh     = ref (unwrap renderer.meshStreaming).meshes[0]
    let resident = mesh.resident
    let released = renderer.meshStreamingStats().released
    Swag.require(mesh.levels.count > 1 and resident + 1 < mesh.levels.count, "the shadow views need no finer level: the test shows nothing")
    var redrawn = 0_u32
    const Frames = 4 * MeshStreaming.RetainedPlans
    for _ in Frames
    {
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
        redrawn += drawnShadowViews(ref renderer)
        Swag.require(mesh.shadow > 0, "a retained caster stops asking for its levels")
    }

    let stats = renderer.meshStreamingStats()
    Swag.require(mesh.resident == resident and stats.released == released and stats.evicted == 0)
    Swag.require(redrawn > 0 and redrawn <= 2 * (Frames / ShadowView.RetainedPlans + 1))

    // A caster gains detail: its shadow still serves, and takes it at its next renewal, however often the
    // detail of the scene changes until then.
    Swag.require(retainShadows(ref renderer, ref world, camera, target))
    redrawn = 0
    for _ in ShadowView.RetainedPlans + 1
    {
        mesh.clusters.residency += 1
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
        redrawn += drawnShadowViews(ref renderer)
    }

    Swag.require(redrawn == 2, "a shadow misses the detail of its caster, or draws again for each change")

    // A view whose casters lacked room draws again, unlike those of earlier plans.
    Swag.require(retainShadows(ref renderer, ref world, camera, target))
    renderer.shadows.castersShort = true
    renderer.shadows.shortPlan    = renderer.shadows.frame + 1
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    Swag.require(drawnShadowViews(ref renderer) == 0)
    renderer.shadows.castersShort = true
    renderer.shadows.shortPlan    = 0
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    Swag.require(drawnShadowViews(ref renderer) == 2)

    // A material whose mask changed does the same, for every view that sees it.
    Swag.require(retainShadows(ref renderer, ref world, camera, target))
    discard renderer.retexturedCasters.add(renderer.primitives[0].material)
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    Swag.require(drawnShadowViews(ref renderer) == 2 and not renderer.retexturedCasters.count)

    // The levels that arrive reach the views, which settle on the finest one.
    Swag.require(retainShadows(ref renderer, ref world, camera, target))
    renderer.setMeshShadowLevelError(0)
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    Swag.require(drawnShadowViews(ref renderer) == 2)
    drawMeshesUntil(ref renderer, ref world, camera, target, func(r: *Renderer)->bool => (unwrap r.meshStreaming).meshes[0].resident == 0)
    renderer.dropRetainedShadows = true
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    let finest = 2 * mesh.levels[0].indexCount / 3
    Swag.require(renderer.shadowTriangles == finest)
    Swag.require(retainShadows(ref renderer, ref world, camera, target))

    // Without room to keep what nothing asks for, the atlas keeps complete shadows, whose casters no
    // longer ask for levels.
    renderer.setMeshMemoryBudget(1)
    Swag.require(retainShadows(ref renderer, ref world, camera, target))
    for _ in 2 * ShadowView.RetainedPlans
    {
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
        Swag.require(drawnShadowViews(ref renderer) == 0)
    }
}

// A caster whose geometry leaves keeps its shadow, and one that gains any detail, or its first
// geometry, draws again.
#test
{
    let coarse = CasterGeometry{resident: 2, indexCount: 30, clusters: 4}
    Swag.require(not coarse.improves(coarse))
    Swag.require(coarse.improves({resident: 1, indexCount: 60, clusters: 4}))
    Swag.require(coarse.improves({resident: 2, indexCount: 30, clusters: 5}))
    Swag.require(coarse.improves({resident: 2, indexCount: 36, clusters: 4}))
    Swag.require(not coarse.improves({resident: 3, indexCount: 12, clusters: 4}))
    Swag.require(CasterGeometry{}.improves({resident: 3, indexCount: 12}))
}

// The demand of the casters lasts longer than a view is retained, then ends.
#test
{
    var demand: CasterDemand
    demand.add(8, 100)
    demand.add(2, 101)
    for plan in 101_u32 to 101 + ShadowView.RetainedPlans
    {
        Swag.require(demand.held(plan) == 8)
    }

    demand.add(3, 101 + 2 * CasterDemand.Plans)
    Swag.require(demand.held(101 + 2 * CasterDemand.Plans) == 3)
    Swag.require(demand.held(101 + 4 * CasterDemand.Plans) == 0)
}

// Cached virtual pages can go quiet before a classic caster's finer level arrives.
#test
{
    let streaming = MeshStreaming.create(null, false)
    defer MeshStreaming.close(streaming)
    streaming.meshes.resize(1)
    streaming.active.add(0)
    streaming.plans = 100
    let mesh = ref streaming.meshes[0]
    mesh.levels.add(StreamedMeshLevel{error: 0.02})
    mesh.levels.add(StreamedMeshLevel{error: 0.2})
    mesh.noteCasterDemand(80, streaming.plans, paged: false)
    mesh.noteCasterDemand(20, streaming.plans, paged: true)
    Swag.require(mesh.shadow == 80)

    streaming.plans += 16
    streaming.resetDrawDemand(holdCasters: false, holdPagedCasters: true)
    Swag.require(mesh.shadow == 20 and streaming.wantedLevel(mesh) == 0)
    streaming.resetDrawDemand(holdCasters: true, holdPagedCasters: false)
    Swag.require(mesh.shadow == 80)
    streaming.resetDrawDemand(holdCasters: false, holdPagedCasters: false)
    Swag.require(mesh.shadow == 0 and streaming.wantedLevel(mesh) == 1)

    streaming.plans += 2 * CasterDemand.Plans
    streaming.resetDrawDemand(holdCasters: true, holdPagedCasters: true)
    Swag.require(mesh.shadow == 0 and streaming.wantedLevel(mesh) == 1)
}
