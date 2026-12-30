#global public

using Core, Core.Math

// Limits the instances that participate in secondary rays in a static,
// single-camera [[Prism.View]]. An instance must pass both enabled tests.
// Rasterization, shadow maps and direct [[Prism.RenderWorld.extract]]
// retain the scene. The default keeps every instance.
struct RayVisibility
{
    public
    {
        distance: f32          // Maximum distance in meters to the closest point of the world box. Zero disables the test.
        minRadiusDegrees: f32  // Minimum apparent radius in degrees, measured from the box center. Zero disables the test.
    }
}

// One bit per world slot. The dense list is reused as proxy meshes arrive,
// independent of which primitives of a selected slot currently have geometry.
internal struct RaySelection
{
    configured: bool
    active: bool
    revision: u64
    masks: Array!{u64}
    slots: Array!{u32}
}

internal impl RaySelection
{
    mtd update(world: *const RenderWorld, policy: RayVisibility, eye: Vector3, all: bool)
    {
        let distance = policy.distance > 0 and Math.isFinite(policy.distance) ? policy.distance : 0
        let ratio = policy.minRadiusDegrees > 0 and policy.minRadiusDegrees < 90 ?
                    Math.tan(Angle.fromDegrees(policy.minRadiusDegrees).radians) : 0
        .configured = distance > 0 or ratio > 0
        let enabled = .configured and not all
        if not enabled
        {
            if .active
            {
                .revision += 1
                .active = false
                .slots.clear()
                .masks.clear()
            }

            return
        }

        let count = (world.slotCount() + 63) / 64
        var next: Array!{u64}
        next.resize(count)
        let masks = next.toSlice()
        let distance2 = distance * distance
        let ratio2 = ratio * ratio
        parallel for |world, eye, masks, distance2, ratio2| block in count
        {
            let first = block * 64
            let end = Math.min(first + 64, world.slotCount())
            var bits = 0_u64
            for slot in first until end where world.meshes[slot] != NoMesh
            {
                let box = world.boxes[slot]
                if not box.isEmpty()
                {
                    let delta = box.center - eye
                    let gap = Vector3.max(Vector3.max(delta, -delta) - box.extent, Vector3.Zero)
                    if (distance2 > 0 and gap.lengthSquared() > distance2) or
                       box.extent.lengthSquared() < ratio2 * delta.lengthSquared()
                    {
                        continue
                    }
                }

                bits |= 1_u64 << (slot - first)
            }

            masks[block] = bits
        }

        if .active and .masks.count == count and (not count or Memory.compare(.masks.storage(), next.storage(), count * #sizeof(u64)) == 0)
        {
            return
        }

        .revision += 1
        .active = true
        .masks = #move next
        .slots.clear()
        for mask, block in .masks
        {
            var bits = mask
            while bits
            {
                .slots.add(cast(u32, block * 64 + Math.trailingZeros(bits)))
                bits &= bits - 1
            }
        }
    }
}
