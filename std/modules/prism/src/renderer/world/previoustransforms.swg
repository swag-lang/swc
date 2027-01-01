#global internal

using Core, Core.Math

// The model transform each instance slot of a world had in the previous frame of a view, on the
// GPU, indexed like the draw table ([[DrawTable]]): the G-buffer pass reads the motion of its
// surfaces from it.
//
// Indexed by slot rather than by the position of a draw, the table lets the G-buffer draws of one
// primitive merge into one instanced draw, as the draws of the other passes do. Each view keeps
// its own table, since each has its own previous frame ([[TemporalState]]). An update writes only
// the slots whose previous transform may have changed: those the world changed since the last
// update, and those it changed between the two updates before, whose previous transform has
// since become the one they took then.
//
// The instances of a still world never move: the view keeps no table, whose descriptor is then
// zero, and the shaders read the transform of the draw table instead.
struct PreviousTransformTable
{
    buffer:  ElementArray          // Previous transform of each slot.
    models:  Array!{Matrix4x4}     // Staging of `buffer`, as last written.
    dirty:   DirtyRecords          // Records of `models` to write to `buffer`.
    cursor:  ChangeCursor          // Change log of the world the table mirrors, read up to here.
    changes: Array!{u32}           // Slots the world changed since `cursor`.
    recent:  Array!{u32}           // Slots the world changed before the last update, since the one before.
    valid:   bool                  // Whether the last update followed a finished previous frame.
    written: bool                  // Whether the table mirrors the world at `cursor`.
}

impl PreviousTransformTable
{
    // Writes the transform each slot of `world` had in the previous frame of `temporal`, which
    // has begun the current frame: its current transform when there was no previous frame or the
    // slot held another instance then.
    mtd update(device: IDevice, world: *const RenderWorld, temporal: *const TemporalState) fail
        where ends .changes
        where ends .dirty.indices
        where ends .dirty.runs
        where ends .models
    {
        let count = world.slotCount()
        if not count or world.still
        {
            if .buffer.buffer.isValid() or .models.capacity or .recent.capacity or .changes.capacity or
               .dirty.indices.capacity or .dirty.runs.capacity
            {
                .release(device)
                .models.free()
                .recent.free()
                .changes.free()
                .dirty.indices.free()
                .dirty.runs.free()
            }

            return
        }

        // A failed GPU write leaves the table unknown: the next update writes every slot.
        defer #fail .written = false

        .changes.clear()
        let valid = temporal.valid or temporal.outputValid
        let known = .written and valid == .valid and world.changedSlots(.cursor, ref .changes)
        let kept  = known ? Math.min(.models.count, count) : 0
        .models.resize(count)
        if known
        {
            for slot in .recent where slot < kept
            {
                .refresh(world, temporal, slot)
            }

            for slot in .changes where slot < kept
            {
                .refresh(world, temporal, slot)
            }
        }
        else
        {
            .dirty.markAll()
        }

        // Slots past those written are new, or every slot when the table was unknown.
        for slot in kept until count
        {
            .models[slot] = previousModel(world, temporal, cast(u32, slot))
            .dirty.mark(slot)
        }

        const PerModel = #sizeof(Matrix4x4) / #sizeof(Vector4)
        let elements = Swag.makeSlice(cast([*] const Vector4, cast(*const void, .models.storage())), count * PerModel)
        try .dirty.write(device, ref .buffer, elements, PerModel)
        swap(ref .recent, ref .changes)
        .cursor  = world.changeCursor()
        .valid   = valid
        .written = true
    }

    // Destroys the table on `device`; the next update writes every slot again.
    mtd release(device: IDevice)
    {
        .buffer.release(device)
        .models.clear()
        .recent.clear()
        .dirty.markAll()
        .written = false
    }

    // Returns the record of slot `slot`: its previous transform, whose last element is zero rather than one when the slot held no
    // instance or another one then. The deformation in the range of the slot is then not that of the instance either.
    private func previousModel(world: *const RenderWorld, temporal: *const TemporalState, slot: u32)->Matrix4x4
    {
        var model = temporal.previousTransform(world, slot)
        if not temporal.hadInstance(world, slot)
        {
            model.m[3, 3] = 0
        }

        return model
    }

    // Updates the previous transform of slot `slot` and marks it when it changed.
    private mtd refresh(world: *const RenderWorld, temporal: *const TemporalState, slot: u32)
    {
        let model = previousModel(world, temporal, slot)
        if not Memory.bytesEqual(ref .models[slot], ref model)
        {
            .models[slot] = model
            .dirty.mark(slot)
        }
    }
}
