#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

// Adds a mesh of one axis-aligned box from `low` to `high`, with flat normals, and a node placing it.
func addOcclusionBox(scene: *Prism.Scene, low, high: Vector3)
{
    var primitive: Prism.Primitive
    let normals:   [6] Vector3 = [{1, 0, 0}, {-1, 0, 0}, {0, 1, 0}, {0, -1, 0}, {0, 0, 1}, {0, 0, -1}]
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
            let p       = normal + u * su + v * sv
            primitive.positions.add(center + Vector3{p.x * half.x, p.y * half.y, p.z * half.z})
            primitive.normals.add(normal)
        }

        let indices: [6] u32 = [first, first + 1, first + 2, first, first + 2, first + 3]
        primitive.indices.add(indices)
    }

    var mesh: Prism.Mesh
    mesh.primitives.add(#move primitive)
    scene.meshes.add(#move mesh)
    scene.nodes.add(Prism.Node{mesh: cast(u32, scene.meshes.count - 1)})
    scene.roots.add(cast(u32, scene.nodes.count - 1))
}

// Returns the mean red of the five by five pixels around the pixel where `camera` sees `point`
// in a `width` by `height` image, from 0 to 255.
func occlusionAt(image: Pixel.Image, camera: Prism.OrbitCamera, point: Vector3, width, height: u32)->f32
{
    let m = camera.viewMatrix().multiplied(camera.projectionMatrix(cast(f32, width) / height))
    let p = [point.x, point.y, point.z, 1_f32]
    var clip: [4] f32
    for j in 4
    {
        for i in 4
        {
            clip[j] += p[i] * m.m[i, j]
        }
    }

    let x     = cast(s32, (clip[0] / clip[3] * 0.5 + 0.5) * width)
    let y     = cast(s32, (0.5 - clip[1] / clip[3] * 0.5) * height)
    var total = 0_f32
    for dy in 5
    {
        for dx in 5
        {
            total += cast(f32, image.pixelColor(x + cast(s32, dx) - 2, y + cast(s32, dy) - 2).r)
        }
    }

    return total / 25
}

// A floor runs under a ceiling slab `Height` meters above it. With a radius `Radius` and almost
// no fade, a cosine-distributed ray from the floor deep under the slab is blocked when it meets
// the ceiling within the radius, at cos(theta) above Height / Radius: the cosine-weighted share of
// those directions is 1 - (Height / Radius)^2, so the visibility is (Height / Radius)^2. The
// camera looks under the slab from its side, where the depth buffer shows the floor and the slab's
// edge but not the ceiling over the floor, so only rays through the scene measure it. The open
// floor beside the slab stays unoccluded.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    const Height = 0.5_f32
    const Radius = 1.0_f32
    const Width  = 96_u32
    const Rows   = 64_u32

    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    if not TracedReflections.supports(gpu.features()) or not RayScene.isSupported(gpu)
    {
        return
    }

    var scene: Prism.Scene
    scene.materials.add(Prism.Material{baseColor: {0.8, 0.8, 0.8, 1}, roughness: 0.9})
    addOcclusionBox(ref scene, {-6, -0.2, -6}, {6, 0, 6})
    addOcclusionBox(ref scene, {-6, Height, -6}, {6, Height + 0.1, 0})

    // The occlusion traces the scene in frames that trace it for the reflections.
    var renderer = expect Prism.Renderer.create(gpu)
    renderer.settings.screenSpace.enabled             = true
    renderer.settings.screenSpace.occlusion.traced    = true
    renderer.settings.screenSpace.occlusion.resolution = .Full
    renderer.settings.screenSpace.occlusion.radius    = Radius
    renderer.settings.screenSpace.occlusion.falloff   = 0.01
    renderer.settings.screenSpace.occlusion.rays      = 4
    renderer.settings.tracedReflections.enabled       = true
    renderer.settings.screenSpace.debugView           = .AmbientOcclusion
    expect renderer.upload(ref scene)
    var world: Prism.RenderWorld
    world.extract(ref scene)

    var camera: Prism.OrbitCamera
    camera.target      = {0, 0, -1}
    camera.distance    = 4
    camera.pitch       = Angle.fromDegrees(10)
    camera.sceneRadius = 8

    let target = expect gpu.createTarget({width: Width, height: Rows})
    defer gpu.destroyTarget(target)
    for 48
    {
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    }

    let image    = expect gpu.readTarget(target)
    let covered  = occlusionAt(image, camera, {0, 0, -1}, Width, Rows) / 255
    let open     = occlusionAt(image, camera, {0, 0, 1.2}, Width, Rows) / 255
    let expected = (Height / Radius) * (Height / Radius)
    Console.printf("traced occlusion: under the slab % (expected %), open floor %\n", covered, expected, open)
    Swag.require(Math.abs(covered - expected) < 0.06, "the traced visibility under the slab differs from the analytic share")
    Swag.require(open > 0.95, "the open floor is unoccluded")
}
