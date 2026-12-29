#global internal

using Core, Core.Math

// Selects frustum-only culling when the completed occlusion sample for this
// stable classic view found nothing hidden. A periodic probe checks it again.
struct OcclusionPolicy
{
    view:       Matrix4x4
    origin:     u64
    depth:      u64
    materials:  u64
    revision:   u64
    width:      u32
    height:     u32
    epoch:      u64
    age:        u64
    next:       u64
    active:     bool
    open:       bool
}

impl OcclusionPolicy
{
    const MinSlots = 4096_u64
    const Interval = 64_u64

    mtd reset()
    {
        .active = false
        .open   = false
        .epoch += 1
    }

    mtd begin(device: IDevice, buffers: [..] GpuCullBuffer, slot: u32, frame: *const CameraFrame,
              world: *const RenderWorld, revision: u64, active: bool) fail
    {
        if not active
        {
            if .active
            {
                .reset()
            }

            return
        }

        let view = frame.view.multiplied(frame.outputProjection)
        if not .active or
           .origin != world.changeOrigin or .depth != world.depthRevision or
           .materials != world.materialRevision or .revision != revision or
           .width != frame.width or .height != frame.height or
           not Memory.bytesEqual(ref .view, ref view)
        {
            .reset()
            .active    = true
            .age       = 0
            .next      = 3
            .view      = view
            .origin    = world.changeOrigin
            .depth     = world.depthRevision
            .materials = world.materialRevision
            .revision  = revision
            .width     = frame.width
            .height    = frame.height
        }

        .age += 1
        if slot >= buffers.count
        {
            return
        }

        let buffer = ref buffers[slot]
        if buffer.occlusionTicket.isValid() and device.isComplete(buffer.occlusionTicket)
        {
            buffer.occlusionTicket = {}
            if buffer.occlusionEpoch == .epoch
            {
                try device.invalidateBuffer(buffer.occlusionReadback, 0, #sizeof(u32))
                let mapped = try device.mapBuffer(buffer.occlusionReadback)
                .open = not deref cast(*const u32, mapped.buffer)
            }
        }
    }

    mtd const due()->bool => .active and .age >= .next

    mtd const occludes()->bool => not .open or .due()
}

impl GpuCullBuffer
{
    mtd prepareOcclusionReadback(device: IDevice)->bool fail
    {
        if not .occlusionReadback.isValid()
        {
            .occlusionReadback = catch device.createBuffer({size: #sizeof(u32), usage: .CopyDest, memory: .Readback}, []) as error
            {
                if error is GpuMemoryBudgetError
                {
                    return false
                }

                fail error
            }
        }

        return true
    }
}
