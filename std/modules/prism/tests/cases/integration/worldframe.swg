#global private

using Core, Core.Math

// A queued frame uses the camera and placement generation that were published
// together, even after the simulation changes the camera and reuses a slot.
// Cancelling and retrying a view keeps the packet's origin and simulation tick paired.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    renderer.settings.neutralLighting = true
    renderer.settings.shadows.enabled = false
    renderer.settings.samples = 1

    var scene: Scene
    scene.materials.add(lambertian({0.7, 0.3, 0.1}))
    var wall = primitiveOf(0)
    addQuad(ref wall, {-1, -1, 0}, {2, 0, 0}, {0, 2, 0})
    var walls: Array!{Primitive}
    walls.add(#move wall)
    placeMesh(ref scene, #move walls)
    expect renderer.upload(ref scene)

    const Width  = 48_u32
    const Height = 40_u32
    let target = expect gpu.createTarget({width: Width, height: Height})
    defer gpu.destroyTarget(target)
    let view = renderer.createView()
    defer renderer.destroyView(view)

    var source, mirror: RenderWorld
    source.extract(ref scene)
    let old = source.instanceOf(0)
    let orbit = OrbitCamera{distance: 4, sceneRadius: 2}
    let projection = Matrix4x4.createPerspective(Math.ConstF32.Pi / 4, cast(f32, Width) / Height, 0.1, 30)
    var camera = RenderCamera{view: Matrix4x4.createLookAt({0, 0, 4}, {}, {0, 1, 0}), projection: projection}
    let request = RenderView{view: view, target: target, camera: orbit, settings: renderer.settings,
                             explicitCamera: ref camera, background: {0, 0, 0, 1}}
    expect renderer.renderViews(ref source, [request])
    let expected = expect readTarget(gpu, target)
    Swag.require(expected.pixelColor(Width / 2, Height / 2).r > 0)

    var handoff: WorldHandoff
    var frame: WorldFrameSnapshot
    Swag.require(handoff.publishFrame(ref source, [request], 100, originRevision: 8))
    source.remove(old)
    let reused = source.add(0, Matrix4x4.createTranslation({0, 0, 1}))
    Swag.require(reused.slot == old.slot and reused.generation != old.generation)
    camera.view = Matrix4x4.createLookAt({1, 0, 4}, {}, {0, 1, 0})

    Swag.require(handoff.receiveFrame(ref mirror, ref frame) == 1 and frame.simulationTick() == 100)
    Swag.require(frame.originRevision() == 8)
    var first: [1] ViewSubmission
    expect renderer.renderViews(ref mirror, frame.views(), first)
    Swag.require(first[0].status == .Submitted and first[0].originRevision == 8)
    Swag.require(first[0].simulationTick.known and first[0].simulationTick.value == 100)
    let received = expect readTarget(gpu, target)
    Swag.require(received.pixels.toSlice() == expected.pixels.toSlice())
    let oldPick = expect renderer.pickPixel(ref mirror, frame.views()[0].camera, Width, Height, Width / 2, Height / 2)
    Swag.require(oldPick.instance == old and Math.abs(oldPick.position.z) < 0.001)

    Swag.require(handoff.publishFrame(ref source, [request], 101, originRevision: 9))
    Swag.require(handoff.receiveFrame(ref mirror, ref frame) == 1 and frame.simulationTick() == 101)
    Swag.require(frame.originRevision() == 9)
    var graph: Threading.TaskGraph
    var second = first
    let cancel = graph.addCaller(func(job) { job.graph().cancel() })
    discard expect renderer.scheduleViews(ref graph, ref mirror, frame.views(), second, [cancel])
    expect graph.run()
    Swag.require(second[0].status == .Skipped and
                 not second[0].serial and
                 not second[0].originRevision and
                 not second[0].simulationTick.known)
    Swag.require(mirror.originRevision == 9 and frame.simulationTick() == 101)

    graph.reset()
    discard expect renderer.scheduleViews(ref graph, ref mirror, frame.views(), second)
    expect graph.run()
    Swag.require(second[0].status == .Submitted and second[0].originRevision == 9)
    Swag.require(second[0].simulationTick.known and second[0].simulationTick.value == 101)
    Swag.require(first[0].originRevision == 8 and second[0].serial == first[0].serial + 1)
    let newPick = expect renderer.pickPixel(ref mirror, frame.views()[0].camera, Width, Height, Width / 2, Height / 2)
    Swag.require(newPick.instance == reused and Math.abs(newPick.position.z - 1) < 0.001)
    Swag.require(not mirror.contains(oldPick.instance))

    Swag.require(handoff.publishFrame(ref source, [request], 102, originRevision: 10))
    Swag.require(handoff.receiveFrame(ref mirror, ref frame) == 1 and frame.simulationTick() == 102)
    Swag.require(frame.originRevision() == 10 and mirror.originRevision == 10)
    expect second[0].waitForUses(gpu)
    let state = unwrap renderer.stateOf(view)
    state.frameProfiler.collect(gpu)
    let measured = unwrap renderer.frameStats(view)
    Swag.require(measured.submissionSerial == second[0].serial and measured.originRevision == 9)
    Swag.require(measured.simulationTick.known and measured.simulationTick.value == 101)
    Swag.require(measured.tickets == second[0].tickets)
    Swag.require(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}
