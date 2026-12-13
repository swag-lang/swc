#global if #command == Swag.CompilerCommand.Test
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

    var jobs: Threading.TaskGraph
    var cameraCull, fullCull: ViewCulling
    var cameraDraws, full: Array!{DrawItem}
    var profiler: FrameProfiler
    let all: CullPlanes
    let cameraJob = cameraCull.schedule(ref jobs, ref world, ref planes, ref cameraDraws, ref profiler, 2)
    let fullJob   = fullCull.schedule(ref jobs, ref world, ref all, ref full, ref profiler, 2)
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
