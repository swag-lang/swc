#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// Vulkan draws and picks the points and lines of a scene, with and without multisampling, and hides
// those behind a surface.
#[Swag.TestTag("integration.renderer.vulkan.marks")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    var renderer     = expect Renderer.create(gpu, {quality: .Reference})
    renderer.settings.neutralLighting = true
    renderer.settings.shadows.enabled = false

    var scene: Scene
    scene.materials.add(Material{baseColor: {1, 0, 0, 1}, unlit: true})
    scene.materials.add(Material{baseColor: {0, 0, 1, 1}, unlit: true})
    var parts: Array!{Primitive}
    var square = primitiveOf(0)
    addQuad(ref square, {-1, -1, 0}, {2, 0, 0}, {0, 2, 0})
    parts.add(#move square)
    placeMesh(ref scene, #move parts)
    for side in 2
    {
        // A line in front on the left and one behind on the right, each with a point at its middle.
        let x    = side ? 0.5_f32 : -0.5
        var mesh: Mesh
        var line = linesOf([Vector3{x, -0.8, 0}, Vector3{x, 0.8, 0}], [0_u32, 1], 1)
        line.size = 3
        mesh.marks.add(line)
        line.kind = .Points
        line.size = 7
        line.positions.clear()
        line.positions.add({x, 0, 0})
        line.indices.clear()
        mesh.marks.add(#move line)
        scene.meshes.add(#move mesh)
        scene.nodes.add(Node{mesh: cast(u32, side + 1), translation: {0, 0, side ? -0.2_f32 : 0.2}})
        scene.roots.add(cast(u32, side + 1))
    }

    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    let camera = OrbitCamera{distance: 3, sceneRadius: 2}
    let target = expect gpu.createTarget({width: 96, height: 96})
    defer gpu.destroyTarget(target)

    // The camera is orthogonal to the square: 96 pixels span 2.49 units at its distance.
    let picking = expect renderer.renderPicking(ref world, camera, target, {})
    Swag.require(picking.hit(28, 40).instance == world.instanceOf(1))
    Swag.require(picking.hit(66, 40).instance == world.instanceOf(0))
    Swag.require((expect renderer.pickPixel(ref world, camera, 96, 96, 28, 40)).instance == world.instanceOf(1))
    for samples in [1_u32, 4]
    {
        renderer.settings.samples = samples
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
        let image = expect Prism.readTarget(gpu, target)
        var blue: [2] u32
        for y in 96_u32
        {
            for x in 96_u32
            {
                let color = image.pixelColor(x, y)
                if color.b > 128 and color.b > color.r
                {
                    blue[x >= 48 ? 1 : 0] += 1
                }
            }
        }

        // About 66 rows of three pixels, wider at the point.
        Swag.require(blue[0] > 150 and blue[0] < 300 and blue[1] == 0, Format.toString("% samples: % and % blue pixels", samples, blue[0], blue[1]))
    }
}
