#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

// A sun turned to shine down, a point light in a group moved along X, a spot light, and a hidden
// group holding a light and a mesh.
func litScene()->Scene
{
    var result: #returntype
    var mesh:   Mesh
    var part:   Primitive
    let corners: [3] Vector3 = [{0, 0, 0}, {1, 0, 0}, {0, 1, 0}]
    let indices: [3] u32     = [0, 1, 2]
    part.positions.add(corners)
    part.indices.add(indices)
    mesh.primitives.add(#move part)
    result.meshes.add(#move mesh)

    result.lights.add(Light{kind: .Directional, color: {1, 0.5, 0.25}, intensity: 4})
    result.lights.add(Light{kind: .Point, intensity: 10, range: 5})
    result.lights.add(Light{kind: .Spot,
                            intensity: 2,
                            innerConeAngle: Angle.fromDegrees(20),
                            outerConeAngle: Angle.fromDegrees(40)})

    // 0: sun, rotated so that -Z points down.
    result.nodes.add(Node{light: 0, rotation: Quaternion.fromAxisAngle({1, 0, 0}, -Math.ConstF32.Pi / 2)})

    // 1: group moved along X and scaled, 2: its point light.
    var group = Node{translation: {3, 0, 0}, scale: {2, 2, 2}}
    group.children.add(2)
    result.nodes.add(#move group)
    result.nodes.add(Node{light: 1, translation: {0, 1, 0}})

    // 3: spot light at the origin, shining along -Z.
    result.nodes.add(Node{light: 2})

    // 4: hidden group, 5: its light, 6: its mesh.
    var hidden = Node{visible: false}
    hidden.children.add(5)
    hidden.children.add(6)
    result.nodes.add(#move hidden)
    result.nodes.add(Node{light: 1})
    result.nodes.add(Node{mesh: 0})

    let roots: [4] u32 = [0, 1, 3, 4]
    result.roots.add(roots)
    return result
}

// Each light a visible node places becomes one world light, placed by its node's world transform
// with its range and intensity untouched by the node's scale.
#test
{
    let scene = litScene()
    var world: RenderWorld
    world.extract(ref scene)
    Swag.require(world.lightCount() == 3)
    Swag.require(world.instanceCount() == 0)

    let sun   = world.lightOf(0)
    let point = world.lightOf(2)
    let spot  = world.lightOf(3)
    Swag.require(world.containsLight(sun) and world.containsLight(point) and world.containsLight(spot))
    Swag.require(not world.lightOf(5).isValid() and not world.lightOf(1).isValid())

    requireVector(world.lightDirection(sun), {0, -1, 0})
    requireVector(world.lightPosition(point), {3, 2, 0})
    requireVector(world.lightDirection(spot), {0, 0, -1})

    let pointRecord = world.lights.records[point.slot]
    Swag.require(pointRecord.kind == .Point and pointRecord.range == 5)
    requireVector(pointRecord.radiance, {10, 10, 10})
    requireVector(world.lights.records[sun.slot].radiance, {4, 2, 1})
}

// The spot falloff is one inside the inner cone, zero beyond the outer cone, and the square of
// the linear ramp between them, as KHR_lights_punctual describes.
#test
{
    let scene = litScene()
    var world: RenderWorld
    world.extract(ref scene)
    let spot = world.lights.records[world.lightOf(3).slot]

    func along(degrees: f32)->Vector3
    {
        let angle = Angle.fromDegrees(degrees)
        return {angle.sin(), 0, -angle.cos()}
    }

    Swag.require(Math.abs(spot.spotFalloff(along(10)) - 1) < 1e-5)
    Swag.require(spot.spotFalloff(along(45)) == 0)
    let cosInner = Angle.fromDegrees(20).cos()
    let cosOuter = Angle.fromDegrees(40).cos()
    let ramp     = (Angle.fromDegrees(30).cos() - cosOuter) / (cosInner - cosOuter)
    Swag.require(Math.abs(spot.spotFalloff(along(30)) - ramp * ramp) < 1e-4)
}

// A light reaches where its intensity falls below the cutoff, or its range when shorter; a
// directional light reaches everywhere.
#test
{
    let point = RenderLight.from(Light{kind: .Point, intensity: 100})
    Swag.require(Math.abs(point.reach(1) - 10) < 1e-4)

    let ranged = RenderLight.from(Light{kind: .Point, intensity: 100, range: 4})
    Swag.require(ranged.reach(1) == 4)
    Swag.require(RenderLight.from(Light{kind: .Directional}).reach(1) == Swag.F32.Max)
}

// Refreshing a moved or hidden node moves or removes its light, and showing it again adds one.
#test
{
    var scene = litScene()
    var world: RenderWorld
    world.extract(ref scene)

    scene.nodes[1].translation = {-3, 0, 0}
    world.refresh(ref scene, [1_u32])
    requireVector(world.lightPosition(world.lightOf(2)), {-3, 2, 0})

    let before = world.lightOf(3)
    scene.nodes[3].visible = false
    world.refresh(ref scene, [3_u32])
    Swag.require(world.lightCount() == 2 and not world.containsLight(before))

    scene.nodes[4].visible = true
    world.refresh(ref scene, [4_u32])
    Swag.require(world.lightCount() == 3 and world.instanceCount() == 1)
    Swag.require(world.containsLight(world.lightOf(5)) and world.instanceOf(6).isValid())
}

// Added lights take free slots under new generations, so a removed light's handle stays dead.
#test
{
    var world: RenderWorld
    let first  = world.addLight(Light{kind: .Point}, Matrix4x4.createTranslation({1, 2, 3}))
    let second = world.addLight(Light{kind: .Spot}, Matrix4x4.createIdentity())
    requireVector(world.lightPosition(first), {1, 2, 3})

    world.removeLight(first)
    Swag.require(not world.containsLight(first) and world.lightCount() == 1)

    let third = world.addLight(Light{kind: .Directional}, Matrix4x4.createIdentity())
    Swag.require(third.slot == first.slot and third.generation != first.generation)
    Swag.require(not world.containsLight(first) and world.containsLight(third) and world.containsLight(second))

    world.setLightTransform(second, Matrix4x4.createTranslation({0, 5, 0}))
    requireVector(world.lightPosition(second), {0, 5, 0})
}
