#global private

using Core, Core.Math

// Returns a unit cube with one red material.
func profiledCube()->Prism.Scene
{
    var result:    #returntype
    var primitive: Prism.Primitive
    for corner in 8
    {
        primitive.positions.add({(corner & 1) ? 0.5 : -0.5, (corner & 2) ? 0.5 : -0.5, (corner & 4) ? 0.5 : -0.5})
    }

    let faces: [36] u32 = [0, 2, 3, 0, 3, 1, 4, 5, 7, 4, 7, 6, 0, 1, 5, 0, 5, 4,
                           2, 6, 7, 2, 7, 3, 0, 4, 6, 0, 6, 2, 1, 3, 7, 1, 7, 5]
    primitive.indices.add(faces)
    var mesh: Prism.Mesh
    mesh.primitives.add(#move primitive)
    result.meshes.add(#move mesh)
    result.materials.add(Prism.Material{baseColor: {0.8, 0.05, 0.05, 1}})
    result.nodes.add(Prism.Node{mesh: 0})
    result.roots.add(0)
    return result
}

// A real frame times every pass on the GPU: each pass takes time, and the passes, which run one
// after another, add up to no more than the GPU time of the frame. Measuring frames reads their
// results without waiting, so no validation message appears for queries read too early.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    Swag.require(gpu.features().timestamps)

    let scene    = profiledCube()
    var renderer = expect Prism.Renderer.create(gpu, {quality: .Reference})
    renderer.profiler().setPipelineStatistics(true)
    expect renderer.upload(ref scene)
    var world: Prism.RenderWorld
    world.extract(ref scene)
    var camera: Prism.OrbitCamera
    camera.yaw   = Angle.fromDegrees(30)
    camera.pitch = Angle.fromDegrees(20)
    camera.fit(scene.bounds())

    let target = expect gpu.createTarget({width: 128, height: 96})
    defer gpu.destroyTarget(target)

    // Two frames are in flight: the results of a frame are read when its slot comes back.
    for 4
    {
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    }

    let stats = renderer.frameStats()
    Swag.require(stats.frameIndex >= 1 and stats.gpuTimed)
    Swag.require(stats.passes.count >= 3 and stats.gpuMs > 0)
    var sum: f64 = 0
    for pass in stats.passes
    {
        Swag.require(pass.gpuMs > 0 and pass.endMs <= stats.gpuMs)
        sum += pass.gpuMs
    }

    Swag.require(sum == stats.passesMs and sum <= stats.gpuMs)
    Swag.require(stats.passMs("forward") > 0 and stats.passMs("output") > 0)
    Swag.require(stats.criticalPathMs >= stats.gpuMs and stats.frameMs > 0)
    if gpu.features().calibratedTimestamps
    {
        Swag.require(stats.gpuStart.isValid())
        Swag.require(stats.gpuStart.monotonicNs + stats.gpuStart.maxDeviationNs >= stats.startNs)
        Swag.require(stats.gpuStart.monotonicNs <= renderer.profiler().now() + stats.gpuStart.maxDeviationNs)
    }

    if gpu.features().pipelineStatistics
    {
        var forward: Prism.PipelineStatistics
        for pass in stats.passes where pass.name == "forward"
        {
            forward = pass.pipeline
        }

        Swag.require(forward.measured and forward.inputPrimitives == 12)
        Swag.require(forward.vertexInvocations > 0 and forward.fragmentInvocations > 0)
    }

    renderer.profiler().setPipelineStatistics(false)
    for 4
    {
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    }

    for pass in renderer.frameStats().passes
    {
        Swag.require(not pass.pipeline.measured)
    }
}

// A view hands out a copy of the measures of its frames, with the jobs of its own thread, and
// stops measuring when asked.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let view = expect Prism.View.open(shaderFallbacks: false)
    defer Prism.View.close(view)
    var scene = profiledCube()
    var camera: Prism.OrbitCamera
    camera.fit(scene.bounds())
    view.setScene(#move scene)
    for 4
    {
        discard expect view.render(camera, 64, 48, {0, 0, 0, 1})
    }

    let stats = view.frameStats()
    Swag.require(stats.gpuTimed and stats.passMs("forward") > 0 and stats.passesMs <= stats.gpuMs)
    Swag.require(stats.jobMs("readback") == 0 and stats.jobMs("copy readback pixels") > 0)

    view.setHud({frameRate: false})
    view.setProfiling(false)
    for 3
    {
        discard expect view.render(camera, 64, 48, {0, 0, 0, 1})
    }

    Swag.require(view.frameStats().frameIndex <= stats.frameIndex + 2)
}

// A native host can bind and invoke view commands and get typed results without GUI or MCP.
#[Swag.TestTag("integration.renderer.vulkan.commands")]
#test
{
    let view = expect Prism.View.open(shaderFallbacks: false)
    defer Prism.View.close(view)
    var scene = profiledCube()
    var camera: Prism.OrbitCamera
    camera.fit(scene.bounds())
    view.setScene(#move scene)
    let previous = camera
    let provider = Prism.ViewCommands{view: view, camera: ref camera,
                                      cameraChanged: func|view, ref camera|()->Prism.CameraChange
                                      {
                                          return {frameRequest: view.request(camera, 64, 48, {0, 0, 0, 1})}
                                      }}
    var catalog: Commands.Catalog
    expect provider.register(ref catalog, "main", "Headless View")
    expect catalog.run("main", Prism.ViewCommands.SetPipelineStatistics.name, ["--enabled=true"])

    var invalid: Swag.Error
    catch catalog.run("main", Prism.ViewCommands.Camera.name, ["--yaw-degrees=20", "--pitch-degrees=-90", "--distance=1", "--x=0", "--y=0", "--z=0"]) into invalid
    Swag.require(invalid.value() != null and camera.position() == previous.position())

    var change: Prism.CameraChange
    expect catalog.run("main", Prism.ViewCommands.Camera.name, ["--yaw-degrees=20", "--pitch-degrees=-15", "--distance=4", "--x=1", "--y=2", "--z=3"], func|ref change|(value) fail
    {
        if value is Prism.CameraChange as cameraChange
        {
            change = deref cameraChange
        }
    })
    Swag.require(change.frameRequest != 0 and camera.target == Math.Vector3{1, 2, 3} and camera.distance == 4)

    for 4
    {
        discard expect view.render(camera, 64, 48, {0, 0, 0, 1})
    }

    var gotTimings = false
    expect catalog.run("main",
                       Prism.ViewCommands.Timings.name,
                       receive: func|ref gotTimings|(value) fail
                       {
                           if value is Prism.FrameTimings as stats
                           {
                               for pass in stats.passes where pass.name == "forward" and pass.gpuMs > 0
                               {
                                   gotTimings = stats.measured and stats.gpuTimed
                               }
                           }
                       })
    Swag.require(gotTimings)
}

// The view catalog reads live state and requests picks without asking for another display frame.
#[Swag.TestTag("integration.renderer.vulkan.commands")]
#test
{
    let view = expect Prism.View.open(shaderFallbacks: false)
    defer Prism.View.close(view)
    var scene = profiledCube()
    var camera: Prism.OrbitCamera
    camera.fit(scene.bounds())
    view.setScene(#move scene)
    let provider = Prism.ViewCommands{view: view, camera: ref camera,
                                      cameraChanged: func|view, ref camera|()->Prism.CameraChange
                                      {
                                          return {frameRequest: view.request(camera, 64, 48, {0, 0, 0, 1})}
                                      }}
    var catalog: Commands.Catalog
    var loading = provider
    loading.cameraReady = false
    expect loading.register(ref catalog, "loading", "Loading View")
    var invalid: Swag.Error
    catch catalog.run("loading", Prism.ViewCommands.ReadCamera.name) into invalid
    Swag.require(invalid.value() != null)
    expect catalog.run("loading", Prism.ViewCommands.Status.name)
    expect catalog.run("loading", Prism.ViewCommands.CookStats.name)

    expect provider.register(ref catalog, "main", "Headless View")

    var unavailable: Prism.ViewPick
    expect catalog.run("main", Prism.ViewCommands.Pick.name, ["--x=32", "--y=24"], func|ref unavailable|(value) fail
    {
        if value is Prism.ViewPick as result
        {
            unavailable = deref result
        }
    })
    Swag.require(not unavailable.available)

    var moved: Prism.CameraChange
    expect catalog.run("main", Prism.ViewCommands.MoveCamera.name, ["--yaw-degrees=10", "--dolly-factor=2"], func|ref moved|(value) fail
    {
        if value is Prism.CameraChange as result
        {
            moved = deref result
        }
    })
    Swag.require(moved.frameRequest != 0 and Math.abs(camera.yaw.toDegrees() - 10) < 1e-4)

    var status:     Prism.ViewStatus
    var statusWait: Time.Stopwatch
    statusWait.start()
    while statusWait.elapsedMilliseconds() < 60_000
    {
        expect catalog.run("main",
                           Prism.ViewCommands.Status.name,
                           receive: func|ref status|(value) fail
                           {
                               if value is Prism.ViewStatus as result
                               {
                                   status = deref result
                               }
                           })
        if status.completedFrame == moved.frameRequest
        {
            break
        }

        Threading.Thread.sleep(5_ms)
    }

    Swag.require(status.requestedFrame == moved.frameRequest and status.completedFrame == moved.frameRequest)
    Swag.require(status.failure.isEmpty() and status.drawnMeshRegions == 0)
    let statusJson = expect Mcp.runTargetCommand(ref catalog, #raw """{"target":"main","name":"prism.view.status"}""")
    Swag.require(Utf8.contains(statusJson, "drawnMeshRegions"))
    let pixel = expect Mcp.runTargetCommand(ref catalog, #raw """{"target":"main","name":"prism.view.pick","arguments":["--x=32","--y=24"]}""")
    Swag.require(Utf8.contains(pixel, #raw """"hit":true"""))
    let stale = view.pickFrame(32, 24, moved.frameRequest + 1)
    Swag.require(not stale.available and stale.frameRequest == moved.frameRequest)
    let outside = view.pickFrame(64, 24)
    Swag.require(outside.available and not outside.inBounds and not outside.hit)
    Swag.require(view.takePickingFrame(moved.frameRequest).size().width == 0)
    let serial   = view.requestPick(32, 24, moved.frameRequest)
    let canceled = view.requestPick(0, 0, moved.frameRequest)
    view.cancelPick(canceled)
    var demand:   Prism.ViewPick
    var received = false
    var pickWait: Time.Stopwatch
    pickWait.start()
    while not received and pickWait.elapsedMilliseconds() < 60_000
    {
        received = view.takePick(serial, ref demand)
        if not received
        {
            Threading.Thread.sleep(2_ms)
        }
    }

    Swag.require(received and demand.hit and demand.frameRequest == moved.frameRequest)
    Swag.require(not view.takePick(serial, ref demand) and not view.takePick(canceled, ref demand))
    Swag.require(view.status().requestedFrame == moved.frameRequest)

    let pose = expect Mcp.runTargetCommand(ref catalog, #raw """{"target":"main","name":"prism.view.camera.get"}""")
    Swag.require(Utf8.contains(pose, "verticalFovDegrees"))
    let cooks = expect Mcp.runTargetCommand(ref catalog, #raw """{"target":"main","name":"prism.view.cookStats"}""")
    Swag.require(Utf8.contains(cooks, "textures") and Utf8.contains(cooks, "bc1") and Utf8.contains(cooks, "bc5"))
    Swag.require(view.takeActivity().has(.Upload))

    catch catalog.run("main", Prism.ViewCommands.Pick.name, ["--x=32"]) into invalid
    Swag.require(invalid.value() != null)
    catch catalog.run("main", Prism.ViewCommands.MoveCamera.name, ["--dolly-factor=0"]) into invalid
    Swag.require(invalid.value() != null and view.status().requestedFrame == moved.frameRequest)

    view.setPresentedFrame(moved.frameRequest)
    camera.target.x += 100
    for 4
    {
        discard expect view.render(camera, 64, 48, {0, 0, 0, 1})
    }

    let older = view.pickFrame(32, 24, moved.frameRequest)
    let newer = view.pickFrame(32, 24)
    Swag.require(older.hit and older.frameRequest == moved.frameRequest)
    Swag.require(newer.available and newer.inBounds and not newer.hit)
    view.setPresentedFrame(0)
    discard expect view.render(camera, 64, 48, {0, 0, 0, 1})
    Swag.require(not view.pickFrame(32, 24, moved.frameRequest).available)
}
