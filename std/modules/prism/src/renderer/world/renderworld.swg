#global public

using Core, Core.Math, Core.Math.Geometry

// Compact references into the source instance array. An inactive block owns
// no transforms in the render world and contributes no casters or ray instances.
internal struct DistanceBlock
{
    node: u32
    first: u32
    count: u32
    centers: Bounds
    active: bool
    full: bool
}

private var g_PlacementRevision: Swag.AtomicValue!{u64}
private var g_LightingRevision:  Swag.AtomicValue!{u64}
private var g_ChangeOrigin:      Swag.AtomicValue!{u64}
private var g_MaterialRevision:  Swag.AtomicValue!{u64}
private var g_IrradianceBindingRevision: Swag.AtomicValue!{u64}

// A node index that names no node.
private const NoNode = Swag.U32.Max

// Marks a node without entries in the placements of a [[Prism.RenderWorld]].
private const NoPlacement = Swag.U32.Max

// A slot index that names no slot.
private const NoSlot = Swag.U32.Max

// Names an instance of a [[Prism.RenderWorld]]; the zero value names nothing.
//
// Within the same world lifetime, a reused slot carries a new generation. Use
// [[Prism.InstanceReference]] for handles that may outlive that world or reach a different one.
struct InstanceHandle
{
    public
    {
        slot:       u32     // Index of the instance in the world's arrays.
        generation: u32     // Use count of the slot, zero for no instance.
    }
}

impl InstanceHandle
{
    // Reports whether the handle names an instance, live or removed since.
    mtd const isValid()->bool => .generation != 0
}

// One absolute placement change in a [[Prism.RenderWorld.setTransforms]] batch.
struct InstanceTransformEdit
{
    public
    {
        instance:  InstanceHandle     // Handle from the target world.
        transform: Matrix4x4          // New absolute transform in world coordinates.
    }
}

// A reference to an instance of one [[Prism.RenderWorld]] lifetime, including hand-off mirrors.
// Clearing, re-extracting or copying a world starts a new lifetime. Pass the reference back to
// [[Prism.RenderWorld.resolveInstance]] before applying delayed edits or selections.
#[Swag.Opaque]
struct InstanceReference
{
    lifetime: u64
    handle:   InstanceHandle
}

impl InstanceReference
{
    // Reports whether this reference was set. Use [[Prism.RenderWorld.resolveInstance]] to check that it still names a live instance.
    mtd const isValid()->bool => .lifetime != 0 and .handle.isValid()
}

// An axis-aligned box as a center and half extents, the form the frustum test reads.
internal struct WorldBox
{
    center: Vector3
    extent: Vector3     // Half the edge lengths; negative for an empty box.
}

// The placements owned by a visible grid cell, at its new render-space offset.
internal struct StreamPlacementMove
{
    placements: [..] const StreamCellPlacement
    handles:    [..] const InstanceHandle
    offset:     Vector3
}

private const StreamPlacementBlockSize = 512_u64

private struct StreamPlacementBlock
{
    cell:    u64
    first:   u64
    changed: [StreamPlacementBlockSize / 64] u64
}

internal const StreamGridParallelMin = 32_768_u64

// The transform and culling data of a static placement, computed before assigning a live slot.
internal struct PreparedStreamPlacement
{
    box:      WorldBox
    mirrored: bool
    singular: bool
}

internal impl WorldBox
{
    // Returns the box of `bounds`, empty when it is.
    func from(bounds: Bounds)->WorldBox
    {
        if bounds.isEmpty()
        {
            return {{}, {-1, -1, -1}}
        }

        // Round the center first. At a large offset it can land on one
        // endpoint, leaving the full interval on the other side.
        let center = bounds.min * 0.5 + bounds.max * 0.5
        return {center, Vector3.max(center - bounds.min, bounds.max - center)}
    }

    // Reports whether the box holds no point.
    #[Swag.Inline]
    mtd const isEmpty()->bool => .extent.x < 0

    // Returns the box that contains this one once `transform` maps it, for row vectors.
    mtd const transformed(transform: Matrix4x4)->WorldBox
    {
        if .isEmpty()
        {
            return me
        }

        // Match the rounded products of forward.swg. Transforming the
        // center separately loses the low bits of thin, translated boxes.
        let m      = transform.m
        let lo     = .center - .extent
        let hi     = .center + .extent
        let x      = Vector3{m[0, 0], m[0, 1], m[0, 2]}
        let y      = Vector3{m[1, 0], m[1, 1], m[1, 2]}
        let z      = Vector3{m[2, 0], m[2, 1], m[2, 2]}
        let t      = Vector3{m[3, 0], m[3, 1], m[3, 2]}
        let low    = Vector3.min(x * lo.x, x * hi.x) + Vector3.min(y * lo.y, y * hi.y) + Vector3.min(z * lo.z, z * hi.z) + t
        let high   = Vector3.max(x * lo.x, x * hi.x) + Vector3.max(y * lo.y, y * hi.y) + Vector3.max(z * lo.z, z * hi.z) + t
        let middle = low * 0.5 + high * 0.5
        return {middle, Vector3.max(middle - low, high - middle)}
    }

    // Returns the corners' box as [[Prism.Bounds]].
    mtd const toBounds()->Bounds
    {
        var result: #returntype
        if not .isEmpty()
        {
            result.add(.center - .extent)
            result.add(.center + .extent)
        }

        return result
    }
}

// How a box lies against a frustum.
internal enum Containment
{
    Outside     // Wholly outside one plane.
    Partial     // Crosses at least one plane; it may still miss at a corner.
    Inside      // Inside every plane.
}

// The six inward planes of a view frustum, one plane per SIMD lane. The last two lanes are zero.
internal struct CullPlanes
{
    x, y, z:          Simd.F32x8
    distance:         Simd.F32x8
    absX, absY, absZ: Simd.F32x8
}

internal impl CullPlanes
{
    // Returns the planes of the frustum seen through `viewProjection`, for row vectors.
    func from(viewProjection: Matrix4x4)->CullPlanes
    {
        let frustum = Frustum3.fromMatrix(viewProjection)
        let planes  = [frustum.left, frustum.right, frustum.bottom, frustum.top, frustum.near, frustum.far]
        var x, y, z, distance: [8] f32
        for plane, index in planes
        {
            x[index]        = plane.normal.x
            y[index]        = plane.normal.y
            z[index]        = plane.normal.z
            distance[index] = plane.distance
        }

        let nx = cast(Simd.F32x8, x)
        let ny = cast(Simd.F32x8, y)
        let nz = cast(Simd.F32x8, z)
        return {nx, ny, nz, cast(Simd.F32x8, distance), Math.abs(nx), Math.abs(ny), Math.abs(nz)}
    }

    // Returns how `box` lies against the planes. An empty box is outside.
    #[Swag.Inline]
    mtd const classify(box: WorldBox)->Containment
    {
        if box.isEmpty()
        {
            return .Outside
        }

        let zero   = Simd.splatWide(0_f32)
        let reach  = .absX * box.extent.x + .absY * box.extent.y + .absZ * box.extent.z
        let offset = .x * box.center.x + .y * box.center.y + .z * box.center.z - .distance
        if Simd.anyTrue(offset + reach < zero)
        {
            return .Outside
        }

        return Simd.anyTrue(offset - reach < zero) ? .Partial : .Inside
    }
}

// The kind of what a node places in a [[Prism.RenderWorld]].
internal enum NodeItemKind
{
    Instance     // A mesh placement, named by an [[Prism.InstanceHandle]].
    Light        // A light, named by a [[Prism.LightHandle]].
}

// Something a node places in a [[Prism.RenderWorld]] and that moves with the node: the slot it
// holds and the generation that names it, as its typed handle does.
//
// Whatever moves nodes, extraction or animation, places every item through
// [[Prism.RenderWorld.placeItem]], so a new kind of node-attached object (a camera, a
// reflection probe) follows the nodes by adding one kind and one case there.
internal struct NodeItem
{
    kind:       NodeItemKind
    slot:       u32
    generation: u32
}

internal impl NodeItem
{
    // Returns the item that names instance `instance`.
    func of(instance: InstanceHandle)->NodeItem => {.Instance, instance.slot, instance.generation}

    // Returns the item that names light `light`.
    func of(light: LightHandle)->NodeItem => {.Light, light.slot, light.generation}

    // Returns the instance the item names; it must be an instance.
    mtd const instance()->InstanceHandle => {.slot, .generation}

    // Returns the light the item names; it must be a light.
    mtd const light()->LightHandle => {.slot, .generation}
}

// A scene material whose values differ from the authored ones in a [[Prism.RenderWorld]].
internal struct WorldMaterial
{
    index: u32          // Index in the scene's materials.
    value: Material     // Current values, without a name.
}

// The instances that place one mesh whose materials let light through.
private struct MeshCasters
{
    slots:  Array!{u32}     // Their slots.
    queued: bool            // Whether their shadows must be drawn again.
}

// The box of every instance of a [[Prism.RenderWorld]], kept while its change log stands still.
internal struct WorldBounds
{
    cursor: ChangeCursor     // Changes of the world `bounds` holds; zero for none.
    bounds: Bounds
}

internal impl WorldBounds
{
    // Returns the box of the instances of `world`, taken again when a slot changed since.
    mtd of(world: *const RenderWorld)->Bounds
    {
        let cursor = world.changeCursor()
        if not cursor.origin or cursor.origin != .cursor.origin or cursor.serial != .cursor.serial
        {
            .bounds = world.bounds()
            .cursor = cursor
        }

        return .bounds
    }
}

// Where a reader of the change log of a [[Prism.RenderWorld]] stands: the log it read, and the
// serial of the first entry it has not read.
internal struct ChangeCursor
{
    origin: u64     // Log the cursor reads; zero for none.
    serial: u64
}

// One primitive placed by one instance, as culling keeps it for drawing.
internal struct DrawItem
{
    instance:  u32     // Slot of the instance.
    primitive: u32     // Index of the primitive across every mesh, mesh by mesh.
}

internal impl DrawItem
{
    mtd const id()->u64 => (cast(u64, .instance) << 32) | .primitive
}

// What a renderer draws, extracted from a [[Prism.Scene]] into flat arrays.
//
// A frame never reads the authored scene: [[Prism.RenderWorld.extract]] copies what drawing needs
// into one slot per instance, a mesh placed by a node, with its world transform, its normal
// matrix and its world box, in separate arrays that culling and recording walk in order. The
// world also keeps the local box of every mesh and primitive, so an instance can move without the
// scene. A node with `EXT_mesh_gpu_instancing` instances places one instance per entry of
// [[Prism.Node.instances]]. The punctual lights that nodes place are extracted the same way, one
// slot per light under a stable [[Prism.LightHandle]]. A hidden node places no instance and no
// light, and neither do the nodes under it.
//
// Instances are named by stable [[Prism.InstanceHandle]] values. After a node moves,
// [[Prism.RenderWorld.refresh]] updates only the instances of that node and its descendants;
// [[Prism.RenderWorld.add]], [[Prism.RenderWorld.setTransform]] and [[Prism.RenderWorld.remove]]
// change single instances, as simulation or streaming does. The world records the slots each
// change touches, so whatever mirrors the instances, the renderer's GPU copy or a world on
// another thread through a [[Prism.WorldHandoff]], copies those slots and not the whole world.
// A new instance takes the lowest free slot, and the free slots at the end are dropped, so a
// world that many instances left walks no long run of empty slots; the handles of the other
// instances stay valid. The world refers to meshes by their index in the scene it was extracted
// from, and draws with the GPU copy a [[Prism.Renderer]] uploaded from that same scene.
//
// The world holds no GPU resource and no pointer into the scene, so it can be filled on one
// thread while another renders a previous world.
#[Swag.Opaque, Swag.ReflectPublic]
struct RenderWorld
{
    // One entry per instance slot. A free slot places `NoMesh`.
    transforms:        Array!{Matrix4x4}
    placementRevision: u64                   // Identifies the current placements and model transforms.
    boxes:             Array!{WorldBox}      // World box of each instance.
    meshes:            Array!{u32}           // Mesh each instance places, or `NoMesh`.
    mirrored:          Array!{bool}          // Whether each transform mirrors its geometry.
    singular:          Array!{bool}          // Whether each transform has no inverse.
    moving:            Array!{bool}          // Whether each instance moved or deformed since it was added: its shadows are drawn apart from the still casters'.
    cellFades:         Array!{f32}           // Signed screen coverage for a streamed cell transition.
    generations:       Array!{u32}           // Generation of the handle naming each slot.
    freeSlots:         Array!{u32}
    instanceRandom:    Array!{f32}     // Allocated only for scenes that supply per-instance material values.
    irradianceSlots:   HashTable!{u32, u32}     // World slot to baked irradiance index plus one, for authored bindings only.
    irradianceBindingRevision: u64           // Changes when the slots are assigned different baked irradiance.
    liveCount:         u64
    depthRevision:     u64     // Changes when placements, deformation or wind can change scene depth.
    ownBoxes:          HashTable!{u32, WorldBox}     // Box in its own space of each instance that can leave the box of its mesh ([[localBox]]).

    // Range reservations survive dropped tail slots so a returning instance can reuse them.
    deformFirst:    Array!{u32}     // First element of the slot's range.
    deformationSerials: HashTable!{u32, u64}  // Change-log position after each live palette's last edit.
    deformCapacity:    Array!{u32}     // Elements the range holds.
    spareDeformation:  HashTable!{u32, Array!{u32}}     // Displaced palette offsets by exact range size.

    // Deformation of live slots, as ranges of `deformation` (renderworld.deform.swg).
    jointCounts:  Array!{u32}         // Joint matrices of the slot, zero when not skinned.
    jointSkins:   Array!{u32}         // Skin of the uploaded scene whose inverse bind matrices complete the slot's joint poses, `NoSkin` when the range holds joint matrices.
    weightCounts: Array!{u32}         // Morph weights of the slot, zero when not morphed.
    deformation:  Array!{Vector4}     // Joint matrices and morph weights of every slot.

    // Local boxes of the meshes the instances place.
    meshBoxes:      Array!{WorldBox}
    meshDisplacement: Array!{f32}   // World offset per axis, negative for a rigid material.
    hasDisplacement: bool
    meshFirst:      Array!{u32}     // First primitive of each mesh, then the primitive count.
    primitiveBoxes: Array!{WorldBox}
    targetFirst:    Array!{u32}        // First box of each mesh in `targetBoxes`, then their count.
    targetBoxes:    Array!{Bounds}     // Box of the position offsets of each morph target.

    // Extraction state of the last extracted scene, indexed like its nodes, except `placements`
    // and `placementNodes`: the instances of each node that places a mesh, one per placement.
    placements:       Array!{InstanceHandle}
    placementNodes:   Array!{u32}     // Node of each entry of `placements`.
    placementSources: Array!{u32}     // Authored node of each placement, when the importer preserves it.
    nodePlacements:   Array!{u32}     // First entry of each node in `placements`, or `NoPlacement`.
    nodeParents:      Array!{u32}
    nodeWorlds:       Array!{Matrix4x4}
    nodeReached:      Array!{bool}
    hasNodeHierarchy: bool             // Whether an extracted node has any children.
    deformedNodes:    Array!{u32}      // Nodes whose instance is deformed.
    morphedNodes:     Array!{u32}      // Nodes whose authored weights can change independently of refresh.
    deformJointStarts: Array!{u32}     // Starts of the lists in deformJointUsers, then their total size.
    deformJointUsers: Array!{u32}      // Node indices, then group indices offset by the node count.
    deformSkinGroups: Array!{DeformSkinGroup}  // Ranges of nodes using each shared skin.
    deformSkinNodes:  Array!{u32}
    deformQueuedAt:   HashTable!{u32, u64}  // Refresh in which each deformed node was last queued.
    deformJoints:     Array!{u32}      // Joint transforms visited by the current refresh.
    deformQueue:      Array!{u32}      // Nodes to update after their transforms and those of their joints.
    nodeShown:        Array!{bool}     // Whether the node and its ancestors are visible.
    nodeRefreshes:    Array!{u64}      // Refresh revision when each node was marked or placed.
    refreshes:        u64              // Revision of the last completed placement pass.

    windField:        WindField
    windSeconds:      f64
    windOriginX:      f64
    windOriginZ:      f64
    windRevision:     u64
    meshWind:         Array!{Vector4}
    meshWindRevision: u64
    windMeshes:       u32
    lights:           WorldLights         // Lights placed by nodes or added, see `lights.swg`.
    fogVolumes:       WorldFogVolumes     // Fog volumes added, see `fogvolumes.swg`.
    drawAtmosphere:    bool               // The scene shades its visible sky from directional lights.
    environmentIntensity: f32 = 1        // Authored environment light in the current scene pose.
    lightingRevision: u64                 // Identifies the current direct lights.
    fogRevision:      u64                 // Identifies the current fog volumes.

    // Materials of the scene that a pose changed, with their current values.
    materials:        Array!{WorldMaterial}
    materialRevision: u64     // Identifies the current values of `materials`, zero for the authored ones.

    // The instances whose shadows follow an animated material.
    casters:           Array!{MeshCasters}
    casterEntries:     HashTable!{u32, u32}     // Entry of `casters` of each mesh.
    castersOrigin:     u64         // Value of `instancesRevision` the lists follow.
    castersQueued:     bool        // Whether a list waits for `recastShadows`.
    instancesRevision: u64 = 1     // Grows when an instance comes or goes.

    lifetime:      u64    // Identity shared with hand-off mirrors until the contents are replaced.
    handoffOrigin: u64    // Publication stream that last updated this mirror, or zero.
    handoffNext:   u64    // Next packet that can extend the mirror's state.
    originRevision: u64  // Coordinate-origin revision carried by a world hand-off.

    // Log of the instance slots placed, deformed, added or removed, numbered by serials that only
    // grow and kept in a ring of a power of two entries, at least four per slot. Readers keep a
    // [[ChangeCursor]] and read the slots changed since with `changedSlots`.
    changeRing:   Array!{u32}
    changeOrigin: u64      // Names this log among every world and copy; zero before the first slot.
    changeStart:  u64      // First serial the log can still answer for after a restart or growth.
    changeEnd:    u64      // Serial of the next entry, raised atomically by parallel writers.
    stillBlocks: Array!{StillBlock}
    distanceBlocks: Array!{DistanceBlock}
    distanceOrder: Array!{u32}
    distanceEye: Vector3
    distanceAll: bool
    distanceView: bool
    raySelection: RaySelection
    extracting:   bool     // Whether `extract` fills the world, which logs nothing until done.
    still:        bool     // Whether nothing edits the world until it is cleared: it has no ring, and its readers keep no copy of what they read.
}

impl RenderWorld
{
    // Replaces the content of the world with the instances that `scene` places.
    //
    // Every node that a root reaches and that places a mesh becomes one instance per placement,
    // whose handles [[Prism.RenderWorld.instancesOf]] returns.
    mtd extract(scene: *const Scene)->void => .extractScene(scene, still: false)

    // Extracts a scene whose placements never change: the owner makes no edit before the next
    // extraction. The world then keeps no change log, and its readers no copy of its instances.
    internal mtd extractStill(scene: *const Scene)->void => .extractScene(scene, still: true)

    internal mtd extractCameraScene(scene: *const Scene, eye: Vector3, all: bool)
    {
        .extractScene(scene, still: true, distanceView: true, eye: eye, all: all)
    }

    private mtd extractScene(scene: *const Scene, still: bool, distanceView = false, eye: Vector3 = {}, all = false)
    {
        .clear()
        .still          = still
        .distanceView   = distanceView
        .drawAtmosphere = scene.drawAtmosphere
        .environmentIntensity = scene.environmentIntensity

        // Readers compare every slot of a new world anyway: the log starts once it is filled.
        .extracting = true
        defer
        {
            .extracting = false
            .reserveChanges()
        }

        .appendMeshCatalog(scene)
        .reservePlacements(scene)

        // Walk the hierarchy from the roots, parents before children.
        let nodeCount = scene.nodes.count
        .nodePlacements.resize(nodeCount)
        for ref first in .nodePlacements
        {
            deref first = NoPlacement
        }

        .nodeParents.resize(nodeCount)
        .nodeWorlds.resize(nodeCount)
        .nodeReached.resize(nodeCount)
        .nodeShown.resize(nodeCount)
        .nodeRefreshes.resize(nodeCount)
        .lights.nodeLights.resize(nodeCount)
        for ref parent in .nodeParents
        {
            deref parent = NoNode
        }

        // Pushed in reverse, so that instances follow the order of the roots and of the children.
        var pending: Array!{u32}
        for root in scene.roots.reversed()
        {
            pending.add(root)
        }

        while not pending.isEmpty()
        {
            let index = pending.popBack()
            let node  = ref scene.nodes[index]
            .nodeReached[index] = true
            discard .placeNode(scene, index)
            for child in node.children.reversed()
            {
                .nodeParents[child] = index
                .hasNodeHierarchy   = true
                pending.add(child)
            }
        }

        if distanceView
        {
            .updateDistanceBlocks(scene, eye, all)
        }

        // Skins read the world transforms of joints anywhere in the hierarchy.
        .indexDeformations(scene)
        for node in .deformedNodes
        {
            .deformNode(scene, node)
        }
        .indexStillBlocks()
        .releaseStillNodes()
        if .transforms.count
        {
            .notePlacementChange()
        }
    }

    // Releases the state that only a refresh reads. A still world is never refreshed, and only
    // the distance blocks of a view or deformed nodes read a node transform again.
    private mtd releaseStillNodes()
    {
        if not .still or not .distanceBlocks.isEmpty() or not .deformedNodes.isEmpty()
        {
            return
        }

        .nodeParents.free()
        .nodeWorlds.free()
        .nodeReached.free()
        .nodeShown.free()
        .nodeRefreshes.free()
    }

    // Refreshes the instances and lights of `nodes` and their descendants.
    //
    // `scene` is the scene last extracted, with updated local transforms, visibility or baked
    // irradiance assignments. A node hidden since the last refresh loses its instances and light.
    // A node shown again gets new ones at its current transform.
    //
    // Each affected node is placed once, with its affected ancestors placed first. A change of
    // hierarchy, mesh, skin binding or node count needs a new [[Prism.RenderWorld.extract]]. Skins follow the
    // refreshed joints wherever their node is, and changed morph weights apply to any node.
    // Returns the number of instance placements of the affected nodes.
    #[Swag.Discardable]
    mtd refresh(scene: *const Scene, nodes: [..] const u32)->u64
        => .refreshScene(scene, nodes, [], true)

    // Refreshes `nodes` and their descendants, and checks authored weights on `morphNodes`.
    //
    // Supply every node whose effective weights changed independently of the placement
    // refresh. Include nodes using any mesh defaults you changed. Duplicate and unchanged
    // entries are accepted. Entries without live placements are ignored. An empty
    // `morphNodes` skips the unrelated weight scan.
    // A placed node still gets its current deformation when its placement is refreshed.
    // Returns the number of instance placements of the affected nodes.
    #[Swag.Discardable]
    mtd refresh(scene: *const Scene, nodes, morphNodes: [..] const u32)->u64
        => .refreshScene(scene, nodes, morphNodes, false)

    private mtd refreshScene(scene: *const Scene, nodes, morphNodes: [..] const u32, scanMorphs: bool)->u64
    {
        Swag.assert(scene.nodes.count == .nodeWorlds.count, "the scene is not the one extracted")
        var pending: Array!{u32}
        let scheduled = .refreshes + 1
        .refreshes += 2
        if nodes.count > 1 and .hasNodeHierarchy
        {
            // Mark subtrees before placing them, so even an unlisted parent can cover a request.
            for node in nodes where .nodeReached[node] and .nodeRefreshes[node] != scheduled
            {
                if scene.nodes[node].children.isEmpty()
                {
                    continue
                }

                pending.add(node)
                while not pending.isEmpty()
                {
                    let index = pending.popBack()
                    if .nodeRefreshes[index] == scheduled
                    {
                        continue
                    }

                    .nodeRefreshes[index] = scheduled
                    pending.add(scene.nodes[index].children.toSlice())
                }
            }
        }

        var result = 0_u64
        for node in nodes where .nodeReached[node] and .nodeRefreshes[node] != .refreshes
        {
            let parent = .nodeParents[node]
            if parent != NoNode and .nodeRefreshes[parent] == scheduled
            {
                continue
            }

            result += .placeNode(scene, node)
            pending.add(scene.nodes[node].children.toSlice())
            while not pending.isEmpty()
            {
                let index = pending.popBack()
                result += .placeNode(scene, index)

                pending.add(scene.nodes[index].children.toSlice())
            }
        }

        let beforeDeformation = .changeEnd
        .deformRefreshed(scene, morphNodes, scanMorphs)
        if result or beforeDeformation != .changeEnd
        {
            .notePlacementChange(depthChanged: true)
        }

        return result
    }

    // Adds an instance placing mesh `mesh` of the extracted scene at `transform`.
    mtd add(mesh: u32, transform: Matrix4x4)->InstanceHandle => .addDeformed(mesh, transform, 0, 0)

    // Adds an instance placing mesh `mesh` at `transform`, deformed by `jointCount` joint matrices
    // and `weightCount` morph weights.
    //
    // The joint matrices start as the identity and the weights as zero; set them with
    // [[Prism.RenderWorld.setJointMatrices]], or the joint poses with
    // [[Prism.RenderWorld.setJointPoses]], and [[Prism.RenderWorld.setMorphWeights]], and the box
    // the deformation keeps the mesh in with [[Prism.RenderWorld.setLocalBounds]].
    mtd addDeformed(mesh: u32, transform: Matrix4x4, jointCount, weightCount: u32)->InstanceHandle
    {
        let handle = .appendInstance(mesh, transform, jointCount, weightCount)
        .notePlacementChange()
        return handle
    }

    private mtd appendInstance(mesh: u32, transform: Matrix4x4, jointCount, weightCount: u32)->InstanceHandle
    {
        Swag.assert(mesh < .meshBoxes.count, "the world does not know this mesh")
        var slot = .popFreeSlot()
        if slot == NoSlot
        {
            slot = cast(u32, .meshes.count)
            .transforms.add(transform)
            .boxes.add({})
            .meshes.add(mesh)
            .mirrored.add(false)
            .singular.add(false)
            .moving.add(false)
            .cellFades.add(0)
            .jointCounts.add(0)
            .jointSkins.add(NoSkin)
            .weightCounts.add(0)

            if slot == .deformFirst.count
            {
                .deformFirst.add(0)
                .deformCapacity.add(0)
            }

            // A dropped slot keeps its generation, so its old handles never name the new instance.
            if slot == .generations.count
            {
                .generations.add(0)
            }

            if not .extracting
            {
                .reserveChanges()
            }
        }
        else
        {
            .meshes[slot] = mesh
            .moving[slot] = false
        }

        .reserveDeformation(slot, jointCount, weightCount)

        .generations[slot] += 1
        .instancesRevision += 1
        .liveCount         += 1
        .depthRevision     += 1
        .place(slot, transform, deformed: jointCount != 0 or weightCount != 0)
        return {slot, .generations[slot]}
    }

    // Moves the instance `instance` to `transform` when its transform changes.
    mtd setTransform(instance: InstanceHandle, transform: Matrix4x4)
    {
        Swag.assert(.contains(instance), "the instance was removed")
        if .moveIfChanged(instance.slot, transform)
        {
            .notePlacementChange(depthChanged: true)
        }
    }

    // Applies a column of absolute transforms and returns the number of placements changed.
    //
    // Supply handles from this world. Empty and stale handles are skipped. The last live
    // edit for each instance wins, and an unchanged final transform adds no journal entry.
    // The change log follows the order of the winning edits. Placement and depth revisions
    // are published once after all changes. Call with exclusive access to this world and
    // keep the input stable until it returns, including while its worker jobs run.
    mtd setTransforms(edits: [..] const InstanceTransformEdit)->u64
    {
        if not edits.count or not .liveCount
        {
            return 0
        }

        // Monotone slots need no duplicate tracking. Otherwise take only the last live edit.
        var ordered = true
        for index in 1 until edits.count
        {
            if edits[index].instance.slot <= edits[index - 1].instance.slot
            {
                ordered = false
                break
            }
        }

        // Inspect large batches before dispatching jobs. A mostly unchanged column should
        // not wait on unrelated workers just to discover that most edits do nothing.
        const ParallelThreshold = 4096_u64
        let canSplit = edits.count >= ParallelThreshold and Swag.workerCount() != 0
        var winners: Array!{u64}
        if not ordered or canSplit
        {
            .collectEffectiveTransforms(edits, ordered, ref winners)
            if winners.isEmpty()
            {
                return 0
            }
        }

        let count   = winners.count ? winners.count : edits.count
        let changed = canSplit and count >= ParallelThreshold ?
            .moveTransformEditsParallel(edits, winners.toSlice()) :
            .moveTransformEdits(edits, winners.toSlice(), count)
        if changed
        {
            .notePlacementChange(depthChanged: true)
        }

        return changed
    }

    private mtd const collectEffectiveTransforms(edits: [..] const InstanceTransformEdit, ordered: bool, winners: *Array!{u64})
    {
        // Keep the duplicate search proportional to the rows of a sparse column.
        const SparseSlotRatio = 2048_u64
        let sparse = not ordered and edits.count <= .slotCount() / SparseSlotRatio
        var seen: BitArray
        var seenSparse: HashSet!{u32}
        if not ordered and not sparse
        {
            seen.resize(.slotCount())
        }

        for offset in edits.count
        {
            let index = edits.count - 1 - offset
            let edit = ref edits[index]
            let slot = edit.instance.slot
            if not .contains(edit.instance)
            {
                continue
            }

            if sparse
            {
                let prior = seenSparse.count
                discard seenSparse.add(slot)
                if seenSparse.count == prior
                {
                    continue
                }
            }
            else if not ordered
            {
                if seen[slot]
                {
                    continue
                }

                seen[slot] = true
            }

            if .transformDiffers(slot, ref edit.transform)
            {
                winners.add(index)
            }
        }
    }

    // Removes the instance `instance`; its handle no longer names anything.
    mtd remove(instance: InstanceHandle)
        where ends .freeSlots
    {
        .removeInstance(instance)
        .dropFreeTail()
        .notePlacementChange()
    }

    private mtd removeInstance(instance: InstanceHandle)
        where ends .freeSlots
    {
        Swag.assert(.contains(instance), "the instance was removed")
        let slot = instance.slot
        .cellFades[slot] = 0
        .moving[slot]    = false
        .meshes[slot]    = NoMesh
        if slot < .instanceRandom.count
        {
            .instanceRandom[slot] = 0
        }
        if not .irradianceSlots.isEmpty()
        {
            .updateBakedIrradiance(slot, 0)
        }

        if .isDeformed(slot)
        {
            .deformationSerials.remove(slot)
        }

        if not .ownBoxes.isEmpty()
        {
            .ownBoxes.remove(slot)
        }

        .instancesRevision += 1
        .boxes[slot]       = WorldBox.from({})
        .logChange(slot)
        .pushFreeSlot(slot)
        .liveCount     -= 1
        .depthRevision += 1
    }

    // Reports whether `instance` names a live instance of this world.
    mtd const contains(instance: InstanceHandle)->bool
    {
        return instance.isValid() and
               instance.slot < .meshes.count and
               .generations[instance.slot] == instance.generation and
               .meshes[instance.slot] != NoMesh
    }

    // Returns a world-scoped reference to the live instance, or an empty reference.
    mtd const referenceOf(instance: InstanceHandle)->InstanceReference
    {
        return .contains(instance) ? InstanceReference{.lifetime, instance} : InstanceReference{}
    }

    // Returns the live handle if the reference still names an instance of this world, or an empty handle.
    mtd const resolveInstance(reference: InstanceReference)->InstanceHandle
    {
        return .lifetime == reference.lifetime and .contains(reference.handle) ? reference.handle : InstanceHandle{}
    }

    // Returns the number of live instances.
    mtd const instanceCount()->u64 => .liveCount

    // Returns the first live instance placed by `node` in the extracted scene, or an invalid handle.
    mtd const instanceOf(node: u32)->InstanceHandle => .firstLivePlacement(.instancesOf(node))

    internal mtd const firstLivePlacement(placements: [..] const InstanceHandle)->InstanceHandle
    {
        for instance in placements where .contains(instance)
        {
            return instance
        }

        return {}
    }

    // Returns the instance handles placed by `node` in the extracted scene.
    //
    // There is one entry per [[Prism.Node.instances]] placement, or one for a single instance.
    // A node that places no mesh or that no root reaches has an empty slice.
    // Entries keep their placement order after removal. Use [[Prism.RenderWorld.contains]]
    // to check whether a handle in the slice is still live.
    mtd const instancesOf(node: u32)->[..] const InstanceHandle
    {
        if node >= .nodePlacements.count or .nodePlacements[node] == NoPlacement
        {
            return Swag.makeSlice(.placements.buffer, 0)
        }

        let first = .nodePlacements[node]
        var last  = first + 1
        while last < .placements.count and .placementNodes[last] == node
        {
            last += 1
        }

        return .placements[first until last]
    }

    // Returns the world transform of the live instance `instance`, for row vectors.
    mtd const transform(instance: InstanceHandle)->Matrix4x4
    {
        Swag.assert(.contains(instance), "the instance was removed")
        return .transforms[instance.slot]
    }

    // Returns the world-space box of every live instance.
    mtd const bounds()->Bounds
    {
        if not .liveCount
        {
            return {}
        }

        return .liveCount == .meshes.count ? .slotBounds!{false}() : .slotBounds!{true}()
    }

    private mtd const slotBounds!{CheckLive: bool}()->Bounds
    {
        // A lane load of a corner reads four floats, one past the last extent: the last box goes alone.
        let last = .boxes.count - 1
        let base = cast([*] const f32, cast(*const void, .boxes.storage()))
        const Stride = #sizeof(WorldBox) / #sizeof(f32)
        var lowest  = Simd.splat(Swag.F32.Max)
        var highest = Simd.splat(-Swag.F32.Max)
        for index in last where (not CheckLive or .meshes[index] != NoMesh) and not .boxes[index].isEmpty()
        {
            let center = Simd.load(base + index * Stride)
            let extent = Simd.load(base + index * Stride + 3)
            lowest  = Math.min(lowest, center - extent)
            highest = Math.max(highest, center + extent)
        }

        var low, high: [4] f32
        Simd.store(cast([*] f32, ref low), lowest)
        Simd.store(cast([*] f32, ref high), highest)
        var result = Bounds{{low[0], low[1], low[2]}, {high[0], high[1], high[2]}}
        if not CheckLive or .meshes[last] != NoMesh
        {
            result.add(.boxes[last].toBounds())
        }

        return result
    }

    // Forgets every instance, mesh, light and fog volume.
    mtd clear()
        where ends .casters
        where ends .materials
    {
        .depthRevision += 1
        .transforms.clear()
        .placementRevision = 0
        .originRevision = 0
        .boxes.clear()
        .meshes.clear()
        .instanceRandom.clear()
        .irradianceSlots = {}
        .irradianceBindingRevision = 0
        .mirrored.clear()
        .singular.clear()
        .moving.clear()
        .cellFades.clear()
        .generations.clear()
        .freeSlots.clear()
        .liveCount = 0
        .ownBoxes.clear()
        .deformationSerials.clear()
        .deformFirst.clear()
        .deformCapacity.clear()
        .spareDeformation.clear()
        .jointCounts.clear()
        .jointSkins.clear()
        .weightCounts.clear()
        .deformation.clear()
        .deformedNodes.clear()
        .morphedNodes.clear()
        .deformJointStarts.clear()
        .deformJointUsers.clear()
        .deformSkinGroups.clear()
        .deformSkinNodes.clear()
        .deformQueuedAt.clear()
        .deformJoints.clear()
        .deformQueue.clear()
        .targetFirst.clear()
        .targetBoxes.clear()
        .meshBoxes.clear()
        .meshDisplacement.clear()
        .hasDisplacement = false
        .meshWind.clear()
        .windMeshes       = 0
        .meshWindRevision += 1
        .meshFirst.clear()
        .primitiveBoxes.clear()
        .placements.clear()
        .stillBlocks.clear()
        .distanceBlocks.clear()
        .raySelection = {}
        .distanceOrder.clear()
        .distanceView = false
        .distanceAll = false
        .placementNodes.clear()
        .placementSources.clear()
        .nodePlacements.clear()
        .nodeParents.clear()
        .nodeWorlds.clear()
        .nodeReached.clear()
        .hasNodeHierarchy = false
        .nodeShown.clear()
        .nodeRefreshes.clear()
        .refreshes = 0
        .lights.clear()
        .fogVolumes.records.clear()
        .fogVolumes.generations.clear()
        .fogVolumes.freeSlots.clear()
        .fogVolumes.liveCount = 0
        .drawAtmosphere = false
        .environmentIntensity = 1
        .lightingRevision     = 0
        .fogRevision          = 0
        .materials.clear()
        .materialRevision = 0
        .casters.clear()
        .casterEntries.clear()
        .castersQueued     = false
        .instancesRevision += 1
        .changeRing.clear()
        .still = false
        .restartChanges(newLifetime: true)
    }

    // Gives a copy its own lifetime and change log.
    mtd opPostCopy()
    {
        .restartChanges(newLifetime: true)
    }
}

internal impl RenderWorld
{
    // Absolute X and Z in meters at the local render origin set by a streamed grid.
    mtd const renderOriginXZ()->[2] f64 => [.windOriginX, .windOriginZ]

    // Publishes one placement revision for the whole cell. The per-slot change log still
    // records each added or removed instance for incremental renderer updates.
    mtd addStreamPlacements(placements: [..] const StreamCellPlacement, offset: Vector3, handles: *Array!{InstanceHandle})
    {
        if not placements.count
        {
            return
        }

        handles.reserve(handles.count + placements.count)
        for placement in placements
        {
            handles.add(.appendInstance(placement.mesh, placement.translated(offset), 0, 0))
        }

        .notePlacementChange()
    }

    // Moves live members of a streamed cell to their authored placements at the new offset.
    // The caller publishes the placement revision after moving all affected cells.
    mtd moveStreamPlacements(placements: [..] const StreamCellPlacement, handles: [..] const InstanceHandle, offset: Vector3)->bool
    {
        if handles.count >= StreamGridParallelMin
        {
            return .moveLargeStreamCell(placements, handles, offset)
        }

        var changed = false
        for instance, index in handles where .contains(instance)
        {
            changed = .moveIfChanged(instance.slot, placements[index].translated(offset)) or changed
        }

        return changed
    }

    // Streamed cells own distinct handles. Workers update disjoint slots, then the
    // renderer appends the changed slots to the journal in placement order.
    private mtd moveLargeStreamCell(placements: [..] const StreamCellPlacement, handles: [..] const InstanceHandle, offset: Vector3)->bool
    {
        const Block = 512_u64
        var changed: Array!{u32}
        var counts: Array!{u32}
        changed.resize(handles.count)
        counts.resize((handles.count + Block - 1) / Block)
        let slots = changed.toSlice()
        let rows  = {world: me, placements, handles, offset, slots, counts: counts.toSlice()}
        let input = ref rows
        parallel for |input| block in counts.count
        {
            let first = block * Block
            let end   = Math.min(first + Block, input.handles.count)
            var count = 0_u32
            for index in first until end
            {
                let instance = input.handles[index]
                if input.world.contains(instance) and input.world.moveIfChanged(instance.slot, input.placements[index].translated(input.offset), journal: false)
                {
                    input.slots[first + count] = instance.slot
                    count += 1
                }
            }

            input.counts[block] = count
        }

        var total = 0_u64
        for count in counts
        {
            total += count
        }

        if not total or .changeRing.isEmpty()
        {
            return total != 0
        }

        var serial = Swag.atomicAdd(ref .changeEnd, total)
        let mask   = .changeRing.count - 1
        for count, block in counts where count
        {
            let first = block * Block
            let start = serial & mask
            let tail  = Math.min(count, .changeRing.count - start)
            Memory.copy(ref .changeRing[start], ref slots[first], tail * #sizeof(u32))
            if tail < count
            {
                Memory.copy(ref .changeRing[0], ref slots[first + tail], (count - tail) * #sizeof(u32))
            }

            serial += count
        }

        return true
    }

    // Moves several visible cells in one worker range once their combined work is large enough.
    mtd moveStreamGrid(cells: [..] const StreamPlacementMove)->bool
    {
        var count = 0_u64
        for cell in cells
        {
            count += cell.handles.count
        }

        if cells.count > 1 and count >= StreamGridParallelMin
        {
            return .moveLargeStreamGrid(cells)
        }

        var changed = false
        for cell in cells
        {
            changed = .moveStreamPlacements(cell.placements, cell.handles, cell.offset) or changed
        }

        return changed
    }

    // Cells own disjoint slots. Workers mark the changed rows of each block, then the renderer
    // appends their handles to the journal in cell and placement order.
    private mtd moveLargeStreamGrid(cells: [..] const StreamPlacementMove)->bool
    {
        const Block = StreamPlacementBlockSize
        var blocks: Array!{StreamPlacementBlock}
        for cell, index in cells
        {
            for block in (cell.handles.count + Block - 1) / Block
            {
                blocks.add({cell: index, first: block * Block})
            }
        }

        let rows  = {world: me, cells, blocks: blocks.toSlice()}
        let input = ref rows
        parallel for |input| index in blocks.count
        {
            let block = ref input.blocks[index]
            let cell  = ref input.cells[block.cell]
            let end   = Math.min(Block, cell.handles.count - block.first)
            var changed: [Block / 64] u64
            for row in end
            {
                let instance = cell.handles[block.first + row]
                if input.world.contains(instance) and input.world.moveIfChanged(instance.slot, cell.placements[block.first + row].translated(cell.offset), journal: false)
                {
                    changed[row / 64] |= 1_u64 << (row % 64)
                }
            }

            block.changed = changed
        }

        if .changeRing.isEmpty()
        {
            for ref block in blocks
            {
                for word in block.changed where word
                {
                    return true
                }
            }

            return false
        }

        let ring   = .changeRing.toSlice()
        let mask   = ring.count - 1
        let first  = .changeEnd
        var serial = first
        for ref block in blocks
        {
            let handles = cells[block.cell].handles
            for word, index in block.changed where word
            {
                let base = block.first + index * 64

                // A full word names 64 consecutive rows. Split the write at the ring end.
                if word == Swag.U64.Max
                {
                    let start = serial & mask
                    let tail  = Math.min(64, ring.count - start)
                    for row in tail
                    {
                        ring[start + row] = handles[base + row].slot
                    }

                    for row in 64 - tail
                    {
                        ring[row] = handles[base + tail + row].slot
                    }

                    serial += 64
                    continue
                }

                var bits = word
                while bits
                {
                    let row = base + cast(u64, Swag.trailingZeros(bits))
                    ring[serial & mask] = handles[row].slot
                    serial += 1
                    bits   &= bits - 1
                }
            }
        }

        if serial == first
        {
            return false
        }

        Swag.atomicStore(ref .changeEnd, serial)
        return true
    }

    private mtd moveTransformEdits(edits: [..] const InstanceTransformEdit, winners: [..] const u64, count: u64)->u64
    {
        let first = .changeEnd
        var changed = 0_u64
        for row in count
        {
            let index = winners.count ? winners[count - 1 - row] : row
            let edit  = ref edits[index]
            if .contains(edit.instance) and .moveIfChanged(edit.instance.slot, edit.transform, journal: false)
            {
                if .changeRing.count
                {
                    .changeRing[(first + changed) & (.changeRing.count - 1)] = edit.instance.slot
                }

                changed += 1
            }
        }

        if changed and .changeRing.count
        {
            Swag.atomicStore(ref .changeEnd, first + changed)
        }

        return changed
    }

    private mtd moveTransformEditsParallel(edits: [..] const InstanceTransformEdit, winners: [..] const u64)->u64
    {
        const Block = 1024_u64
        let count = winners.count
        let ring  = .changeRing.toSlice()
        let rows  = {world: me, edits, winners, ring, serial: .changeEnd, firstRetained: count - Math.min(count, ring.count)}
        let input = ref rows
        parallel for |input| block in (count + Block - 1) / Block
        {
            let first = block * Block
            let end   = Math.min(first + Block, input.winners.count)
            for row in first until end
            {
                let edit = ref input.edits[input.winners[input.winners.count - 1 - row]]
                let slot = edit.instance.slot
                input.world.noteMotion(slot)
                input.world.writePlacement(slot, edit.transform)
                if row >= input.firstRetained
                {
                    input.ring[(input.serial + row) & (input.ring.count - 1)] = slot
                }
            }
        }

        if ring.count
        {
            Swag.atomicStore(ref .changeEnd, rows.serial + count)
        }

        return count
    }

    // Computes placement data without adding an instance, for a cell prepared over several frames.
    mtd const prepareStreamPlacement(placement: *const StreamCellPlacement, offset: Vector3)->PreparedStreamPlacement
    {
        let transform   = placement.translated(offset)
        let determinant = transform.determinant()
        let box         = .meshBoxes[placement.mesh]
        let local       = .windBoxOf(box, placement.mesh, transform)
        return {local.transformed(transform), determinant < 0, determinant == 0}
    }

    // Writes the complete cell at once. The only work here is claiming slots and copying
    // their prepared records. Reserve one range in the change ring for all of the new slots.
    mtd addPreparedStreamPlacements(placements: [..] const StreamCellPlacement, offset: Vector3, prepared: [..] const PreparedStreamPlacement, handles: *Array!{InstanceHandle})
    {
        let count = prepared.count
        if not count
        {
            return
        }

        Swag.assert(placements.count == count and handles.isEmpty())
        handles.resize(count)
        var reused: u64
        while reused < count
        {
            let slot = .popFreeSlot()
            if slot == NoSlot
            {
                break
            }

            handles[reused].slot = slot
            reused += 1
        }

        // Old slots have unique handles. The remaining instances take a contiguous suffix.
        let tail = .meshes.count
        .resizeSlots(tail + count - reused, writeNewSlots: true)
        .reserveChanges()
        let rows = {world: me, placements: placements, offset: offset, prepared: prepared, entries: handles.toSlice(),
                    reused: reused, tail: tail, serial: Swag.atomicAdd(ref .changeEnd, count), mask: .changeRing.count - 1}
        let input = ref rows
        var write = func|input|(first, end: u64)
        {
            let world = input.world
            for index in first until end
            {
                let slot      = index < input.reused ? input.entries[index].slot : cast(u32, input.tail + index - input.reused)
                let placement = ref input.placements[index]
                let pose      = ref input.prepared[index]
                let mesh      = placement.mesh
                world.meshes[slot]         = mesh
                world.transforms[slot]     = placement.translated(input.offset)
                world.boxes[slot]          = pose.box
                world.mirrored[slot]       = pose.mirrored
                world.singular[slot]       = pose.singular
                world.moving[slot]         = false
                world.jointCounts[slot]    = 0
                world.jointSkins[slot]     = NoSkin
                world.weightCounts[slot]   = 0
                world.generations[slot]   += 1
                input.entries[index] = {slot, world.generations[slot]}
                world.changeRing[(input.serial + index) & input.mask] = slot
            }
        }

        const Block = 512_u64
        if count >= 32768
        {
            // Short blocks let the caller claim more of the copy when workers are busy.
            parallel for |ref write, count| block in (count + Block - 1) / Block
            {
                let first = block * Block
                write(first, Math.min(first + Block, count))
            }
        }
        else
        {
            write(0, count)
        }

        .instancesRevision += count
        .liveCount         += count
        .depthRevision     += count
        .notePlacementChange()
    }

    mtd removeStreamPlacements(handles: [..] const InstanceHandle)
        where ends .freeSlots
    {
        let before = .liveCount
        for handle in handles where .contains(handle)
        {
            .removeInstance(handle)
        }

        if .liveCount != before
        {
            .dropFreeTail()
            .notePlacementChange()
        }
    }

    // Camera dithering draws both levels during a fade. Ray tracing and
    // shadow maps follow the majority representation, preferring detail at a tie.
    func tracesCell(fade: f32)->bool => fade == 0 or fade >= 0.5 or (fade < 0 and fade > -0.5)

    // Publishes a new revision after adding, removing or moving instances. Set `depthChanged`
    // when the batch moved geometry. The renderer reads the revisions once the writers are done.
    mtd notePlacementChange(depthChanged = false)
    {
        Swag.atomicStore(ref .placementRevision, g_PlacementRevision.add(1) + 1)
        if depthChanged
        {
            discard Swag.atomicAdd(ref .depthRevision, 1)
        }
    }

    // Marks a change to the direct lights. Jobs can place disjoint lights in parallel.
    mtd noteLightingChange(slot: u32)
    {
        .lights.logChange(slot)
        Swag.atomicStore(ref .lightingRevision, g_LightingRevision.add(1) + 1)
    }

    // Marks a change to fog independently of the direct lights.
    mtd noteFogChange()
    {
        Swag.atomicStore(ref .fogRevision, g_LightingRevision.add(1) + 1)
    }

    // Returns where a reader that has read every change so far stands.
    mtd const changeCursor()->ChangeCursor => {.changeOrigin, .changeEnd}

    // Appends to `slots` the slots changed since `cursor`, in the order of the changes and maybe
    // several times, and returns true; or returns false when the log no longer answers for them:
    // the cursor reads another world or a copy, the world was cleared or replaced existing bounds,
    // or more changes happened than the ring keeps. Ring growth preserves its available history.
    // A reader without usable history compares every slot. A world that never had a slot answers
    // every cursor that names no log.
    //
    // Call it while nothing changes the world; readers may call it together.
    mtd const changedSlots(cursor: ChangeCursor, slots: *Array!{u32})->bool
        where ends slots
    {
        if cursor.origin != .changeOrigin or
           cursor.serial < .changeStart or
           cursor.serial > .changeEnd or
           .changeEnd - cursor.serial > .changeRing.count
        {
            return false
        }

        // A world that never had a slot has no ring.
        if cursor.serial == .changeEnd
        {
            return true
        }

        let ring  = .changeRing.toSlice()
        let count = .changeEnd - cursor.serial
        let first = cursor.serial & (ring.count - 1)
        let tail  = Math.min(count, ring.count - first)
        slots.add(ring[first until first + tail])
        if count > tail
        {
            slots.add(ring[0 until count - tail])
        }

        return true
    }

    // Records that the instance of slot `slot` moved or deformed, unless the world is being
    // extracted, where every instance takes its first place.
    #[Swag.Inline]
    mtd noteMotion(slot: u32)
    {
        if not .extracting
        {
            .moving[slot] = true
        }
    }

    mtd const hasDisplacedSurface(slot: u64)->bool =>
        .hasDisplacement and slot < .meshes.count and .meshes[slot] < .meshDisplacement.count and .meshDisplacement[.meshes[slot]] >= 0

    // Reports whether the instance of slot `slot` moved or deformed since it was added.
    mtd const isMoving(slot: u64)->bool => slot < .moving.count and (.moving[slot] or .hasDisplacedSurface(slot) or (.hasWind() and .windReach(slot) > 0))

    // Records a slot edit and, if its palette changed, stamps that palette at the same serial.
    // Writers of disjoint slots may record at the same time.
    #[Swag.Inline]
    mtd logChange(slot: u32, deformed: bool = false)
    {
        if not .changeRing.count
        {
            Swag.assert(not .still or .extracting, "a still world is edited")
            return
        }

        let serial = Swag.atomicAdd(ref .changeEnd, 1)
        .changeRing[serial & (.changeRing.count - 1)] = slot
        if deformed
        {
            // Pose writers can change disjoint instances concurrently, without moving their roots.
            discard Swag.atomicAdd(ref .depthRevision, 1)
            if let palette = .deformationSerials.tryFind(slot)
            {
                palette.value = serial + 1
            }
        }
    }

    // Identifies a world filled with lights or fog before any meshes are added.
    mtd ensureLifetime()
    {
        if not .lifetime
        {
            .lifetime = g_ChangeOrigin.add(1) + 1
        }
    }

    // Starts a new log: readers of the previous one compare every slot once.
    mtd restartChanges(newLifetime: bool = false)
    {
        .changeOrigin = g_ChangeOrigin.add(1) + 1
        .changeStart  = .changeEnd
        if newLifetime or not .lifetime
        {
            .lifetime      = .changeOrigin
            .handoffOrigin = 0
            .handoffNext   = 0
        }
    }

    // Grows the ring to at least four entries per slot while keeping the serials it still holds.
    mtd reserveChanges()
        where ends .changeRing
    {
        if .still
        {
            return
        }

        let oldSize = .changeRing.count
        let needed  = Math.max(.meshes.count * 4, 1024)
        if oldSize >= needed
        {
            return
        }

        var size = Math.max(oldSize, 1024)
        while size < needed
        {
            size *= 2
        }

        .changeRing.resize(size)
        if not oldSize
        {
            .restartChanges()
            return
        }

        // Old serials already overwritten cannot be recovered by increasing the capacity.
        .changeStart = Math.max(.changeStart, .changeEnd - Math.min(.changeEnd, oldSize))
        var serial = .changeStart
        while serial < .changeEnd
        {
            let oldOffset = serial & (oldSize - 1)
            let newOffset = serial & (size - 1)
            let count     = Math.min(.changeEnd - serial, oldSize - oldOffset)
            if newOffset != oldOffset
            {
                // Both capacities are powers of two. A moved run lands beyond the old ring.
                Memory.copy(ref .changeRing[newOffset], ref .changeRing[oldOffset], count * #sizeof(u32))
            }

            serial += count
        }
    }

    // Adds `slot` to the free slots, a binary heap whose first entry is the lowest, so that new
    // instances fill the lowest free slots and the free ones gather at the end of the arrays.
    mtd pushFreeSlot(slot: u32)
        where ends .freeSlots
    {
        var index = .freeSlots.count
        .freeSlots.add(slot)
        while index
        {
            let parent = (index - 1) / 2
            if .freeSlots[parent] <= slot
            {
                break
            }

            .freeSlots[index] = .freeSlots[parent]
            index = parent
        }

        .freeSlots[index] = slot
    }

    // Removes and returns the lowest free slot, or `NoSlot` when there is none. Entries past the
    // end of the arrays name dropped slots: when the lowest is one, they all are, and go.
    mtd popFreeSlot()->u32
    {
        if .freeSlots.isEmpty() or .freeSlots[0] >= .meshes.count
        {
            .freeSlots.clear()
            return NoSlot
        }

        let result = .freeSlots[0]
        let last   = .freeSlots.popBack()
        let count  = .freeSlots.count
        if count
        {
            var index = 0_u64
            for
            {
                var child = index * 2 + 1
                if child >= count
                {
                    break
                }

                if child + 1 < count and .freeSlots[child + 1] < .freeSlots[child]
                {
                    child += 1
                }

                if .freeSlots[child] >= last
                {
                    break
                }

                .freeSlots[index] = .freeSlots[child]
                index = child
            }

            .freeSlots[index] = last
        }

        return result
    }

    // Sizes the per-slot arrays for every placement of `scene`: growing them one instance at a
    // time copies them again and again, and leaves room that nothing uses.
    mtd reservePlacements(scene: *const Scene)
    {
        var count = 0_u64
        for ref node in scene.nodes where node.mesh < .meshBoxes.count
        {
            count += node.placementCount()
        }

        .placements.reserve(count)
        .placementNodes.reserve(count)
        .placementSources.reserve(count)
        .transforms.reserve(count)
        .boxes.reserve(count)
        .meshes.reserve(count)
        .mirrored.reserve(count)
        .singular.reserve(count)
        .moving.reserve(count)
        .cellFades.reserve(count)
        .jointCounts.reserve(count)
        .jointSkins.reserve(count)
        .weightCounts.reserve(count)
        .deformFirst.reserve(count)
        .deformCapacity.reserve(count)
        .generations.reserve(count)
    }

    // Drops the free slots at the end of the per-slot arrays. Generations and palette
    // reservations stay available when those slots are used again.
    mtd dropFreeTail()
    {
        var count = .meshes.count
        while count and .meshes[count - 1] == NoMesh
        {
            count -= 1
        }

        if count == .meshes.count
        {
            return
        }

        .transforms.resize(count)
        .boxes.resize(count)
        .meshes.resize(count)
        .mirrored.resize(count)
        .singular.resize(count)
        .moving.resize(count)
        .cellFades.resize(count)
        .jointCounts.resize(count)
        .jointSkins.resize(count)
        .weightCounts.resize(count)
    }

    // Appends asset bounds without changing existing slots, placements or their journal.
    mtd appendMeshCatalog(scene: *const Scene)
    {
        if .meshFirst.isEmpty()
        {
            // A mirror of a cleared world does not have the initial sentinels.
            .restartChanges()
        }
        else
        {
            discard .meshFirst.popBack()
            discard .targetFirst.popBack()
        }

        for mesh in scene.meshes
        {
            let index = cast(u32, .meshBoxes.count)
            .addTargetBoxes(mesh)
            .meshBoxes.add(WorldBox.from(mesh.bounds()))
            if mesh.wind.isValid()
            {
                discard .applyMeshWind(index, mesh.wind)
            }

            .meshFirst.add(cast(u32, .primitiveBoxes.count))
            var displacement = -1.0_f32
            for primitive in mesh.primitives
            {
                .primitiveBoxes.add(WorldBox.from(primitive.bounds()))
                if primitive.material < scene.materials.count
                {
                    let shader = scene.materials[primitive.material].materialShader
                    if shader < scene.materialShaders.count and hasMaterialDisplacement(scene.materialShaders[shader].source.toString())
                    {
                        displacement = Math.max(displacement, scene.materials[primitive.material].displacementExtent)
                    }
                }
            }
            .meshDisplacement.add(displacement)
            .hasDisplacement = .hasDisplacement or displacement >= 0
        }

        .meshFirst.add(cast(u32, .primitiveBoxes.count))
        .targetFirst.add(cast(u32, .targetBoxes.count))
    }
}

internal impl RenderWorld
{
    // Returns what maps the normals of slot `slot` to the world: the inverse transpose of its
    // transform, or the cofactors of a singular one.
    mtd const normalMatrix(slot: u64)->Matrix4x4
    {
        let transform = .transforms[slot]
        return rasterNormalMatrix(transform, transform.determinant())
    }

    // Returns the number of instance slots, live or free.
    mtd const slotCount()->u64 => .meshes.count

    // Returns the atlas binding plus one, or zero for dynamic diffuse lighting alone.
    mtd const bakedIrradianceOf(slot: u32)->u32 => .irradianceSlots.tryFind(slot)?.value orelse 0

    mtd setInstanceRandom(slot: u32, value: f32)->bool
    {
        if slot >= .instanceRandom.count
        {
            if not value
            {
                return false
            }
            .instanceRandom.resize(.meshes.count)
        }
        if .instanceRandom[slot] == value
        {
            return false
        }
        .instanceRandom[slot] = value
        return true
    }

    // Updates the sparse slot binding. A zero binding removes it. Returns whether it changed.
    #[Swag.Discardable]
    mtd updateBakedIrradiance(slot, binding: u32)->bool
    {
        if binding == .bakedIrradianceOf(slot)
        {
            return false
        }

        if binding
        {
            .irradianceSlots[slot] = binding
        }
        else
        {
            .irradianceSlots.remove(slot)
        }

        .irradianceBindingRevision = g_IrradianceBindingRevision.add(1) + 1
        return true
    }

    // Returns the item of kind `kind` that node `node` of the extracted scene places: its
    // instance of placement `placement`, or its light. An item naming nothing when the node
    // places none, as a hidden node places no light.
    mtd const nodeItem(node: u32, kind: NodeItemKind, placement: u32)->NodeItem
    {
        switch kind
        {
        case .Instance:
            let instances = .instancesOf(node)
            return NodeItem.of(placement < instances.count ? instances[placement] : InstanceHandle{})

        case .Light:
            return NodeItem.of(.lightOf(node))
        }
    }

    // Reports whether `item` names a live instance or light of this world.
    mtd const containsItem(item: NodeItem)->bool
    {
        switch item.kind
        {
        case .Instance: return .contains(item.instance())
        case .Light:    return .lights.contains(item.light())
        }
    }

    // Records `item` as what node `node` of the extracted scene places, as [[RenderWorld.nodeItem]]
    // returns it.
    mtd setNodeItem(node: u32, kind: NodeItemKind, placement: u32, item: NodeItem)
    {
        switch kind
        {
        case .Instance: .placements[.nodePlacements[node] + placement] = item.instance()
        case .Light:    .lights.nodeLights[node] = item.light()
        }
    }

    // Gives material `index` of the scene the values of `value`, which has no name. `entry` is where
    // it stands in `materials` when one rig animates them all; another place is searched. Returns
    // whether the material changed.
    mtd placeMaterial(index: u32, value: *const Material, entry: u64)->bool
        where .materials keeps value
        where ends .materials
    {
        var place = entry
        if place >= .materials.count or .materials[place].index != index
        {
            place = 0
            while place < .materials.count and .materials[place].index != index
            {
                place += 1
            }
        }

        if place < .materials.count
        {
            let current = ref .materials[place].value
            if sameMaterial(current, value)
            {
                return false
            }

            deref current = deref value
        }
        else
        {
            .materials.add(WorldMaterial{index, deref value})
        }

        .materialRevision = g_MaterialRevision.add(1) + 1
        return true
    }

    // Asks [[RenderWorld.recastShadows]] to draw the shadows of the instances of `meshes` again,
    // whose materials let another light through.
    mtd queueCasters(meshes: [..] const u32)
    {
        for mesh in meshes
        {
            if let entry = .casterEntries.tryFind(mesh)
            {
                .casters[entry.value].queued = true
                continue
            }

            // A mesh without a list yet has every list made again.
            .castersOrigin = 0
            discard .casterEntries.add(mesh, cast(u32, .casters.count))
            .casters.add(MeshCasters{queued: true})
        }

        .castersQueued = .castersQueued or meshes.count != 0
    }

    // Draws the queued shadows again, once however many poses queued them: their casters join the
    // moving ones, as those of a deformed instance do. The instances of a mesh are listed when
    // instances came or went since, so a steady playback visits only those it changes.
    mtd recastShadows()
    {
        if not .castersQueued
        {
            return
        }

        .castersQueued = false
        if .castersOrigin != .instancesRevision
        {
            .castersOrigin = .instancesRevision
            for ref casters in .casters
            {
                casters.slots.clear()
            }

            for mesh, slot in .meshes where mesh != NoMesh
            {
                if let entry = .casterEntries.tryFind(mesh)
                {
                    .casters[entry.value].slots.add(cast(u32, slot))
                }
            }
        }

        for ref casters in .casters where casters.queued
        {
            casters.queued = false
            for slot in casters.slots
            {
                .noteMotion(slot)
                .logChange(slot)
            }
        }
    }

    // Returns the current values of material `index` of the scene, or null when no pose changed it.
    // `entry` is where it stands in `materials` when one rig animates them all.
    mtd const material(index: u32, entry: u64 = 0)->maybe *const Material
    {
        if entry < .materials.count and .materials[entry].index == index
        {
            return ref .materials[entry].value
        }

        for ref material in .materials where material.index == index
        {
            return ref material.value
        }

        return null
    }

    // Moves the live item `item` to `offset` then the node world transform `nodeWorld`, for row
    // vectors, and does nothing when `item` names nothing live. `offset` places an instance of
    // `EXT_mesh_gpu_instancing` relative to its node, and is the identity for other items.
    //
    // An instance already at that transform is left as it is and logs no change: a pose writes
    // every item of its rig, of which few move, and the readers of the change log pay for each
    // slot it names.
    //
    // Items write only their own slot, so jobs may place disjoint items at the same time.
    // Returns whether a mesh placement changed. The caller publishes the batch revision.
    #[Swag.Discardable]
    mtd placeItem(item: NodeItem, offset, nodeWorld: Matrix4x4)->bool
    {
        if not .containsItem(item)
        {
            return false
        }

        let placed = offset.multiplied(nodeWorld)
        switch item.kind
        {
        case .Instance:
            return .moveIfChanged(item.slot, placed)

        case .Light:
            .setLightTransform(item.light(), placed)
            return false
        }
    }

    // Removes the live item `item`, and does nothing when it names nothing live.
    mtd removeItem(item: NodeItem)
        where ends .freeSlots
        where ends .lights.freeSlots
    {
        if not .containsItem(item)
        {
            return
        }

        switch item.kind
        {
        case .Instance: .remove(item.instance())
        case .Light:    .removeLight(item.light())
        }
    }

    // Target number of instance slots per culling batch when the pool has enough work.
    const CullBatch = 16384_u64

    // Smallest range worth scheduling when a view would leave workers idle.
    const MinCullBatch = CullBatch / 2

    // Appends to `items` the primitives of the instances in slots `first` until `end` that may be
    // seen through `planes`. With `shadows`, only the majority side of an HLOD fade casts.
    //
    // An instance crossing a plane tests each of its primitives, so a large mesh of many parts,
    // such as a building, draws only the parts in view.
    mtd const cull(planes: CullPlanes, first, end: u64, items: *Array!{DrawItem}, shadows = false)
        where ends items
    {
        for slot in first until end where not shadows or tracesCell(.cellFades[slot])
        {
            .cullSlot(planes, slot, items)
        }
    }

    // Appends to `items` the primitives of the instances in `slots` that may be seen through
    // `planes`, except, for an undeformed instance, those `gpuDrawn` marks: the GPU culls and
    // draws those ([[GpuCulling]]). Shadow views also leave moving instances on the CPU and
    // select only the majority side of a fade.
    mtd const cullSlots(planes: CullPlanes, slots: [..] const u32, gpuDrawn: [..] const bool, items: *Array!{DrawItem}, shadows = false)
        where ends items
    {
        for slot in slots where not shadows or tracesCell(.cellFades[slot])
        {
            if .isDeformed(slot) or .cellFades[slot] != 0 or (shadows and .isMoving(slot))
            {
                .cullSlot(planes, slot, items)
            }
            else
            {
                .cullSlot(planes, slot, items, gpuDrawn)
            }
        }
    }

    // Appends to `items` the primitives of slot `slot` that may be seen through `planes` and that
    // `skipped` does not mark.
    #[Swag.Inline]
    mtd const cullSlot(planes: CullPlanes, slot: u64, items: *Array!{DrawItem}, skipped: [..] const bool = [])
        where ends items
    {
        let mesh = .meshes[slot]
        if mesh == NoMesh
        {
            return
        }

        let containment = planes.classify(.boxes[slot])
        if containment == .Outside
        {
            return
        }

        let firstPrimitive = .meshFirst[mesh]
        let endPrimitive   = .meshFirst[mesh + 1]
        let testParts      = containment == .Partial and endPrimitive - firstPrimitive > 1 and not .isDeformed(slot)
        for primitive in firstPrimitive until endPrimitive
        {
            if primitive < skipped.count and skipped[primitive]
            {
                continue
            }

            if testParts and planes.classify(.windBox(.primitiveBoxes[primitive], slot).transformed(.transforms[slot])) == .Outside
            {
                continue
            }

            items.add(DrawItem{cast(u32, slot), primitive})
        }
    }
}

private impl RenderWorld
{
    // Computes the world transform of node `index` from its parent's, and moves its instances,
    // each instance transform applying before the node's world transform. A hidden node, or one
    // under a hidden node, removes its instances, and a node shown again gets new ones. Returns
    // the number of placements of the node, moved, added or removed.
    mtd placeNode(scene: *const Scene, index: u32)->u64
    {
        let node   = ref scene.nodes[index]
        let parent = .nodeParents[index]
        let local  = node.localTransform()
        let world  = parent == NoNode ? local : local.multiplied(.nodeWorlds[parent])
        let shown  = node.visible and (parent == NoNode or .nodeShown[parent])
        .nodeWorlds[index]    = world
        .nodeShown[index]     = shown
        .nodeRefreshes[index] = .refreshes
        if not .extracting and .deformJointStarts.count and .deformJointStarts[index] != .deformJointStarts[index + 1]
        {
            .deformJoints.add(index)
        }

        .placeNodeLight(scene, index, world, shown)
        if node.mesh == NoMesh or node.mesh >= .meshBoxes.count
        {
            return 0
        }

        // A skinned or morphed node deforms each of its placements: every one gets its own range
        // of the deformation array, filled with the same pose.
        let jointCount  = node.skin < scene.skins.count and scene.meshes[node.mesh].isSkinned() ? scene.skins[node.skin].joints.count : 0
        let weightCount = scene.meshes[node.mesh].targetCount()
        let count       = node.placementCount()
        if .nodePlacements[index] == NoPlacement
        {
            .nodePlacements[index] = cast(u32, .placements.count)
            for _ in count
            {
                .placements.add({})
                .placementNodes.add(index)
                .placementSources.add(node.sourceIndex)
            }

            if jointCount or weightCount
            {
                .deformedNodes.add(index)
            }
        }

        if not .extracting and (jointCount or weightCount)
        {
            .queueDeformation(index)
        }

        let limited = node.instanceEndDistance > 0
        var order: Array!{u64}
        if .distanceView and .extracting and shown and not node.instances.isEmpty() and (limited or count > InstanceTree.Fanout)
        {
            let local = .meshBoxes[node.mesh].center
            // The file can interleave distant regions. Group nearby centers before
            // allocating render slots, keeping the source order for placement handles.
            const Leaf = InstanceTree.Fanout
            var points: Array!{Vector3}
            var bounds: Bounds
            points.reserve(count)
            for instance in node.instances
            {
                let center = instance.toMatrix4x4().multiplied(world).transformPoint(local)
                points.add(center)
                bounds.add(center)
            }

            if count > Leaf
            {
                order = MeshPageCook.mortonOrder(points.toSlice(), [], bounds)
            }

            if limited
            {
                for block in (count + Leaf - 1) / Leaf
                {
                    let first = block * Leaf
                    let end   = Math.min(first + Leaf, count)
                    let start = cast(u32, .distanceOrder.count)
                    var centers: Bounds
                    for item in first until end
                    {
                        let source = cast(u32, order.isEmpty() ? item : order[item] & 0xFFFF_FFFF)
                        .distanceOrder.add(source)
                        centers.add(points[source])
                    }

                    .distanceBlocks.add({index, start, cast(u32, end - first), centers})
                }

                return count
            }
        }

        let first = .nodePlacements[index]
        let baked = node.bakedIrradiance < scene.bakedIrradiance.count ? node.bakedIrradiance + 1 : 0
        // Spatial order is internal. Handles remain indexed by source placement.
        for item in count
        {
            let placement = order.isEmpty() ? item : order[item] & 0xFFFF_FFFF
            let entry    = first + placement
            let instance = .placements[entry]
            if not shown
            {
                .removeItem(NodeItem.of(instance))
                .placements[entry] = {}
                continue
            }

            let offset = node.instances.isEmpty() ? Matrix4x4.createIdentity() : node.instances[placement].toMatrix4x4()
            var logged = true
            if .contains(instance)
            {
                logged = .placeItem(NodeItem.of(instance), offset, world)
            }
            else
            {
                .placements[entry] = .appendInstance(node.mesh, offset.multiplied(world), cast(u32, jointCount), cast(u32, weightCount))
            }

            let slot = .placements[entry].slot
            let random = placement < node.instanceRandom.count ? node.instanceRandom[placement] : 0
            let changedRandom = .setInstanceRandom(slot, random)
            if (.updateBakedIrradiance(slot, baked) or changedRandom) and not logged
            {
                .logChange(slot)
            }
        }

        return count
    }

    // A movement that leaves every block wholly in or out of range cannot change its placements.
    // A partial block, or configured ray selection, still needs its per-instance checks.
    internal mtd const needsDistanceUpdate(scene: *const Scene, eye: Vector3, all: bool)->bool
    {
        if not .raySelection.configured and .distanceBlocks.isEmpty()
        {
            return false
        }
        if all != .distanceAll
        {
            return true
        }
        if all or not ((.distanceEye - eye).lengthSquared() > 0)
        {
            return false
        }
        if .raySelection.configured
        {
            return true
        }

        for ref block in .distanceBlocks
        {
            let radius = scene.nodes[block.node].instanceEndDistance
            let radius2 = radius * radius
            let closest = Vector3.max(block.centers.min, Vector3.min(eye, block.centers.max))
            if not block.active and (closest - eye).lengthSquared() > radius2
            {
                continue
            }

            let far = Vector3.max(eye - block.centers.min, block.centers.max - eye)
            if block.full and far.lengthSquared() <= radius2
            {
                continue
            }

            return true
        }

        return false
    }

    // Only the blocks crossing the authored radius need per-instance tests.
    // Keep source placement indices stable for picking and baked lighting.
    internal mtd updateDistanceBlocks(scene: *const Scene, eye: Vector3, all: bool)
    {
        .distanceEye = eye
        .distanceAll = all
        var changed = false
        for ref block in .distanceBlocks
        {
            let node = ref scene.nodes[block.node]
            let radius2 = node.instanceEndDistance * node.instanceEndDistance
            let closest = Vector3.max(block.centers.min, Vector3.min(eye, block.centers.max))
            let touches = all or (closest - eye).lengthSquared() <= radius2
            if not touches and not block.active
            {
                continue
            }

            let far = Vector3.max(eye - block.centers.min, block.centers.max - eye)
            let inside = all or far.lengthSquared() <= radius2
            if inside and block.full
            {
                continue
            }

            let world = .nodeWorlds[block.node]
            let center = .meshBoxes[node.mesh].center
            let baked = node.bakedIrradiance < scene.bakedIrradiance.count ? node.bakedIrradiance + 1 : 0
            block.active = false
            block.full = inside
            for i in .distanceOrder.toSlice()[block.first until block.first + block.count]
            {
                let entry  = .nodePlacements[block.node] + i
                let handle = .placements[entry]
                var transform: Matrix4x4
                if touches
                {
                    transform = node.instances[i].toMatrix4x4().multiplied(world)
                }

                let visible = inside or (touches and (transform.transformPoint(center) - eye).lengthSquared() <= radius2)
                block.active = block.active or visible
                if visible == .contains(handle)
                {
                    continue
                }

                // Up to the first actual boundary crossing the world is static.
                // Readers can omit their motion history and CPU draw mirrors.
                if .still and not .extracting
                {
                    .still = false
                    .restartChanges(newLifetime: true)
                    .reserveChanges()
                }

                changed = true
                if visible
                {
                    let added = .appendInstance(node.mesh, transform, 0, 0)
                    .placements[entry] = added
                    if i < node.instanceRandom.count
                    {
                        discard .setInstanceRandom(added.slot, node.instanceRandom[i])
                    }
                    if baked
                    {
                        discard .updateBakedIrradiance(added.slot, baked)
                    }
                }
                else
                {
                    .removeInstance(handle)
                    .placements[entry] = {}
                }
            }
        }

        if changed and not .extracting
        {
            .dropFreeTail()
            .notePlacementChange()
        }

        .raySelection.update(me, scene.rayVisibility, eye, all)
    }

    // Moves a live slot only when its placement changes, leaving batch revisions to the caller.
    #[Swag.Inline]
    mtd moveIfChanged(slot: u32, transform: Matrix4x4, journal = true)->bool
    {
        if not .transformDiffers(slot, ref transform)
        {
            return false
        }

        .noteMotion(slot)
        .writePlacement(slot, transform)
        if journal
        {
            .logChange(slot)
        }

        return true
    }

    #[Swag.Inline]
    mtd const transformDiffers(slot: u32, transform: *const Matrix4x4)->bool
        => Memory.compare(ref .transforms[slot], transform, #sizeof(Matrix4x4)) != 0

    // Sets the transform of slot `slot` and everything derived from it.
    mtd place(slot: u32, transform: Matrix4x4, deformed: bool = false)
    {
        .writePlacement(slot, transform)
        .logChange(slot, deformed)
    }

    mtd writePlacement(slot: u32, transform: Matrix4x4)
    {
        let determinant = transform.determinant()
        .transforms[slot]     = transform
        .mirrored[slot]       = determinant < 0
        .singular[slot]       = determinant == 0
        .boxes[slot]          = .windBox(.localBox(slot), slot).transformed(transform)
    }
}

// Reports whether two unnamed materials hold the same values.
internal func sameMaterial(a, b: *const Material)->bool
{
    return Memory.compare(ref a.materialShader, ref b.materialShader, #sizeof(Material) - #offsetof(Material.materialShader)) == 0
}

// A rank-two affine transform still maps oriented areas to its surviving plane. Its
// cofactors transform those normals without dividing by the zero determinant.
internal func rasterNormalMatrix(transform: Matrix4x4, determinant: f32)->Matrix4x4
{
    if determinant != 0
    {
        return transform.invertedWithDeterminant(determinant).transposed()
    }

    let x      = Vector3{transform.m[0, 0], transform.m[0, 1], transform.m[0, 2]}
    let y      = Vector3{transform.m[1, 0], transform.m[1, 1], transform.m[1, 2]}
    let z      = Vector3{transform.m[2, 0], transform.m[2, 1], transform.m[2, 2]}
    let area: [3] Vector3 = [y.cross(z), z.cross(x), x.cross(y)]
    var result = Matrix4x4.createIdentity()
    for normal, row in area
    {
        result.m[row, 0] = normal.x
        result.m[row, 1] = normal.y
        result.m[row, 2] = normal.z
    }

    return result
}
