#global if #command == Swag.CompilerCommand.Test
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
    var renderer = expect Prism.Renderer.create(gpu)
    renderer.settings.screenSpace.enabled = false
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
    Swag.require(stats.jobMs("readback") > 0 and stats.waitMs >= stats.jobMs("readback"))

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

    var invalid: Swag.Error
    catch catalog.run("main", Prism.ViewCommands.Camera.name,
        ["--yaw-degrees=20", "--pitch-degrees=-90", "--distance=1", "--x=0", "--y=0", "--z=0"]) into invalid
    Swag.require(invalid.value() != null and camera.position() == previous.position())

    var change: Prism.CameraChange
    expect catalog.run("main", Prism.ViewCommands.Camera.name,
        ["--yaw-degrees=20", "--pitch-degrees=-15", "--distance=4", "--x=1", "--y=2", "--z=3"],
        func|ref change|(value) fail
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
    expect catalog.run("main", Prism.ViewCommands.Timings.name, receive: func|ref gotTimings|(value) fail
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
