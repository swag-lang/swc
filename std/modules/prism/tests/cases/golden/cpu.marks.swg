#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// Returns a box on a floor with its edges drawn, a helix of colored points around it, a blended line
// across the front and a line of a tenth of a unit on the floor.
func workshop()->Scene
{
    var result: #returntype
    result.materials.add(lambertian({0.6, 0.6, 0.6}))
    result.materials.add(lambertian({0.2, 0.35, 0.6}))
    result.materials.add(Material{baseColor: {1, 0.45, 0.05, 1}})
    result.materials.add(Material{baseColor: {0.3, 1, 0.4, 0.5}, alphaMode: .Blend})
    result.materials.add(Material{baseColor: {0.1, 0, 0, 1}, emissive: {0.6, 0.1, 0.1}})

    var floor: Array!{Primitive}
    var ground = primitiveOf(0)
    addQuad(ref ground, {-2.5, 0, 2.5}, {5, 0, 0}, {0, 0, -5})
    floor.add(#move ground)
    placeMesh(ref result, #move floor)
    addBoxNode(ref result, {-1, 0, -1}, {1, 1.6, 1})
    result.meshes[1].primitives[0].material = 1

    var edges = MarkSet{kind: .Lines, material: 2}
    for corner in 8_u32
    {
        edges.positions.add({corner & 1 ? 1.0_f32 : -1, corner & 2 ? 1.6_f32 : 0, corner & 4 ? 1.0_f32 : -1})
        for axis in [1_u32, 2, 4] where not (corner & axis)
        {
            edges.indices.add([corner, corner | axis])
        }
    }

    result.meshes[1].marks.add(#move edges)

    var helix = MarkSet{kind: .Points}
    for index in 90
    {
        let turn  = cast(f32, index) / 90
        let angle = Angle.fromDegrees(turn * 1080)
        helix.positions.add({angle.cos() * 1.7, 0.1 + turn * 2, angle.sin() * 1.7})
        helix.colors.add({turn, 1 - turn, 0.5, 1})
    }

    result.meshes[1].marks.add(#move helix)
    var band = linesOf([Vector3{-2, 0.8, 1.9}, Vector3{2, 0.8, 1.9}], [0_u32, 1], 3)
    band.size = 5
    result.meshes[0].marks.add(#move band)
    var border = linesOf([Vector3{-2.2, 0, 2.2}, Vector3{2.2, 0, 2.2}, Vector3{2.2, 0, -2.2}], [0_u32, 1, 1, 2], 4)
    border.size = 0.1
    border.unit = .Scene
    result.meshes[0].marks.add(#move border)
    result.lights.add(Light{kind: .Directional, intensity: 1})
    result.nodes.add(Node{light: 0, rotation: Quaternion.fromAxisAngle({1, 0, 0}, Angle.fromDegrees(-50).radians)})
    result.roots.add(2)
    return result
}

// Lines and points draw with the triangles, hidden by the ones in front, and hide what is behind.
#[Swag.TestTag("golden")]
#test
{
    var rig = expect GoldenRig.open()
    defer rig.close()
    var scene = workshop()
    let still = expect rig.shoot(ref scene, 128)
    goldenCheck(ref still, "cpu/marks/workshop")

    // The marks of a node move and hide with it, and no marks draw the scene as without any.
    var world: RenderWorld
    world.extract(ref scene)
    let camera = orbit(ref scene, 35, 20)
    scene.nodes[1].visible = false
    world.refresh(ref scene, [1])
    let hidden = expect rig.frame(ref world, camera, 128, 128)
    goldenCheck(ref hidden, "cpu/marks/hidden")
    scene.nodes[1].visible     = true
    scene.nodes[1].translation = {0.5, 0, 0}
    world.refresh(ref scene, [1])
    let moved = expect rig.frame(ref world, camera, 128, 128)
    goldenCheck(ref moved, "cpu/marks/moved")
}

// Marks cover the samples of a multisampled target, and an orthographic camera keeps their size.
#[Swag.TestTag("golden")]
#test
{
    var rig = expect GoldenRig.open()
    defer rig.close()
    rig.renderer.settings.samples = 4
    let scene = workshop()
    expect rig.renderer.upload(ref scene)
    settleUploadedImages(rig.renderer)
    var world: RenderWorld
    world.extract(ref scene)
    var camera = orbit(ref scene, 35, 20)
    camera.halfHeight = camera.sceneRadius
    let image = expect rig.twice(ref world, camera, 128, 128)
    goldenCheck(ref image, "cpu/marks/orthographic")
}
