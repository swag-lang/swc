#global internal

using Core, Core.Math

// In-code scenes of the render graph goldens: small, deterministic, and made of what the renderer
// decides on, not of what it shows.

// Returns the lights of a studio: a sun, a point light above the floor and a spot light, as
// light nodes of `scene`.
func addStudioLights(scene: *Scene)
{
    let first = cast(u32, scene.lights.count)
    scene.lights.add(Light{kind: .Directional, intensity: 3})
    scene.lights.add(Light{kind: .Point, intensity: 40, range: 12})
    scene.lights.add(Light{kind: .Spot, intensity: 60, range: 14, outerConeAngle: Angle.fromDegrees(35)})
    let sun = Quaternion.fromAxisAngle({1, 0, 0}, -Math.ConstF32.Pi / 3)
    scene.nodes.add(Node{light: first, rotation: sun})
    scene.roots.add(cast(u32, scene.nodes.count - 1))
    scene.nodes.add(Node{light: first + 1, translation: {1.5, 2.5, 1}})
    scene.roots.add(cast(u32, scene.nodes.count - 1))
    scene.nodes.add(Node{light: first + 2, translation: {-2, 3, 2}, rotation: Quaternion.fromAxisAngle({1, 0, 0}, -Math.ConstF32.Pi / 2)})
    scene.roots.add(cast(u32, scene.nodes.count - 1))
}

// Returns a floor under a `columns` by `rows` grid of unit cubes two units apart, which is what a
// view culls instance by instance, lit by [[addStudioLights]] when `lit`.
func gridScene(columns, rows: u32, lit: bool = true)->Scene
{
    var result = screenCube()
    result.nodes.clear()
    result.roots.clear()
    let width = cast(f32, columns) * 2 + 2
    let depth = cast(f32, rows) * 2 + 2
    var floor: Primitive
    addQuad(ref floor, {-width * 0.5, -0.5, depth * 0.5}, {width, 0, 0}, {0, 0, -depth})
    var mesh: Mesh
    mesh.primitives.add(#move floor)
    result.meshes.add(#move mesh)
    result.nodes.add(Node{mesh: 1})
    result.roots.add(0)
    for row in rows
    {
        for column in columns
        {
            let x = (cast(f32, column) - cast(f32, columns - 1) * 0.5) * 2
            let z = (cast(f32, row) - cast(f32, rows - 1) * 0.5) * 2
            result.nodes.add(Node{mesh: 0, translation: {x, 0, z}})
            result.roots.add(cast(u32, result.nodes.count - 1))
        }
    }

    if lit
    {
        addStudioLights(ref result)
    }

    return result
}

// Returns the grid with a blue pane of half-transparent glass standing in front of it.
func glassScene(lit: bool = true)->Scene
{
    var result = gridScene(2, 2, lit)
    result.materials.add(Material{baseColor: {0.2, 0.5, 0.9, 0.5}, alphaMode: .Blend})
    var pane = primitiveOf(1)
    addQuad(ref pane, {-1.5, -0.5, 1.8}, {3, 0, 0}, {0, 2, 0})
    var mesh: Mesh
    mesh.primitives.add(#move pane)
    result.meshes.add(#move mesh)
    result.nodes.add(Node{mesh: cast(u32, result.meshes.count - 1)})
    result.roots.add(cast(u32, result.nodes.count - 1))
    return result
}

// Returns the cheapest settings of the goldens: one sample, no sky, no screen-space effect, no
// global illumination, no fog, no bloom, no metering. A golden turns on what it observes.
func graphSettings()->RenderSettings
{
    return cpuRenderSettings()
}
