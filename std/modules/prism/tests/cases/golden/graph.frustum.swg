#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// Returns the ascending `slots` as ranges: `0-3,7,9-12`.
func rangesOf(slots: [..] const u32)->String
{
    var result: #returntype
    var index = 0_u64
    while index < slots.count
    {
        var last = index
        while last + 1 < slots.count and slots[last + 1] == slots[last] + 1
        {
            last += 1
        }

        result += result.count ? "," : ""
        result += Format.toString("%", slots[index])
        if last > index
        {
            result += Format.toString("-%", slots[last])
        }

        index = last + 1
    }

    return result
}

// Writes what the CPU culling of `world` keeps through `camera`: instances wholly inside the
// frustum, instances it crosses (whose primitives are then tested one by one), instances outside,
// the draw items the cull appends, and the slots that survive.
func cullLine(world: *const RenderWorld, camera: OrbitCamera, aspect: f32)->String
{
    let planes = CullPlanes.from(camera.viewMatrix().multiplied(camera.projectionMatrix(aspect)))
    var items: Array!{DrawItem}
    world.cull(planes, 0, world.slotCount(), ref items)
    var inside, partial, outside = 0_u32
    var seen: Array!{u32}
    for slot in world.slotCount()
    {
        switch planes.classify(world.boxes[slot])
        {
        case .Inside:  inside += 1
        case .Partial: partial += 1
        case .Outside: outside += 1
        }
    }

    for item in items where not seen.count or seen.back() != item.instance
    {
        seen.add(item.instance)
    }

    var result = Format.toString("inside %, crossing %, outside %", inside, partial, outside)
    result += Format.toString("; draw items %, instances %", items.count, seen.count)
    result += "; slots "
    result += seen.count ? rangesOf(seen.toSlice()) : "none"
    return result
}

// A camera orbiting and then crossing an eight by eight grid of cubes on a floor: for each
// position, how many instances the frustum keeps. A change of the projection, of the planes, of
// the boxes or of the way a crossing instance tests its primitives moves a count.
#[Swag.TestTag("golden")]
#test
{
    var scene = gridScene(8, 8, false)
    var world: RenderWorld
    world.extract(ref scene)
    var text = String.from("# graph/frustum.path\n")
    text += Format.toString("instances %, slot 0 is the floor\n", world.instanceCount())

    text += "orbit around the center, distance 9, pitch 30, fov 45\n"
    for step in 8
    {
        var camera: OrbitCamera
        camera.distance    = 9
        camera.sceneRadius = 20
        camera.yaw         = Angle.fromDegrees(cast(f32, step) * 45)
        camera.pitch       = Angle.fromDegrees(30)
        text               += Format.toString("  yaw %: ", step * 45)
        text               += cullLine(ref world, camera, 16.0 / 9.0)
        text               += "\n"
    }

    text += "close orbit, distance 5, pitch 20, fov 45, the target crossing the grid along X\n"
    for step in 9
    {
        var camera: OrbitCamera
        camera.target      = {cast(f32, cast(s32, step) * 2 - 8), 0, 0}
        camera.distance    = 5
        camera.sceneRadius = 20
        camera.yaw         = Angle.fromDegrees(90)
        camera.pitch       = Angle.fromDegrees(20)
        text               += Format.toString("  x %: ", cast(s32, step) * 2 - 8)
        text               += cullLine(ref world, camera, 16.0 / 9.0)
        text               += "\n"
    }

    text += "wide lens, distance 5, fov 90, looking along the rows\n"
    for step in 5
    {
        var camera: OrbitCamera
        camera.target      = {0, 0, cast(f32, cast(s32, step) * 4 - 8)}
        camera.distance    = 5
        camera.verticalFov = Angle.fromDegrees(90)
        camera.sceneRadius = 20
        camera.pitch       = Angle.fromDegrees(10)
        text               += Format.toString("  z %: ", cast(s32, step) * 4 - 8)
        text               += cullLine(ref world, camera, 1)
        text               += "\n"
    }

    assertGraph(text.toString(), "graph/frustum.path")
}
