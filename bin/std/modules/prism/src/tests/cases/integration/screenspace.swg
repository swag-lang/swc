#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

// An axis-aligned box of a test scene.
struct ScreenTestBox
{
    low:  Vector3
    high: Vector3
}

// Adds to `primitive` an axis-aligned box from `low` to `high`, with flat normals: four vertices
// per face and two counter-clockwise triangles seen from outside.
func addBox(primitive: *Prism.Primitive, low, high: Vector3)
{
    let normals: [6] Vector3 = [{1, 0, 0}, {-1, 0, 0}, {0, 1, 0}, {0, -1, 0}, {0, 0, 1}, {0, 0, -1}]
    for normal in normals
    {
        // Two axes across the face, ordered so that their cross product is the normal.
        var u = Vector3{normal.y + normal.z, 0, normal.x}
        if normal.y != 0
        {
            u = {0, 0, normal.y}
        }

        let v      = normal.cross(u)
        let center = (low + high) * 0.5
        let half   = (high - low) * 0.5
        let first  = cast(u32, primitive.positions.count)
        for corner in 4
        {
            let su: f32 = (corner == 1 or corner == 2) ? 1 : -1
            let sv: f32 = corner >= 2 ? 1 : -1
            let p = normal + u * su + v * sv
            primitive.positions.add(center + Vector3{p.x * half.x, p.y * half.y, p.z * half.z})
            primitive.normals.add(normal)
        }

        let indices: [6] u32 = [first, first + 1, first + 2, first, first + 2, first + 3]
        primitive.indices.add(indices)
    }
}

// Adds a mesh of `boxes` with material `material` and a node placing it.
func addBoxes(scene: *Prism.Scene, boxes: [..] const ScreenTestBox, material: u32)
{
    var primitive: Prism.Primitive
    for box in boxes
    {
        addBox(ref primitive, box.low, box.high)
    }

    primitive.material = material
    var mesh: Prism.Mesh
    mesh.primitives.add(#move primitive)
    scene.meshes.add(#move mesh)
    scene.nodes.add(Prism.Node{mesh: cast(u32, scene.meshes.count - 1)})
    scene.roots.add(cast(u32, scene.nodes.count - 1))
}

// Returns the pixel of a `width` by `height` image where `camera` sees `point`, from its top left.
func pixelOf(camera: Prism.OrbitCamera, point: Vector3, width, height: u32)->{x: s32, y: s32}
{
    let m    = camera.viewMatrix().multiplied(camera.projectionMatrix(cast(f32, width) / height))
    let p    = [point.x, point.y, point.z, 1_f32]
    var clip: [4] f32
    for j in 4
    {
        for i in 4
        {
            clip[j] += p[i] * m.m[i, j]
        }
    }

    let x = (clip[0] / clip[3] * 0.5 + 0.5) * width
    let y = (0.5 - clip[1] / clip[3] * 0.5) * height
    return {cast(s32, x), cast(s32, y)}
}

// Returns the mean red of the five by five pixels around `at`.
func meanRed(image: Pixel.Image, at: {x: s32, y: s32})->f32
{
    var total = 0_f32
    for dy in 5
    {
        for dx in 5
        {
            total += cast(f32, image.pixelColor(at.x + cast(s32, dx) - 2, at.y + cast(s32, dy) - 2).r)
        }
    }

    return total / 25
}

// Renders `frames` frames of `world` and returns the image of the last.
func renderFrames(gpu: Prism.IDevice, renderer: *Prism.Renderer, world: *const Prism.RenderWorld, camera: Prism.OrbitCamera, width, height, frames: u32)->Pixel.Image
{
    let target = expect gpu.createTarget({width: width, height: height})
    defer gpu.destroyTarget(target)
    for frames
    {
        expect renderer.render(world, camera, target, {0, 0, 0, 1})
    }

    return expect gpu.readTarget(target)
}

// The ambient occlusion darkens the inner corner of a floor and a wall, and leaves the open floor
// away from the wall unoccluded.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    if not ScreenSpaceLighting.supports(gpu.features())
    {
        return
    }

    var scene: Prism.Scene
    scene.materials.add(Prism.Material{baseColor: {0.8, 0.8, 0.8, 1}, roughness: 0.9})
    let boxes: [2] ScreenTestBox = [{{-4, -0.2, -4}, {4, 0, 4}}, {{-4, 0, -1.2}, {4, 2, -1}}]
    addBoxes(ref scene, boxes, 0)

    var renderer = expect Prism.Renderer.create(gpu)
    renderer.settings.screenSpace.enabled = true
    expect renderer.upload(ref scene)
    renderer.settings.screenSpace.debugView = .AmbientOcclusion
    var world: Prism.RenderWorld
    world.extract(ref scene)

    var camera: Prism.OrbitCamera
    camera.target   = {0, 0.3, 0}
    camera.distance = 4
    camera.pitch    = Angle.fromDegrees(30)
    camera.sceneRadius = 5

    let image  = renderFrames(gpu, ref renderer, ref world, camera, 96, 64, 3)
    let corner = meanRed(image, pixelOf(camera, {0, 0.03, -0.97}, 96, 64))
    let open   = meanRed(image, pixelOf(camera, {0, 0, 1.2}, 96, 64))
    Console.printf("screen-space occlusion: corner %, open floor %\n", corner, open)
    Swag.require(open > 235, "the open floor is unoccluded")
    Swag.require(corner < open * 0.8, "the corner is occluded")
}

// The shading reads the ambient occlusion through its one input: the lit corner of a floor and a
// wall darkens, and the lit open floor keeps its color, against the same frame without it.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    if not ScreenSpaceLighting.supports(gpu.features())
    {
        return
    }

    var scene: Prism.Scene
    scene.materials.add(Prism.Material{baseColor: {0.8, 0.8, 0.8, 1}, roughness: 0.9})
    let boxes: [2] ScreenTestBox = [{{-4, -0.2, -4}, {4, 0, 4}}, {{-4, 0, -1.2}, {4, 2, -1}}]
    addBoxes(ref scene, boxes, 0)

    var camera: Prism.OrbitCamera
    camera.target      = {0, 0.3, 0}
    camera.distance    = 4
    camera.pitch       = Angle.fromDegrees(30)
    camera.sceneRadius = 5

    var corner, open: [2] f32
    for enabled in 2
    {
        var renderer = expect Prism.Renderer.create(gpu)
        renderer.settings.screenSpace.enabled = enabled == 1
        expect renderer.upload(ref scene)
        var world: Prism.RenderWorld
        world.extract(ref scene)
        let image = renderFrames(gpu, ref renderer, ref world, camera, 96, 64, 3)
        corner[enabled] = meanRed(image, pixelOf(camera, {0, 0.03, -0.97}, 96, 64))
        open[enabled]   = meanRed(image, pixelOf(camera, {0, 0, 1.2}, 96, 64))
    }

    Console.printf("screen-space shading: corner % then %, open floor % then %\n", corner[0], corner[1], open[0], open[1])
    Swag.require(corner[1] < corner[0] * 0.9, "the occlusion darkens the lit corner")
    Swag.require(Math.abs(open[1] - open[0]) <= open[0] * 0.03, "the open floor keeps its light")
}

// A mirror floor reflects an emissive cube above it: the reflection view shows its red light
// where the mirror image of the cube is seen, and nothing on the floor beside it.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    if not ScreenSpaceLighting.supports(gpu.features())
    {
        return
    }

    var scene: Prism.Scene
    scene.materials.add(Prism.Material{baseColor: {1, 1, 1, 1}, metallic: 1, roughness: 0.05})
    scene.materials.add(Prism.Material{baseColor: {0, 0, 0, 1}, emissive: {1, 0, 0}, emissiveStrength: 4})
    let floor: [1] ScreenTestBox = [{{-4, -0.2, -4}, {4, 0, 4}}]
    let cube:  [1] ScreenTestBox = [{{-0.4, 0.6, -0.4}, {0.4, 1.4, 0.4}}]
    addBoxes(ref scene, floor, 0)
    addBoxes(ref scene, cube, 1)

    var renderer = expect Prism.Renderer.create(gpu)
    renderer.settings.screenSpace.enabled = true
    expect renderer.upload(ref scene)
    renderer.settings.screenSpace.debugView = .Reflections
    var world: Prism.RenderWorld
    world.extract(ref scene)

    var camera: Prism.OrbitCamera
    camera.target      = {0, 0.5, 0}
    camera.distance    = 4
    camera.pitch       = Angle.fromDegrees(25)
    camera.sceneRadius = 5

    // The mirror image of the cube's center, where the line from the eye to it crosses the floor.
    let eye     = camera.position()
    let mirror  = Vector3{0, -1, 0}
    let crossed = eye + (mirror - eye) * (eye.y / (eye.y - mirror.y))
    let image   = renderFrames(gpu, ref renderer, ref world, camera, 96, 64, 3)
    let seen    = pixelOf(camera, crossed, 96, 64)
    let beside  = pixelOf(camera, {2.5, 0, crossed.z}, 96, 64)
    let red     = image.pixelColor(seen.x, seen.y)
    let empty   = image.pixelColor(beside.x, beside.y)
    Console.printf("screen-space reflection: mirror % % %, beside % % %\n", red.r, red.g, red.b, empty.r, empty.g, empty.b)
    Swag.require(red.r > 100 and cast(s32, red.r) > cast(s32, red.g) * 3, "the mirror shows the red cube")
    Swag.require(empty.r < 30, "the floor beside reflects nothing on screen")
}

// An object that moves right between two frames has motion toward +X in the G-buffer, and the
// still floor has none.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    if not ScreenSpaceLighting.supports(gpu.features())
    {
        return
    }

    var scene: Prism.Scene
    scene.materials.add(Prism.Material{baseColor: {0.8, 0.8, 0.8, 1}})
    let floor: [1] ScreenTestBox = [{{-4, -0.2, -4}, {4, 0, 4}}]
    let cube:  [1] ScreenTestBox = [{{-0.4, 0, -0.4}, {0.4, 0.8, 0.4}}]
    addBoxes(ref scene, floor, 0)
    addBoxes(ref scene, cube, 0)

    var renderer = expect Prism.Renderer.create(gpu)
    renderer.settings.screenSpace.enabled = true
    expect renderer.upload(ref scene)
    renderer.settings.screenSpace.debugView   = .MotionVectors
    renderer.settings.screenSpace.motionRange = 0.05
    var world: Prism.RenderWorld
    world.extract(ref scene)

    var camera: Prism.OrbitCamera
    camera.target      = {0, 0.4, 0}
    camera.distance    = 4
    camera.pitch       = Angle.fromDegrees(20)
    camera.sceneRadius = 5

    let target = expect gpu.createTarget({width: 96, height: 64})
    defer gpu.destroyTarget(target)
    let moving = world.instanceOf(1)
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    world.setTransform(moving, Matrix4x4.createTranslation({0.1, 0, 0}))
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    let image = expect gpu.readTarget(target)

    let onCube  = pixelOf(camera, {0.1, 0.4, 0.4}, 96, 64)
    let onFloor = pixelOf(camera, {2, 0, 1.5}, 96, 64)
    let moved   = image.pixelColor(onCube.x, onCube.y)
    let still   = image.pixelColor(onFloor.x, onFloor.y)
    Console.printf("screen-space motion: cube % %, floor % %\n", moved.r, moved.g, still.r, still.g)
    Swag.require(moved.r > 150, "the cube moves toward +X")
    Swag.require(Math.abs(cast(s32, still.r) - 128) <= 3 and Math.abs(cast(s32, still.g) - 128) <= 3, "the floor does not move")
}

// Every screen-space pass of a frame is timed on the GPU, and the test prints what each costs,
// with ambient occlusion, reflections and diffuse light at half resolution, against the same
// frames without them. Each pass keeps its shortest time over the frames after a warm-up, and
// the frame its shortest GPU time, which other work on a shared machine only lengthens.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    if not ScreenSpaceLighting.supports(gpu.features())
    {
        return
    }

    var scene: Prism.Scene
    scene.materials.add(Prism.Material{baseColor: {0.8, 0.8, 0.8, 1}, metallic: 0.5, roughness: 0.3})
    scene.materials.add(Prism.Material{baseColor: {0, 0, 0, 1}, emissive: {1, 0.2, 0}, emissiveStrength: 4})
    let room: [3] ScreenTestBox = [{{-4, -0.2, -4}, {4, 0, 4}}, {{-4, 0, -1.2}, {4, 2, -1}}, {{-2.2, 0, -1}, {-2, 2, 2}}]
    let cube: [1] ScreenTestBox = [{{-0.4, 0.6, -0.4}, {0.4, 1.4, 0.4}}]
    addBoxes(ref scene, room, 0)
    addBoxes(ref scene, cube, 1)

    var camera: Prism.OrbitCamera
    camera.target      = {0, 0.5, 0}
    camera.distance    = 4
    camera.pitch       = Angle.fromDegrees(25)
    camera.sceneRadius = 5

    const Names: [14] string = ["g-buffer", "hierarchical depth", "half-resolution signal guide", "ambient occlusion", "ambient occlusion history",
                                "reflection trace", "reflection resolve", "reflections", "diffuse trace", "diffuse resolve", "diffuse blur",
                                "indirect diffuse", "lit scene copy", "forward"]
    const WarmUp = 8
    const Frames = 32
    var gpuMs: [2] f64
    var best:  [14] f64
    for enabled in 2
    {
        var renderer = expect Prism.Renderer.create(gpu)
        renderer.settings.screenSpace.enabled         = enabled == 1
        renderer.settings.screenSpace.diffuse.enabled = true
        expect renderer.upload(ref scene)
        var world: Prism.RenderWorld
        world.extract(ref scene)

        let target = expect gpu.createTarget({width: 320, height: 180})
        defer gpu.destroyTarget(target)
        gpuMs[enabled] = Swag.F64.Max
        for i in Frames
        {
            expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
            let stats = renderer.frameStats()
            if i < WarmUp or not stats.gpuTimed
            {
                continue
            }

            Swag.require(stats.passesMs <= stats.gpuMs)
            gpuMs[enabled] = Math.min(gpuMs[enabled], stats.gpuMs)
            if enabled
            {
                for name, j in Names
                {
                    let ms = stats.passMs(name)
                    if ms > 0
                    {
                        best[j] = best[j] == 0 ? ms : Math.min(best[j], ms)
                    }
                }
            }
        }
    }

    for name, j in Names
    {
        Swag.require(best[j] > 0, "a screen-space pass is timed")
        Console.printf("screen-space cost at 320x180: % % ms\n", name, best[j])
    }

    Console.printf("screen-space cost at 320x180: frame GPU best % ms without, % ms with\n", gpuMs[0], gpuMs[1])
}
