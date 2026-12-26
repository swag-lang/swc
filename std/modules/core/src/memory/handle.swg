#global #[Swag.StrictSafety, Swag.NeverLocks]
#global export

// Finds an object in a [[Core.HandleTable]], or nothing once the object left the table.
//
// It is a number and not an address: it can be kept, copied and compared after the end of the object.
// The default one finds nothing.
#[Swag.Opaque, Swag.Operators(opEquals)]
struct Handle!{T}
{
    private
    {
        index:      u32
        generation: u32     // Even when nothing was ever given this handle
    }
}

impl Handle
{
    // Returns whether this is the default handle, which finds nothing in any table.
    mtd const isNone()->bool => .generation == 0
}

private struct HandleSlot!{T}
{
    #[Swag.View]
    object:     maybe *T
    generation: u32     // Odd when the slot has an object
    nextFree:   u32     // Next slot without an object plus one, or zero
}

// Gives handles to objects that it does not own.
//
// Who releases an object removes its handle first. A handle never finds another object than its own, even when
// its slot is used again. Use a handle with the table that gave it only: another table can find one of its own objects.
// The table has no protection for several threads.
#[Swag.Opaque, Swag.NoCopy]
struct HandleTable!{T}
{
    private
    {
        slots:     Array!{HandleSlot!{T}}
        firstFree: u32     // Plus one, or zero
        used:      u64
    }
}

impl HandleTable
{
    // Gives a handle to `object`, which needs to stay at this address until [[remove]].
    mtd add(object: *T)->Handle!{T}
        where .slots.buffer keeps object
        where ends .slots.buffer
    {
        if .firstFree == 0
        {
            Swag.assert(.slots.count < Swag.U32.Max, "too many handles")
            .slots.add({})
            .firstFree = cast(u32, .slots.count)
        }

        let index = .firstFree - 1
        let slot  = .slots.opIndexPtr(index)
        .firstFree      = slot.nextFree
        slot.nextFree   = 0
        slot.object     = object
        slot.generation += 1
        .used           += 1
        return {index, slot.generation}
    }

    // Returns the object of a handle, or null when it was removed.
    mtd const find(handle: Handle!{T})->maybe *T
    {
        if handle.index >= .slots.count
        {
            return null
        }

        let slot = .slots.opIndexPtr(handle.index)
        return slot.generation == handle.generation ? slot.object : null
    }

    // Returns whether a handle finds an object.
    mtd const contains(handle: Handle!{T})->bool => .find(handle) != null

    // Forgets the object of a handle, which finds nothing from now on. Returns false when it already found nothing.
    mtd remove(handle: Handle!{T})->bool
    {
        if not .contains(handle)
        {
            return false
        }

        let slot = .slots.opIndexPtr(handle.index)
        slot.object = null
        .used       -= 1
        if slot.generation == Swag.U32.Max
        {
            // Every number was given: the slot is not used again, so that no handle comes twice.
            slot.generation = 0
            return true
        }

        slot.generation += 1
        slot.nextFree   = .firstFree
        .firstFree      = handle.index + 1
        return true
    }

    // Returns the number of objects.
    mtd const count()->u64 => .used
}
