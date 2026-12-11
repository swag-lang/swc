#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

// Returns a mesh of one triangle in the XY plane per offset, each moved by its offset.
func triangles(offsets: [..] const Vector3)->Mesh
{
    var result: #returntype
    for offset in offsets
    {
        var primitive: Primitive
        let corners:   [3] Vector3 = [{0, 0, 0}, {1, 0, 0}, {0, 1, 0}]
        let indices:   [3] u32     = [0, 1, 2]
        for corner in corners
        {
            primitive.positions.add(corner + offset)
        }

        primitive.indices.add(indices)
        result.primitives.add(#move primitive)
    }

    return result
}

// A root group moved along X holding a mirrored child, a second root, and a node no root
// reaches, all placing one triangle.
func hierarchy()->Scene
{
    var result: #returntype
    let origin: [1] Vector3 = [{0, 0, 0}]
    result.meshes.add(triangles(origin))

    var group = Node{translation: {2, 0, 0}}
    group.children.add(1)
    result.nodes.add(#move group)
    result.nodes.add(Node{mesh: 0, scale: {-1, 1, 1}})
    result.nodes.add(Node{mesh: 0, translation: {0, 3, 0}})
    result.nodes.add(Node{mesh: 0})
    result.roots.add(0)
    result.roots.add(2)
    return result
}

// Returns the planes of a camera at +Z looking at the origin, seeing about a unit around it.
func frontPlanes()->CullPlanes
{
    var camera: OrbitCamera
    var bounds: Bounds
    bounds.add(Vector3{-1, -1, -1})
    bounds.add(Vector3{1, 1, 1})
    camera.fit(bounds)
    return CullPlanes.from(camera.viewMatrix().multiplied(camera.projectionMatrix(1)))
}

// Each node a root reaches and that places a mesh becomes one instance, with its world
// transform, normal matrix, box and winding, in the order of the roots and children.
#test
{
    let scene = hierarchy()
    var world: RenderWorld
    world.extract(ref scene)
    Swag.require(world.instanceCount() == 2)

    let child = world.instanceOf(1)
    let other = world.instanceOf(2)
    Swag.require(child.isValid() and other.isValid())
    Swag.require(not world.instanceOf(0).isValid() and not world.instanceOf(3).isValid())
    Swag.require(child.slot == 0 and other.slot == 1)

    requireVector(world.transform(child).transformPoint({1, 0, 0}), {1, 0, 0})
    requireVector(world.transform(other).transformPoint({0, 0, 0}), {0, 3, 0})
    Swag.require(world.mirrored[child.slot] and not world.mirrored[other.slot])
    requireVector(world.normalMatrices[child.slot].transformDirection({1, 0, 0}), {-1, 0, 0})

    let bounds = world.bounds()
    requireVector(bounds.min, scene.bounds().min)
    requireVector(bounds.max, scene.bounds().max)
}

// A removed instance's handle stops naming anything, and its slot comes back under a new
// generation.
#test
{
    let scene = hierarchy()
    var world: RenderWorld
    world.extract(ref scene)

    let first = world.instanceOf(1)
    world.remove(first)
    Swag.require(not world.contains(first) and world.instanceCount() == 1)

    let added = world.add(0, Matrix4x4.createTranslation({5, 0, 0}))
    Swag.require(added.slot == first.slot and added.generation != first.generation)
    Swag.require(world.contains(added) and not world.contains(first))
    requireVector(world.transform(added).transformPoint({0, 0, 0}), {5, 0, 0})

    world.setTransform(added, Matrix4x4.createTranslation({6, 0, 0}))
    requireVector(world.bounds().max, {7, 4, 0})
}

// Refreshing a moved node updates the instances under it, and only those.
#test
{
    var scene = hierarchy()
    var world: RenderWorld
    world.extract(ref scene)

    let child = world.instanceOf(1)
    let other = world.instanceOf(2)
    let still = world.transform(other)

    scene.nodes[0].translation = {-4, 0, 0}
    let moved: [1] u32 = [0]
    Swag.require(world.refresh(ref scene, moved) == 1)
    requireVector(world.transform(child).transformPoint({0, 0, 0}), {-4, 0, 0})
    requireMatrix(world.transform(other), still)

    // A node no root reaches is not drawn, so refreshing it does nothing.
    let unreached: [1] u32 = [3]
    Swag.require(world.refresh(ref scene, unreached) == 0)
}

// Culling keeps the instances in view and, for an instance crossing the frustum, the primitives
// in view.
#test
{
    var scene: Scene
    let near:  [1] Vector3 = [{0, 0, 0}]
    let parts: [2] Vector3 = [{-0.5, -0.5, 0}, {1000, 0, 0}]
    scene.meshes.add(triangles(near))
    scene.meshes.add(triangles(parts))
    scene.nodes.add(Node{mesh: 0})
    scene.nodes.add(Node{mesh: 0, translation: {1000, 0, 0}})
    scene.nodes.add(Node{mesh: 0, translation: {0, 0, 50}})
    scene.nodes.add(Node{mesh: 1})
    for node in 4
    {
        scene.roots.add(cast(u32, node))
    }

    var world: RenderWorld
    world.extract(ref scene)
    var items: Array!{DrawItem}
    world.cull(frontPlanes(), 0, world.slotCount(), ref items)

    // The first node and the first part of the last one, primitive 1 across the meshes.
    Swag.require(items.count == 2)
    Swag.require(items[0].instance == 0 and items[0].primitive == 0)
    Swag.require(items[1].instance == 3 and items[1].primitive == 1)

    // A removed instance is never kept.
    world.remove(world.instanceOf(0))
    items.clear()
    world.cull(frontPlanes(), 0, world.slotCount(), ref items)
    Swag.require(items.count == 1 and items[0].instance == 3)
}
