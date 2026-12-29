#global private

using Core, Core.Math, Core.Threading

// A simulation update in the host graph reaches the same two views as a
// synchronous render of that updated world, before the host consumes the outputs.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    var scene = screenCube()
    expect renderer.upload(ref scene)

    let expected = expect gpu.createTarget({width: 32, height: 24})
    let actual = expect gpu.createTarget({width: 32, height: 24})
    let expectedSide = expect gpu.createTarget({width: 20, height: 28})
    let actualSide = expect gpu.createTarget({width: 20, height: 28})
    defer
    {
        gpu.destroyTarget(actualSide)
        gpu.destroyTarget(expectedSide)
        gpu.destroyTarget(actual)
        gpu.destroyTarget(expected)
    }

    var camera: OrbitCamera
    camera.fit(scene.bounds())
    var side = camera
    side.orbit(Angle.fromDegrees(75), Angle.fromDegrees(20))
    let settings = RenderSettings{neutralLighting: true, toneMapper: .Clamp, samples: 1}
    let offset = Vector3{0.18, 0.1, 0}
    var reference: RenderWorld
    reference.extract(ref scene)
    reference.setTransform(reference.instanceOf(0), Matrix4x4.createTranslation(offset))
    let direct: [2] RenderView = [
        {view: renderer.createView(), target: expected, camera: camera, settings: settings},
        {view: renderer.createView(), target: expectedSide, camera: side, settings: settings}]
    expect renderer.renderViews(ref reference, direct)

    var world: RenderWorld
    var graph: TaskGraph
    var executor: Swag.Executor
    executor.start()
    defer executor.close()
    let animation = graph.add(func|ref world, ref scene|(_) { world.extract(ref scene) })
    let physics = graph.add(func|ref world, offset|(_) { world.setTransform(world.instanceOf(0), Matrix4x4.createTranslation(offset)) })
    graph.precede(animation, physics)
    let hosted: [2] RenderView = [
        {view: renderer.createView(), target: actual, camera: camera, settings: settings},
        {view: renderer.createView(), target: actualSide, camera: side, settings: settings}]
    var reports: [2] ViewSubmission
    let completed = expect renderer.scheduleViews(ref graph, ref world, hosted, reports, [physics], workers: 1, executor: ref executor)
    var consumed = false
    let consumer = graph.addCaller(func|ref consumed, ref reports|(_)
    {
        Swag.require(reports[0].status == .Submitted and reports[1].status == .Submitted)
        consumed = true
    })
    graph.precede(completed, consumer)
    expect graph.run()
    Swag.require(consumed)

    for ref report in reports
    {
        expect report.waitForUses(gpu)
        Swag.require(expect report.pollReady(gpu))
    }

    Swag.require(countDifferent(expect readTarget(gpu, actual), expect readTarget(gpu, expected)) == 0)
    Swag.require(countDifferent(expect readTarget(gpu, actualSide), expect readTarget(gpu, expectedSide)) == 0)
    Swag.require(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}
