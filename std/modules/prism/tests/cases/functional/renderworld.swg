#global #[Swag.StrictSafety]
#global private

using Core, Core.Math, Gpu.Vulkan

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

// A change of GPU eligibility must preserve the order and membership of the
// visible CPU draws. A short prefix must not enlarge the first dense leaf.
#test
{
    var scene = hierarchy()
    scene.meshes.add(triangles([{0, 0, 0}, {0, 0, 1}]))
    scene.nodes[2].mesh = 1
    scene.nodes[2].translation = {}
    for i in InstanceTree.Fanout * 3 + 3
    {
        let transform = Transform3{{i < InstanceTree.Fanout * 2 ? 50 : 0, 0, 0}, Quaternion.Identity, {i % 2 == 0 ? 1 : -1, 1, 1}}
        scene.nodes[2].instances.add(transform)
    }

    var world: RenderWorld
    world.extractStill(ref scene)
    let planes = CullPlanes.from(Matrix4x4.createIdentity())
    Swag.require(world.stillBlocks.count == 5 and world.stillBlocks[0].mesh == 0)
    Swag.require(world.stillBlocks[1].first == 1 and world.stillBlocks[1].mesh == 1)
    var counts: Array!{u32}
    counts.resize(4)
    for mesh, slot in world.meshes
    {
        counts[mesh * 2 + (world.mirrored[slot] ? 1 : 0)] += 1
    }

    let before = [counts[2], counts[3]]
    world.cameraCounts(planes, ref counts)
    Swag.require(counts[0] + counts[1] == 1)
    Swag.require(counts[2] + InstanceTree.Fanout == before[0])
    Swag.require(counts[3] + InstanceTree.Fanout == before[1])
    var cpu: CpuCullSlots
    for revision in 3_u64
    {
        let primitives: [3] bool = [true, revision != 0, revision == 2]
        let meshes: [2] bool = [true, revision == 2]
        var actual, expected: Array!{DrawItem}
        cpu.cull(ref world, {true, primitives, meshes, revision + 1}, planes, ref actual)
        for slot in world.slotCount()
        {
            world.cullSlot(planes, slot, ref expected, primitives)
        }

        Swag.require(actual.count == expected.count and cpu.position.isEmpty())
        Swag.require((actual.count == 0) == (revision == 2))
        for item, index in actual
        {
            Swag.require(item.id() == expected[index].id())
        }
    }
}

// Interleaved placements without authored cutoffs still form compact spatial
// blocks. Picking by source instance must find the original transform.
#test
{
    var scene = hierarchy()
    scene.roots.clear()
    scene.roots.add(2)
    let node = ref scene.nodes[2]
    node.translation = {}
    for i in InstanceTree.Fanout * 2
    {
        node.instances.add(Transform3{{i % 2 == 0 ? 0 : 100, 0, 0}, Quaternion.Identity, Vector3.One})
    }

    var world: RenderWorld
    world.extractCameraScene(ref scene, {}, false)
    Swag.require(world.stillBlocks.count == 2 and world.distanceBlocks.isEmpty())
    for handle, index in world.instancesOf(2)
    {
        let point = world.transform(handle).transformPoint({})
        Swag.require(point.x == (index % 2 == 0 ? 0 : 100))
    }

    var counts: Array!{u32}
    counts.add(cast(u32, world.instanceCount()))
    world.cameraCounts(CullPlanes.from(Matrix4x4.createIdentity()), ref counts)
    Swag.require(counts[0] == InstanceTree.Fanout)
}

// Distance-limited instances keep placement indices when the eye crosses a
// boundary. A view with several cameras restores every placement.
#test
{
    var scene = hierarchy()
    let node = ref scene.nodes[1]
    node.instanceEndDistance = 5
    node.instances.add(Transform3.Identity)
    node.instances.add(Transform3{{50, 0, 0}, Quaternion.Identity, Vector3.One})
    var world: RenderWorld
    world.extractCameraScene(ref scene, {2, 0, 0}, false)
    Swag.require(world.instanceCount() == 2 and world.distanceBlocks.count == 1 and world.still)
    Swag.require(not world.needsDistanceUpdate(ref scene, {2, 0, 0}, false))
    Swag.require(world.needsDistanceUpdate(ref scene, {3, 0, 0}, false), "a partial block must check its placements")
    Swag.require(world.needsDistanceUpdate(ref scene, {2, 0, 0}, true), "another camera must restore every placement")
    let first = world.instancesOf(1)[0]
    Swag.require(world.contains(first) and not world.contains(world.instancesOf(1)[1]))
    world.updateDistanceBlocks(ref scene, {-48, 0, 0}, false)
    Swag.require(world.instanceCount() == 2 and not world.contains(first) and not world.still)
    Swag.require(world.contains(world.instancesOf(1)[1]))
    world.updateDistanceBlocks(ref scene, {}, true)
    Swag.require(world.instanceCount() == 3)
    world.updateDistanceBlocks(ref scene, {100, 0, 0}, false)
    Swag.require(world.instanceCount() == 1)
}

// Alternating source placements form two spatial leaves. Crossing the gap
// swaps their live slots without permuting the source-to-handle mapping.
#test
{
    var scene = hierarchy()
    let node = ref scene.nodes[1]
    node.instanceEndDistance = 5
    for _ in InstanceTree.Fanout
    {
        node.instances.add(Transform3.Identity)
        node.instances.add(Transform3{{50, 0, 0}, Quaternion.Identity, Vector3.One})
    }

    var world: RenderWorld
    world.extractCameraScene(ref scene, {2, 0, 0}, false)
    Swag.require(world.distanceBlocks.count == 2)
    Swag.require(world.distanceBlocks[1].full and not world.distanceBlocks[0].active)
    Swag.require(not world.needsDistanceUpdate(ref scene, {3, 0, 0}, false), "unchanged full and distant blocks do not need a world update")
    Swag.require(world.needsDistanceUpdate(ref scene, {-48, 0, 0}, false), "crossing the boundary must update the world")
    world.updateDistanceBlocks(ref scene, {3, 0, 0}, false)
    Swag.require(world.still)
    world.updateDistanceBlocks(ref scene, {-48, 0, 0}, false)
    Swag.require(world.distanceBlocks[0].full and not world.distanceBlocks[1].active)
    for handle, index in world.instancesOf(1)
    {
        Swag.require(world.contains(handle) == (index % 2 == 1))
    }

    scene.rayVisibility.distance = 10
    world.updateDistanceBlocks(ref scene, {-48, 0, 0}, false)
    Swag.require(world.needsDistanceUpdate(ref scene, {-47, 0, 0}, false), "ray selection must follow the eye even when the blocks do not change")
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

// Touching any clip plane keeps the box, including boxes with zero extent on that plane.
#test
{
    let planes = CullPlanes.from(Matrix4x4.createIdentity())
    let normals: [6] Vector3 = [{-1, 0, 0}, {1, 0, 0}, {0, -1, 0}, {0, 1, 0}, {0, 0, -1}, {0, 0, 1}]
    let extent = Vector3{0.25, 0.25, 0.25}
    for normal in normals
    {
        Swag.require(planes.classify({normal, {}}) == .Inside)
        Swag.require(planes.classify({normal * 0.75, extent}) == .Inside)
        Swag.require(planes.classify({normal * 1.25, extent}) == .Partial)
        Swag.require(planes.classify({normal * 1.5, extent}) == .Outside)
    }

    Swag.require(planes.classify(WorldBox.from(Bounds{})) == .Outside)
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
    requireVector(world.normalMatrix(child.slot).transformDirection({1, 0, 0}), {-1, 0, 0})

    let bounds = world.bounds()
    requireVector(bounds.min, scene.bounds().min)
    requireVector(bounds.max, scene.bounds().max)
}

// A node with instances places one instance per entry, each transform applying before the
// node's world transform, and moving the node moves them all.
#test
{
    var scene  = hierarchy()
    var stride = Transform3.Identity
    for x in 3
    {
        stride.position = {cast(f32, x) * 10, 0, 0}
        scene.nodes[2].instances.add(stride)
    }

    var world: RenderWorld
    world.extract(ref scene)
    Swag.require(world.instanceCount() == 4)
    let instances = world.instancesOf(2)
    Swag.require(instances.count == 3 and world.instancesOf(1).count == 1 and world.instancesOf(3).count == 0)
    Swag.require(world.instanceOf(2).slot == instances[0].slot)
    for instance, x in instances
    {
        requireVector(world.transform(instance).transformPoint({0, 0, 0}), {cast(f32, x) * 10, 3, 0})
    }

    let bounds = world.bounds()
    requireVector(bounds.min, scene.bounds().min)
    requireVector(bounds.max, scene.bounds().max)

    scene.nodes[2].translation = {0, 5, 0}
    let moved: [1] u32 = [2]
    Swag.require(world.refresh(ref scene, moved) == 3)
    requireVector(world.transform(world.instancesOf(2)[2]).transformPoint({0, 0, 0}), {20, 5, 0})
}

// Single-instance lookup skips removed placements and a reused slot, while the
// authored placement slice keeps its original ordinals.
#test
{
    var scene = hierarchy()
    scene.meshes.add(triangles([Vector3{}]))
    scene.nodes[2].instances.add([Transform3.Identity, Transform3.Identity])
    var world: RenderWorld
    world.extract(ref scene)

    let placed: [2] InstanceHandle = [world.instancesOf(2)[0], world.instancesOf(2)[1]]
    Swag.require(world.instanceOf(2) == placed[0])
    world.remove(placed[0])
    let reused = world.add(1, Matrix4x4.createIdentity())
    Swag.require(reused.slot == placed[0].slot and reused.generation != placed[0].generation)
    Swag.require(world.instanceOf(2) == placed[1])

    world.remove(placed[1])
    Swag.require(not world.instanceOf(2).isValid() and world.contains(reused))
    Swag.require(world.instancesOf(2) == placed[0 to])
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

// Overlapping requests apply the final parent state once, even when a child is requested first.
#test
{
    var scene = hierarchy()
    scene.lights.add(Light{kind: .Point, intensity: 1})
    scene.nodes[1].light = 0
    var middle: Node
    middle.children.add(1)
    scene.nodes[0].children[0] = 4
    scene.nodes.add(#move middle)

    var world: RenderWorld
    world.extract(ref scene)
    let child = world.instanceOf(1)
    let light = world.lightOf(1)

    scene.nodes[0].translation.x = 4
    scene.nodes[1].translation.y = 3
    let updated = world.refresh(ref scene, [1_u32, 3, 0, 1, 0])
    Swag.require(updated == 1)
    requireVector(world.transform(child).transformPoint({1, 0, 0}), {3, 3, 0})
    requireVector(world.lightPosition(light), {4, 3, 0})

    scene.nodes[0].visible = false
    let removed = world.refresh(ref scene, [1_u32, 0, 2, 1])
    Swag.require(removed == 2 and world.instanceCount() == 1 and world.lightCount() == 0)
    Swag.require(not world.contains(child) and not world.containsLight(light))

    scene.nodes[0].visible = true
    let shown = world.refresh(ref scene, [0_u32, 1, 0])
    Swag.require(shown == 1 and world.instanceCount() == 2 and world.lightCount() == 1)
    Swag.require(not world.contains(child) and not world.containsLight(light))
    requireVector(world.lightPosition(world.lightOf(1)), {4, 3, 0})

    var extracted: RenderWorld
    extracted.extract(ref scene)
    requireMatrix(world.transform(world.instanceOf(1)), extracted.transform(extracted.instanceOf(1)))
    requireVector(world.lightPosition(world.lightOf(1)), extracted.lightPosition(extracted.lightOf(1)))
}

// A hidden node places no instance, and neither do the nodes under it. Showing it again places
// new instances where the node is then, and culling keeps them.
#test
{
    var scene   = hierarchy()
    var shifted = Transform3.Identity
    shifted.position = {10, 0, 0}
    scene.nodes[2].instances.add(Transform3.Identity)
    scene.nodes[2].instances.add(shifted)
    scene.nodes[0].visible = false
    var world: RenderWorld
    world.extract(ref scene)
    Swag.require(world.instanceCount() == 2)
    Swag.require(not world.contains(world.instanceOf(1)))

    var items: Array!{DrawItem}
    world.cull(frontPlanes(), 0, world.slotCount(), ref items)
    Swag.require(items.isEmpty())

    // Hiding a node with several placements removes every one; its handles stop naming anything.
    let placed: [2] InstanceHandle = [world.instancesOf(2)[0], world.instancesOf(2)[1]]
    scene.nodes[2].visible = false
    Swag.require(world.refresh(ref scene, [2_u32]) == 2)
    Swag.require(world.instanceCount() == 0)
    Swag.require(not world.contains(placed[0]) and not world.contains(placed[1]))
    Swag.require(world.bounds().isEmpty())

    // Showing the group again places its child under the group as it now stands.
    scene.nodes[0].visible     = true
    scene.nodes[0].translation = {0, 0, 0}
    Swag.require(world.refresh(ref scene, [0_u32]) == 1)
    let child = world.instanceOf(1)
    Swag.require(world.contains(child) and world.instanceCount() == 1)
    requireVector(world.transform(child).transformPoint({1, 0, 0}), {-1, 0, 0})
    items.clear()
    world.cull(frontPlanes(), 0, world.slotCount(), ref items)
    Swag.require(items.count == 1 and items[0].instance == child.slot)

    scene.nodes[2].visible = true
    world.refresh(ref scene, [2_u32])
    let shown = world.instancesOf(2)
    Swag.require(world.instanceCount() == 3 and world.contains(shown[0]) and world.contains(shown[1]))
    requireVector(world.transform(shown[1]).transformPoint({0, 0, 0}), {10, 3, 0})
}

// An animation instance never places what a hidden node draws: posing a bound world leaves the
// node's placements out, attaching adds none for it, and once a refresh shows the node again and
// the instance binds again, the pose places it.
#test
{
    var scene = hierarchy()
    scene.nodes[2].visible = false
    var world: RenderWorld
    world.extract(ref scene)
    let rig  = AnimationRig.create(ref scene)
    var pose = AnimationInstance.create(ref rig)
    pose.bind(ref world)
    pose.root = Matrix4x4.createTranslation({0, 0, 4})
    pose.evaluate(ref world)
    Swag.require(world.instanceCount() == 1)
    requireVector(world.transform(world.instanceOf(1)).transformPoint({0, 0, 0}), {2, 0, 4})

    var copy = AnimationInstance.create(ref rig)
    copy.attach(ref world)
    Swag.require(world.instanceCount() == 2)
    copy.evaluate(ref world)
    copy.detach(ref world)
    Swag.require(world.instanceCount() == 1)

    scene.nodes[2].visible = true
    world.refresh(ref scene, [2_u32])
    pose.bind(ref world)
    pose.evaluate(ref world)
    Swag.require(world.instanceCount() == 2)
    requireVector(world.transform(world.instanceOf(2)).transformPoint({0, 0, 0}), {0, 3, 4})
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

// A normal-only target keeps its primitive at rest as another primitive moves.
#test
{
    var scene: Scene
    var mesh = triangles([Vector3.Zero, Vector3.UnitZ])
    var stationary, translated: MorphTarget
    stationary.normals.add([Vector3.UnitY, Vector3.UnitY, Vector3.UnitY])
    let delta = Vector3{10, 0, 0}
    translated.positions.add([delta, delta, delta])
    mesh.primitives[0].targets.add(#move stationary)
    mesh.primitives[1].targets.add(#move translated)
    mesh.weights.add(0)
    scene.meshes.add(#move mesh)
    scene.nodes.add(Node{mesh: 0})
    scene.roots.add(0)

    func check(world: *const RenderWorld, weight: f32)
    {
        let bounds = world.bounds()
        requireVector(bounds.min, {Math.min(0, weight * 10), 0, 0})
        requireVector(bounds.max, {1 + Math.max(0, weight * 10), 1, 1})
        var visible: Array!{DrawItem}
        world.cull(frontPlanes(), 0, world.slotCount(), ref visible)
        Swag.require(visible.count != 0 and visible[0].primitive == 0)
    }

    for weight in [1_f32, -1]
    {
        scene.meshes[0].weights[0] = weight
        var world: RenderWorld
        world.extract(ref scene)
        check(ref world, weight)

        let rig  = AnimationRig.create(ref scene)
        var pose = AnimationInstance.create(ref rig)
        world.setLocalBounds(world.instanceOf(0), Bounds{})
        pose.bind(ref world)
        pose.evaluate(ref world)
        check(ref world, weight)
    }
}

// A mesh can draw a rigid primitive alongside skinned ones. Its rigid vertices
// stay in mesh space, including any position morph that moves them there.
#test
{
    func check(world: *const RenderWorld, minY: f32)
    {
        let bounds = world.bounds()
        requireVector(bounds.min, {0, minY, 0})
        Swag.require(bounds.max.x >= 31 and bounds.max.y >= 7 and bounds.max.z >= 1)
        var visible: Array!{DrawItem}
        world.cull(frontPlanes(), 0, world.slotCount(), ref visible)
        Swag.require(visible.count != 0 and visible[0].primitive == 0)
    }

    for morph in [false, true]
    {
        var scene:      Scene
        var mesh = triangles([Vector3.Zero, Vector3.UnitZ])
        var influences: SkinInfluences
        influences.joints.resize(12)
        let weight = Vector4{1, 0, 0, 0}
        influences.weights.add([weight, weight, weight])
        mesh.primitives[1].influences.add(#move influences)
        let minY = morph ? -0.5_f32 : 0
        if morph
        {
            var rigid, skinned: MorphTarget
            let delta = Vector3{0, minY, 0}
            rigid.positions.add([delta, delta, delta])
            skinned.normals.add([Vector3.UnitY, Vector3.UnitY, Vector3.UnitY])
            mesh.primitives[0].targets.add(#move rigid)
            mesh.primitives[1].targets.add(#move skinned)
            mesh.weights.add(1)
        }

        scene.meshes.add(#move mesh)
        var skin: Skin
        skin.joints.add(1)
        skin.inverseBindMatrices.add(Matrix4x4.createIdentity())
        scene.skins.add(#move skin)
        scene.nodes.add(Node{mesh: 0, skin: 0})
        scene.nodes.add(Node{})
        scene.roots.add([0_u32, 1])

        var world: RenderWorld
        world.extract(ref scene)
        scene.nodes[1].translation = {30, 6, 0}
        world.refresh(ref scene, [1_u32])
        check(ref world, minY)

        let rig  = AnimationRig.create(ref scene)
        var pose = AnimationInstance.create(ref rig)
        world.setLocalBounds(world.instanceOf(0), Bounds{})
        pose.bind(ref world)
        pose.evaluate(ref world)
        check(ref world, minY)
    }
}

// Fog volumes keep stable handles: a removed volume's slot goes to the next one under a new
// generation, and clearing the world forgets them all.
#test
{
    var world: RenderWorld
    let first  = world.addFogVolume(FogVolume{density: 0.2}, Matrix4x4.createIdentity())
    let second = world.addFogVolume(FogVolume{shape: .Sphere}, Matrix4x4.createTranslation({0, 1, 0}))
    Swag.require(world.fogVolumeCount() == 2)
    Swag.require(world.containsFogVolume(first) and world.containsFogVolume(second))

    world.setFogVolume(first, FogVolume{density: 0.4, edge: 0.1})
    world.setFogVolumeTransform(second, Matrix4x4.createScale({3, 3, 3}))
    world.removeFogVolume(first)
    Swag.require(not world.containsFogVolume(first))
    Swag.require(world.fogVolumeCount() == 1)

    let third = world.addFogVolume(FogVolume{}, Matrix4x4.createIdentity())
    Swag.require(third.slot == first.slot and third.generation != first.generation)
    Swag.require(not world.containsFogVolume(first) and world.containsFogVolume(third))

    world.clear()
    Swag.require(world.fogVolumeCount() == 0)
    Swag.require(not world.containsFogVolume(second) and not world.containsFogVolume(third))
}

// Returns the slots `world` changed since `cursor`, sorted, each once, or fails the test when the
// log no longer answers for them.
func changedSince(world: *const RenderWorld, cursor: ChangeCursor)->Array!{u32}
{
    var result: #returntype
    Swag.require(world.changedSlots(cursor, ref result))
    Slice.sort(result.toSlice())
    var unique: Array!{u32}
    for slot in result where unique.isEmpty() or unique[unique.count - 1] != slot
    {
        unique.add(slot)
    }

    return unique
}

// The change log names the slots each edit touches, and only those: a moved instance, the
// instances under a refreshed node, an added and a removed one. A copy, a cleared world, or more
// changes than the log keeps, make readers compare every slot.
#test
{
    var scene = hierarchy()
    scene.nodes[2].instances.add(Transform3.Identity)
    scene.nodes[2].instances.add(Transform3.Identity)
    var world: RenderWorld
    world.extract(ref scene)
    Swag.require(world.slotCount() == 3)

    var cursor = world.changeCursor()
    Swag.require(changedSince(ref world, cursor).isEmpty())
    world.setTransform(world.instanceOf(1), Matrix4x4.createTranslation({1, 0, 0}))
    let moved = changedSince(ref world, cursor)
    Swag.require(moved.count == 1 and moved[0] == world.instanceOf(1).slot)

    cursor = world.changeCursor()
    scene.nodes[2].translation = {0, 1, 0}
    world.refresh(ref scene, [2_u32])
    let refreshed = changedSince(ref world, cursor)
    Swag.require(refreshed.count == 2 and
                 refreshed[0] == world.instancesOf(2)[0].slot and
                 refreshed[1] == world.instancesOf(2)[1].slot)

    cursor = world.changeCursor()
    let added = world.add(0, Matrix4x4.createIdentity())
    world.remove(world.instanceOf(1))
    let edited = changedSince(ref world, cursor)
    Swag.require(edited.count == 2 and edited[0] == 0 and edited[1] == added.slot)

    // A copy has its own log; the original's cursor reads it from scratch.
    cursor = world.changeCursor()
    var copy = world
    var slots: Array!{u32}
    Swag.require(not copy.changedSlots(cursor, ref slots))
    Swag.require(world.changedSlots(cursor, ref slots) and slots.isEmpty())

    // The log keeps at least four changes per slot; past that, readers compare every slot.
    for index in 1024
    {
        world.setTransform(added, Matrix4x4.createTranslation({cast(f32, index + 1), 0, 0}))
    }

    Swag.require(world.changedSlots(cursor, ref slots) and slots.count == 1024)
    world.setTransform(added, Matrix4x4.createIdentity())

    Swag.require(not world.changedSlots(cursor, ref slots))
    let expired = cursor
    cursor = world.changeCursor()
    world.setTransform(added, Matrix4x4.createTranslation({3, 0, 0}))
    var expected: Array!{u32}
    expected.add(added.slot)
    while world.slotCount() < 257
    {
        expected.add(world.add(0, Matrix4x4.createIdentity()).slot)
    }

    slots.clear()
    Swag.require(world.changedSlots(cursor, ref slots) and Slice.equals(slots.toSlice(), expected.toSlice()))
    Swag.require(not world.changedSlots(expired, ref slots))
    cursor = world.changeCursor()
    world.clear()
    Swag.require(not world.changedSlots(cursor, ref slots))
}

// A read across the ring boundary appends all edits in order, even when a slot repeats.
#test
{
    var scene = hierarchy()
    var world: RenderWorld
    world.extract(ref scene)
    while world.slotCount() < 3
    {
        discard world.add(0, Matrix4x4.createIdentity())
    }

    let mask = world.changeRing.count - 1
    while (world.changeCursor().serial & mask) != mask - 1
    {
        world.logChange(0)
    }

    let cursor = world.changeCursor()
    world.logChange(2)
    let later = world.changeCursor()
    for slot in [0_u32, 2, 1]
    {
        world.logChange(slot)
    }

    var slots: Array!{u32}
    slots.add(42)
    Swag.require(world.changedSlots(cursor, ref slots) and Slice.equals(slots.toSlice(), [42_u32, 2, 0, 2, 1]))
    slots.clear()
    Swag.require(world.changedSlots(later, ref slots) and Slice.equals(slots.toSlice(), [0_u32, 2, 1]))
}

// Instances leaving from the end of the world shrink its slot arrays, new instances fill the
// lowest free slots first, and every handle keeps naming its instance or nothing: a dropped
// slot keeps its generation, so its old handle never names the instance that takes it later.
#test
{
    let scene = hierarchy()
    var world: RenderWorld
    world.extract(ref scene)
    var handles: Array!{InstanceHandle}
    for index in 8
    {
        handles.add(world.add(0, Matrix4x4.createTranslation({cast(f32, index), 0, 0})))
    }

    Swag.require(world.slotCount() == 10)

    // Removing from the middle leaves holes; removing the last ones drops them and the holes
    // before them.
    world.remove(handles[2])
    world.remove(handles[3])
    Swag.require(world.slotCount() == 10)
    for index in 4 until 8
    {
        world.remove(handles[index])
    }

    Swag.require(world.slotCount() == 4 and world.instanceCount() == 4)
    for handle, index in handles
    {
        Swag.require(world.contains(handle) == (index < 2))
    }

    for index in 2
    {
        requireVector(world.transform(handles[index]).transformPoint({0, 0, 0}), {cast(f32, index), 0, 0})
    }

    // A hole in the middle is filled before the arrays grow again.
    world.remove(handles[0])
    let first = world.add(0, Matrix4x4.createIdentity())
    Swag.require(first.slot == handles[0].slot and first.generation != handles[0].generation)
    let second = world.add(0, Matrix4x4.createIdentity())
    Swag.require(second.slot == handles[2].slot and second.generation != handles[2].generation)
    Swag.require(world.contains(second) and not world.contains(handles[2]))
    Swag.require(world.slotCount() == 5 and world.instanceCount() == 5)

    // Culling walks the live slots only.
    var items: Array!{DrawItem}
    let all:   CullPlanes
    world.cull(all, 0, world.slotCount(), ref items)
    Swag.require(items.count == 5)
}

// The draw table writes the records of the instances that moved, not the range between them,
// and a copy of the world, which has its own change log, is compared slot by slot.
#test
{
    var scene:  Scene
    let origin: [1] Vector3 = [{0, 0, 0}]
    scene.meshes.add(triangles(origin))
    for index in 64
    {
        scene.nodes.add(Node{mesh: 0, translation: {cast(f32, index), 0, 0}})
        scene.roots.add(cast(u32, index))
    }

    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    expect renderer.uploadDrawTable(ref world)

    let first  = world.instanceOf(3)
    let second = world.instanceOf(60)
    let moved  = Matrix4x4.createTranslation({0, 9, 0})
    world.setTransform(first, moved)
    world.setTransform(second, moved)
    var writes = device.bufferWrites.count
    expect renderer.uploadDrawTable(ref world)
    Swag.require(device.bufferWrites.count == writes + 2)
    for write in device.bufferWrites[writes until device.bufferWrites.count]
    {
        Swag.require(write.size == #sizeof(Shading.DrawConstants))
    }

    requireMatrix(matrixOf(renderer.drawTable().records[first.slot].model), moved, 0)
    requireMatrix(matrixOf(renderer.drawTable().records[second.slot].model), moved, 0)

    // Placing an instance where it already is writes nothing.
    world.setTransform(first, moved)
    writes = device.bufferWrites.count
    expect renderer.uploadDrawTable(ref world)
    Swag.require(device.bufferWrites.count == writes)

    var copy = world
    copy.setTransform(first, Matrix4x4.createIdentity())
    expect renderer.uploadDrawTable(ref copy)
    requireMatrix(matrixOf(renderer.drawTable().records[first.slot].model), Matrix4x4.createIdentity(), 0)
    requireMatrix(matrixOf(renderer.drawTable().records[second.slot].model), moved, 0)
    expect renderer.uploadDrawTable(ref world)
    requireMatrix(matrixOf(renderer.drawTable().records[first.slot].model), moved, 0)
}

// Refreshing a node leaves alone the skins it does not reach: their poses, set since from
// elsewhere, stay, and the change log does not name them. A joint outside the node of its skin,
// the node itself, and morph weights changed on any node deform it again.
#test
{
    var scene:      Scene
    var mesh = triangles([Vector3.Zero])
    var influences: SkinInfluences
    influences.joints.resize(12)
    let weight = Vector4{1, 0, 0, 0}
    influences.weights.add([weight, weight, weight])
    mesh.primitives[0].influences.add(#move influences)
    scene.meshes.add(#move mesh)

    var morphed = triangles([Vector3.Zero])
    var target: MorphTarget
    target.positions.add([Vector3.UnitX, Vector3.UnitX, Vector3.UnitX])
    morphed.primitives[0].targets.add(#move target)
    morphed.weights.add(0)
    scene.meshes.add(#move morphed)

    var skin: Skin
    skin.joints.add(3)
    skin.inverseBindMatrices.add(Matrix4x4.createIdentity())
    scene.skins.add(#move skin)
    scene.lights.add(Light{kind: .Point, intensity: 1})
    scene.nodes.add(Node{mesh: 0, skin: 0})
    scene.nodes.add(Node{light: 0})

    // The joint hangs from another node than its skin.
    var arm = Node{}
    arm.children.add(3)
    scene.nodes.add(#move arm)
    scene.nodes.add(Node{})
    scene.nodes.add(Node{mesh: 1})
    scene.roots.add([0_u32, 1, 2, 4])

    var world: RenderWorld
    world.extract(ref scene)
    let skinned = world.instanceOf(0)
    let morph   = world.instanceOf(4)
    let posed   = [Matrix4x4.createTranslation({0, 9, 0})]
    let bindDepth = world.depthRevision
    world.setJointMatrices(skinned, posed)
    let posedDepth = world.depthRevision
    Swag.require(posedDepth != bindDepth)
    world.setJointMatrices(skinned, posed)
    Swag.require(world.depthRevision == posedDepth)

    var cursor = world.changeCursor()
    scene.nodes[1].translation.x = 5
    world.refresh(ref scene, [1_u32])
    Swag.require(changedSince(ref world, cursor).isEmpty(), "an unrelated refresh touched a deformed instance")
    Swag.require(world.deformation[world.deformationOf(skinned.slot).joints + 1].w == 9)

    func requireExtracted(world: *const RenderWorld, scene: *const Scene)
    {
        var fresh: RenderWorld
        fresh.extract(scene)
        for node in [0_u32, 4]
        {
            let slot     = world.instanceOf(node).slot
            let control  = fresh.instanceOf(node).slot
            let range    = world.deformationOf(slot)
            let expected = fresh.deformationOf(control)
            for element in world.jointCounts[slot] * 3
            {
                Swag.require(world.deformation[range.joints + element] == fresh.deformation[expected.joints + element])
            }

            if world.weightCounts[slot]
            {
                Swag.require(world.deformation[range.weights] == fresh.deformation[expected.weights])
            }

            Swag.require(world.boxes[slot].center == fresh.boxes[control].center and world.boxes[slot].extent == fresh.boxes[control].extent)
        }
    }

    // The parent of the joint moves.
    cursor = world.changeCursor()
    scene.nodes[2].translation.y = 3
    world.refresh(ref scene, [3_u32, 2, 3])
    Swag.require(changedSince(ref world, cursor).toSlice() == [skinned.slot])
    requireExtracted(ref world, ref scene)

    // The node of the skin moves under a joint that stays.
    scene.nodes[0].translation.z = 2
    world.refresh(ref scene, [0_u32])
    requireExtracted(ref world, ref scene)

    // Weights change on a node the refresh does not name.
    cursor = world.changeCursor()
    let placement = world.placementRevision
    let depth     = world.depthRevision
    scene.nodes[4].weights.add(0.5)
    world.refresh(ref scene, [1_u32])
    Swag.require(changedSince(ref world, cursor).toSlice() == [morph.slot])
    Swag.require(world.placementRevision != placement and world.depthRevision > depth)
    requireExtracted(ref world, ref scene)

    cursor = world.changeCursor()
    scene.nodes[4].weights[0] = 0.75
    world.refresh(ref scene, [1_u32], [])
    Swag.require(changedSince(ref world, cursor).isEmpty())
    Swag.require(world.deformation[world.deformationOf(morph.slot).weights].x == 0.5)

    // A joint refresh with a dense dependency set must still apply the explicit morph.
    scene.nodes[3].translation.x = 2
    world.refresh(ref scene, [3_u32], [4_u32, 4, Swag.U32.Max])
    Swag.require(changedSince(ref world, cursor).toSlice() == [skinned.slot, morph.slot])
    requireExtracted(ref world, ref scene)

    cursor = world.changeCursor()
    world.refresh(ref scene, [], [4_u32, 4])
    Swag.require(changedSince(ref world, cursor).isEmpty())
    scene.nodes[4].weights.clear()
    scene.meshes[1].weights[0] = 0.25
    world.refresh(ref scene, [], [4_u32])
    Swag.require(changedSince(ref world, cursor).toSlice() == [morph.slot])
    requireExtracted(ref world, ref scene)

    // Hidden morphs take their current authored weights when placement creates them again.
    scene.nodes[4].visible = false
    world.refresh(ref scene, [4_u32], [])
    cursor = world.changeCursor()
    scene.nodes[4].weights.add(0.625)
    world.refresh(ref scene, [], [4_u32])
    Swag.require(changedSince(ref world, cursor).isEmpty())
    scene.nodes[4].visible = true
    world.refresh(ref scene, [4_u32], [])
    requireExtracted(ref world, ref scene)

    // A skin hidden while its joint moves takes the pose of the joint when shown again.
    scene.nodes[0].visible = false
    world.refresh(ref scene, [0_u32])
    scene.nodes[3].translation.x = 4
    world.refresh(ref scene, [3_u32])
    scene.nodes[0].visible = true
    world.refresh(ref scene, [0_u32])
    requireExtracted(ref world, ref scene)
}

// A million joint dependencies collapse to one entry per joint of the shared skin.
// A second skin uses both a shared joint and its own joint.
#[Swag.TestTag("stress")]
#test
{
    const Rigs   = 10000_u32
    const Joints = 100_u32
    const SoloJoint = Joints
    const FirstRig = Joints + 1
    const LastRig = FirstRig + Rigs - 1
    const SoloRig = LastRig + 1
    const Unrelated = SoloRig + 1
    var scene: Scene
    var mesh = triangles([Vector3.Zero])
    var influences: SkinInfluences
    influences.joints.resize(12)
    let weight = Vector4{1, 0, 0, 0}
    influences.weights.add([weight, weight, weight])
    mesh.primitives[0].influences.add(#move influences)
    scene.meshes.add(#move mesh)

    var skin: Skin
    scene.nodes.resize(FirstRig)
    for joint in Joints
    {
        scene.roots.add(joint)
        skin.joints.add(joint)
        skin.inverseBindMatrices.add(Matrix4x4.createIdentity())
    }

    scene.skins.add(#move skin)
    var solo: Skin
    solo.joints.add([0_u32, SoloJoint])
    solo.inverseBindMatrices.add([Matrix4x4.createIdentity(), Matrix4x4.createIdentity()])
    scene.skins.add(#move solo)
    scene.roots.add(SoloJoint)
    for index in Rigs
    {
        scene.nodes.add(Node{mesh: 0, skin: 0})
        scene.roots.add(FirstRig + index)
    }

    scene.nodes.add(Node{mesh: 0, skin: 1})
    scene.roots.add(SoloRig)
    scene.nodes.add({})
    scene.roots.add(Unrelated)
    var world: RenderWorld
    world.extract(ref scene)
    Swag.require(world.deformJointUsers.count == Joints + 2 and world.deformedNodes.count == Rigs + 1)
    Swag.require(world.deformSkinGroups.count == 1 and world.deformSkinNodes.count == Rigs)
    let before = world.changeCursor()
    let placed = world.placementRevision
    for step in 32
    {
        scene.nodes[Unrelated].translation.x = cast(f32, step)
        world.refresh(ref scene, [Unrelated])
    }

    Swag.require(changedSince(ref world, before).isEmpty() and world.placementRevision == placed)
    Swag.require(world.deformQueuedAt[FirstRig] == 0 and world.deformQueuedAt[LastRig] == 0 and world.deformQueuedAt[SoloRig] == 0)
    scene.nodes[0].translation.x = 2
    world.refresh(ref scene, [0_u32])
    for node in [FirstRig, LastRig, SoloRig]
    {
        let slot = world.instanceOf(node).slot
        let first = world.deformationOf(slot).joints
        Swag.require(world.deformation[first].w == 2 and world.deformQueuedAt[node] == world.refreshes)
    }

    let soloSlot = world.instanceOf(SoloRig).slot
    let soloPalette = world.deformationOf(soloSlot).joints
    let sharedRefresh = world.refreshes
    let cursor = world.changeCursor()
    scene.nodes[SoloJoint].translation.z = 6
    world.refresh(ref scene, [SoloJoint])
    Swag.require(changedSince(ref world, cursor).toSlice() == [soloSlot])
    Swag.require(world.deformQueuedAt[FirstRig] == sharedRefresh and world.deformQueuedAt[LastRig] == sharedRefresh)
    Swag.require(world.deformation[soloPalette + 5].w == 6)

    let dirty = scene.roots.toSlice()[until Joints]
    for joint in dirty
    {
        scene.nodes[joint].translation = {0, 3, 0}
    }

    world.refresh(ref scene, dirty)
    for node in [FirstRig, LastRig]
    {
        let slot = world.instanceOf(node).slot
        let first = world.deformationOf(slot).joints
        Swag.require(world.deformation[first].w == 0 and world.deformation[first + 1].w == 3)
        Swag.require(world.deformation[first + (Joints - 1) * 3 + 1].w == 3)
    }
    Swag.require(world.deformation[soloPalette + 1].w == 3 and world.deformation[soloPalette + 5].w == 6)
}

// Every placement of a deformed node takes the pose of its node with its own transform, whichever
// of them are live, and a second deformed node takes its own.
#test
{
    var scene:      Scene
    var mesh = triangles([Vector3.Zero, Vector3.UnitZ])
    var influences: SkinInfluences
    influences.joints.resize(12)
    let weight = Vector4{1, 0, 0, 0}
    influences.weights.add([weight, weight, weight])
    mesh.primitives[1].influences.add(#move influences)
    scene.meshes.add(#move mesh)

    var morphed = triangles([Vector3.Zero])
    var target: MorphTarget
    target.positions.add([Vector3.UnitX, Vector3.UnitX, Vector3.UnitX])
    morphed.primitives[0].targets.add(#move target)
    morphed.weights.add(0.75)
    scene.meshes.add(#move morphed)

    for joint in [3_u32, 4]
    {
        var skin: Skin
        skin.joints.add(joint)
        skin.inverseBindMatrices.add(Matrix4x4.createIdentity())
        scene.skins.add(#move skin)
    }

    for index in 3
    {
        var node = Node{mesh: index == 1 ? 1 : 0}
        node.skin = index == 0 ? 0 : index == 2 ? 1 : NoSkin
        for placement in 4
        {
            var place = Transform3.Identity
            place.position = {cast(f32, placement) * 10, cast(f32, index) * 5, 0}
            node.instances.add(place)
        }

        scene.nodes.add(#move node)
        scene.roots.add(cast(u32, index))
    }

    scene.nodes.add(Node{translation: {1, 2, 3}})
    scene.nodes.add(Node{translation: {-4, 0, 6}})
    scene.roots.add([3_u32, 4])

    let rig  = AnimationRig.create(ref scene)
    var pose = AnimationInstance.create(ref rig)
    var world: RenderWorld
    world.extract(ref scene)
    pose.bind(ref world)

    // The first placement of one node and a middle one of another are gone.
    let removed = [world.instancesOf(0)[0], world.instancesOf(2)[1]]
    for instance in removed
    {
        world.remove(instance)
    }

    for node in 3_u32
    {
        for instance in world.instancesOf(node) where world.contains(instance)
        {
            world.setLocalBounds(instance, Bounds{})
        }
    }

    pose.evaluate(ref world)
    Swag.require(pose.morphWeights(1) == [0.75_f32], "each placement completed the weights again")
    for node in 3_u32
    {
        var live = 0_u32
        for instance, placement in world.instancesOf(node) where world.contains(instance)
        {
            live += 1

            // One placement alone, as the only one of its node.
            var alone = scene
            let place = scene.nodes[node].instances[placement]
            alone.nodes[node].instances.clear()
            alone.nodes[node].instances.add(place)
            let aloneRig  = AnimationRig.create(ref alone)
            var alonePose = AnimationInstance.create(ref aloneRig)
            var control: RenderWorld
            control.extract(ref alone)
            alonePose.bind(ref control)
            alonePose.evaluate(ref control)

            let expected = control.instanceOf(node)
            requireMatrix(world.transform(instance), control.transform(expected))
            Swag.require(world.jointSkin(instance) == control.jointSkin(expected))
            Swag.require(world.boxes[instance.slot].center == control.boxes[expected.slot].center and
                         world.boxes[instance.slot].extent == control.boxes[expected.slot].extent)
            let count = world.jointCount(instance) * 3 + (world.morphWeightCount(instance) + 3) / 4
            for element in count
            {
                Swag.require(world.deformation[world.deformFirst[instance.slot] + element] == control.deformation[control.deformFirst[expected.slot] + element])
            }
        }

        Swag.require(live == (node == 1 ? 4_u32 : 3))
    }
}

// The box of the world holds the box of every instance exactly, and the one kept while the world
// stands still follows every change.
#test
{
    func requireBounds(world: *const RenderWorld, kept: *WorldBounds)
    {
        var expected: Bounds
        for box in world.boxes
        {
            expected.add(box.toBounds())
        }

        let result = world.bounds()
        Swag.require(result.min == expected.min and result.max == expected.max)
        let held = kept.of(world)
        Swag.require(held.min == expected.min and held.max == expected.max)
    }

    var world: RenderWorld
    var kept:  WorldBounds
    requireBounds(ref world, ref kept)

    var scene = hierarchy()
    world.extract(ref scene)
    requireBounds(ref world, ref kept)

    var handles: Array!{InstanceHandle}
    for index in 9
    {
        let place = Vector3{cast(f32, index) * 3.7 - 11, cast(f32, index % 4) * -2.3, cast(f32, index % 3) * 5.1}
        handles.add(world.add(0, Matrix4x4.createTranslation(place)))
        requireBounds(ref world, ref kept)
    }

    world.setTransform(handles[4], Matrix4x4.createTranslation({0, 90, 0}))
    requireBounds(ref world, ref kept)
    world.setLocalBounds(handles[8], Bounds{{-40, 0, 0}, {-30, 1, 1}})
    requireBounds(ref world, ref kept)
    world.setLocalBounds(handles[2], Bounds{})
    requireBounds(ref world, ref kept)
    world.remove(handles[4])
    requireBounds(ref world, ref kept)

    var other = world
    requireBounds(ref other, ref kept)
    world.clear()
    requireBounds(ref world, ref kept)
}

// Unpopulated columns can contain zero boxes before a mirror receives the later live slots.
#test
{
    var scene: Scene
    scene.meshes.add(triangles([Vector3{}]))
    for slots in [8_u32, 32768]
    {
        var source, mirror: RenderWorld
        source.extract(ref scene)
        let earlier = slots == 8 ? 6_u32 : 1_u32
        var expected: Bounds
        for index in earlier
        {
            let handle = source.add(0, Matrix4x4.createTranslation({40 + cast(f32, index), 50, 60}))
            expected.add(source.boxes[handle.slot].toBounds())
        }

        source.resizeSlots(slots - 1)
        let far = source.add(0, Matrix4x4.createTranslation({80, 90, 100}))
        source.resizeSlots(slots + 1)
        let near = expected
        expected.add(source.boxes[far.slot].toBounds())
        let actual = source.bounds()
        Swag.require(actual.min == expected.min and actual.max == expected.max)

        var handoff: WorldHandoff
        Swag.require(handoff.publish(ref source) and handoff.receive(ref mirror) == 1)
        let received = mirror.bounds()
        Swag.require(received.min == expected.min and received.max == expected.max)
        source.setLocalBounds(far, Bounds{})
        Swag.require(handoff.publish(ref source) and handoff.receive(ref mirror) == 1)
        let moved = mirror.bounds()
        Swag.require(moved.min == near.min and moved.max == near.max)
    }

    var empty: RenderWorld
    empty.resizeSlots(1024)
    Swag.require(empty.bounds().isEmpty())
}
