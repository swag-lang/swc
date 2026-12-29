#global private

using Core, Core.Math

// Side of the instance grid before the trailing slot.
const GridSide = 64_u32

// Returns a scene placing one triangle mesh on every point of a grid, two units apart.
func gridScene()->Scene
{
    var result:    #returntype
    var primitive: Primitive
    let corners:   [3] Vector3 = [{0, 0, 0}, {1, 0, 0}, {0, 1, 0}]
    let indices:   [3] u32     = [0, 1, 2]
    primitive.positions.add(corners)
    primitive.indices.add(indices)
    var mesh: Mesh
    mesh.primitives.add(#move primitive)
    result.meshes.add(#move mesh)

    for x in GridSide
    {
        for y in GridSide
        {
            for z in GridSide
            {
                result.nodes.add(Node{mesh: 0, translation: {x * 2.0, y * 2.0, z * 2.0}})
                result.roots.add(cast(u32, result.nodes.count - 1))
            }
        }
    }

    // A partial range after the regularly placed instances.
    result.nodes.add(Node{mesh: 0, translation: {64, 64, 64}})
    result.roots.add(cast(u32, result.nodes.count - 1))
    return result
}

// Culling a world of a quarter million instances in parallel batches keeps exactly the draws
// that culling it on one thread keeps, in the same order, and moving a few nodes updates only
// their instances.
#[Swag.TestTag("stress")]
#test
{
    var scene = gridScene()
    var world: RenderWorld
    world.extract(ref scene)
    Swag.require(world.instanceCount() == GridSide * GridSide * GridSide + 1)

    // A camera inside the grid sees part of it.
    var camera: OrbitCamera
    camera.target      = {64, 64, 64}
    camera.distance    = 20
    camera.sceneRadius = 40
    camera.orbit(Angle.fromDegrees(30), Angle.fromDegrees(20))
    let planes = CullPlanes.from(camera.viewMatrix().multiplied(camera.projectionMatrix(1)))

    var sequential: Array!{DrawItem}
    world.cull(planes, 0, world.slotCount(), ref sequential)
    Swag.require(sequential.count > 0 and sequential.count < world.instanceCount())

    var jobs:                 Threading.TaskGraph
    var cameraCull, fullCull: ViewCulling
    var cameraDraws, full:    Array!{DrawItem}
    var profiler:             FrameProfiler
    let all:                  CullPlanes
    let cameraJob = cameraCull.schedule(FrameJobs{graph: ref jobs}, ref world, ref planes, ref cameraDraws, ref profiler, 2)
    let fullJob   = fullCull.schedule(FrameJobs{graph: ref jobs}, ref world, ref all, ref full, ref profiler, 2)
    let consume   = jobs.addCaller(func|ref cameraDraws, ref full, ref sequential, ref world|(_)
    {
        Swag.require(cameraDraws.count == sequential.count and full.count == world.instanceCount())
    })
    jobs.precede(cameraJob, consume)
    jobs.precede(fullJob, consume)
    expect jobs.run()
    for item, index in sequential
    {
        Swag.require(cameraDraws[index].instance == item.instance and cameraDraws[index].primitive == item.primitive)
    }

    for item, slot in full
    {
        Swag.require(item.instance == slot and item.primitive == 0)
    }

    // Retained tiles keep their previous casters while the other views share the worker pool.
    var shadows: ShadowMaps
    shadows.views.resize(3)
    shadows.viewCount         = shadows.views.count
    shadows.views[0].planes   = planes
    shadows.views[1].retained = true
    const RetainedItem = DrawItem{123, 456}
    shadows.views[1].items.add(RetainedItem)
    shadows.views[2].planes = planes
    let cullShadows = func|ref shadows, ref world, ref profiler|(job: Threading.TaskJob)
    {
        shadows.cull(ref world, job, ref profiler)
    }

    jobs.reset()
    discard jobs.add(cullShadows)
    expect jobs.run()
    let retained = ref shadows.views[1].items
    Swag.require(retained.count == 1 and
                 retained[0].instance == RetainedItem.instance and
                 retained[0].primitive == RetainedItem.primitive)
    for index in [0, 2]
    {
        let items = ref shadows.views[index].items
        Swag.require(items.count == sequential.count)
        for item, draw in sequential
        {
            Swag.require(items[draw].instance == item.instance and items[draw].primitive == item.primitive)
        }
    }

    // Reusing the batches for a single dirty tile replaces its casters in order.
    shadows.views[0].retained = true
    shadows.views[2].planes   = {}
    jobs.reset()
    discard jobs.add(cullShadows)
    expect jobs.run()
    Swag.require(shadows.views[0].items.count == sequential.count)
    let visible = ref shadows.views[2].items
    Swag.require(visible.count == world.instanceCount())
    for item, slot in visible
    {
        Swag.require(item.instance == slot and item.primitive == 0)
    }

    var moved: [64] u32
    for index in 64
    {
        moved[index] = cast(u32, index * 4096)
        scene.nodes[moved[index]].translation.y += 1
    }

    Swag.require(world.refresh(ref scene, moved) == 64)
    requireVector(world.transform(world.instanceOf(4096)).transformPoint({0, 0, 0}), {2, 1, 0})
}

// Scalar reference for the SIMD plane test. Transform every corner into homogeneous clip
// space and count corners outside each of the six clip planes.
func classifyClipCorners(box: WorldBox, viewProjection: Matrix4x4)->Containment
{
    var excluded: [6] u32
    for corner in 8
    {
        let x = corner & 1 ? box.extent.x : -box.extent.x
        let y = corner & 2 ? box.extent.y : -box.extent.y
        let z = corner & 4 ? box.extent.z : -box.extent.z
        let p = box.center + Vector3{x, y, z}

        // Keep the far-plane subtraction precise even when clip Z is almost equal to W.
        let m = viewProjection.m
        var clip: [4] f64
        for axis in 4
        {
            clip[axis] = cast(f64, m[0, axis]) * p.x + cast(f64, m[1, axis]) * p.y +
                         cast(f64, m[2, axis]) * p.z + m[3, axis]
        }

        let distances = [clip[3] + clip[0], clip[3] - clip[0], clip[3] + clip[1], clip[3] - clip[1], clip[3] + clip[2], clip[3] - clip[2]]
        for distance, plane in distances where distance < 0
        {
            excluded[plane] += 1
        }
    }

    var partial = false
    for count in excluded
    {
        if count == 8
        {
            return .Outside
        }

        partial = partial or count != 0
    }

    return partial ? .Partial : .Inside
}

// Two differently shaped views exercise the clip planes of a moving and a teleported camera.
// Compare the prepared draw order, including per-part rejection, with the scalar reference.
#[Swag.TestTag("stress")]
#test
{
    const Placements = 16385
    let offsets: [3] Vector3 = [{-5, 0, 0}, {0, 0, 0}, {5, 0, 0}]
    let indices: [3] u32     = [0, 1, 2]
    var parts:   Mesh
    for offset in offsets
    {
        var primitive: Primitive
        let a = offset + Vector3{-0.5, -0.5, -0.25}
        let b = offset + Vector3{0.5, -0.5, 0.25}
        let c = offset + Vector3{0, 0.5, 0.25}
        primitive.positions.add([a, b, c])
        primitive.indices.add(indices)
        parts.primitives.add(#move primitive)
    }

    var scene: Scene
    var noise: TestNoise
    scene.meshes.add(#move parts)
    for index in Placements
    {
        let axis     = Vector3{0.4, 0.6, 0.9}.normalized()
        let rotation = Quaternion.fromAxisAngle(axis, noise.range(0, 6))
        let scale    = Vector3{noise.range(0.5, 2), noise.range(0.1, 0.5), 1}
        let node     = Node{mesh: 0, rotation: rotation, scale: index & 1 ? scale : Vector3{-scale.x, scale.y, scale.z},
                            translation: {noise.range(-48, 48), noise.range(-32, 32), noise.range(-48, 48)}}
        scene.nodes.add(node)
        scene.roots.add(cast(u32, index))
    }

    var world: RenderWorld
    world.extract(ref scene)
    var jobs:     Threading.TaskGraph
    var profiler: FrameProfiler
    var culling:  [2] ViewCulling
    var draws, references: [2] Array!{DrawItem}
    var cameras:  [2] OrbitCamera = [{distance: 9, sceneRadius: 22}, {distance: 11, sceneRadius: 34}]
    let aspects:  [2] f32         = [16_f32 / 9, 0.75]
    var planes:   [2] CullPlanes
    var rejectedParts             = 0_u64
    for step in 4
    {
        cameras[0].target.x += 0.1875
        cameras[1].target   += step == 2 ? Vector3{32, 0, -30} : Vector3{0, 0.25, 0}
        cameras[0].orbit(Angle.fromDegrees(5), Angle.fromDegrees(2))
        cameras[1].orbit(Angle.fromDegrees(-7), Angle.fromDegrees(4))
        jobs.reset()
        for ref camera, view in cameras
        {
            let matrix = camera.viewMatrix().multiplied(camera.projectionMatrix(aspects[view]))
            planes[view] = CullPlanes.from(matrix)
            draws[view].clear()
            references[view].clear()
            for box, slot in world.boxes
            {
                let containment = classifyClipCorners(box, matrix)
                let actual      = planes[view].classify(box)
                Swag.require(actual == containment,
                             Format.toString("step %, view %, slot %, expected %, got %", step, view, slot, containment, actual))
                if containment == .Outside
                {
                    continue
                }

                for part in offsets.count
                {
                    let partBox = world.primitiveBoxes[part].transformed(world.transforms[slot])
                    if containment == .Partial and classifyClipCorners(partBox, matrix) == .Outside
                    {
                        rejectedParts += 1
                        continue
                    }

                    references[view].add(DrawItem{cast(u32, slot), cast(u32, part)})
                }
            }

            discard culling[view].schedule(FrameJobs{graph: ref jobs}, ref world, ref planes[view], ref draws[view], ref profiler, 2)
        }

        expect jobs.run()
        for view in cameras.count
        {
            Swag.require(draws[view].count == references[view].count and draws[view].count > 0)
            for item, index in references[view]
            {
                Swag.require(draws[view][index].id() == item.id())
            }
        }
    }

    Swag.require(rejectedParts > Placements / 4)
    Console.printf("frustum: % tested placements across two views, % parts rejected inside intersecting instances\n",
                   Placements * 8,
                   rejectedParts)
}
