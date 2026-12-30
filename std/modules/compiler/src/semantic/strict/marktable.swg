#global #[Swag.StrictSafety]
#global internal
#global namespace Semantic

using Core

// A table that forgets all its entries at once: the checkers clear theirs for each function, and a large one would make every
// function after it pay for its size.

// Gives a number for a key.
struct MarkTable
{
    readonly count: u64     // Of the entries since the last time that it was cleared

    private
    {
        slots: Array!{MarkSlot}
        stamp: u32 = 1
    }
}

private struct MarkSlot
{
    key:   u64
    value: u64
    stamp: u32
}

impl MarkTable
{
    mtd clear()
        where ends .slots
    {
        .count = 0
        if .stamp == Swag.U32.Max
        {
            .slots.clear()
            .stamp = 0
        }

        .stamp += 1
    }

    // Returns the number of a key, or `Swag.U64.Max` when it has none.
    mtd const find(key: u64)->u64
    {
        if .count == 0
        {
            return Swag.U64.Max
        }

        let slot = ref .slots[.slotOf(key)]
        return slot.stamp == .stamp ? slot.value : Swag.U64.Max
    }

    #[Swag.Inline]
    mtd const contains(key: u64)->bool => .find(key) != Swag.U64.Max

    // Sets the number of a key, which replaces the one that it had.
    mtd set(key, value: u64)
        where ends .slots
    {
        if 2 * (.count + 1) > .slots.count
        {
            .grow()
        }

        let slot = ref .slots[.slotOf(key)]
        .count     += slot.stamp == .stamp ? 0_u64 : 1
        deref slot = MarkSlot{key, value, .stamp}
    }

    // Gives a number to a key that has none. Returns false when it has one, which stays.
    mtd add(key, value: u64)->bool
        where ends .slots
    {
        if 2 * (.count + 1) > .slots.count
        {
            .grow()
        }

        let slot = ref .slots[.slotOf(key)]
        if slot.stamp == .stamp
        {
            return false
        }

        .count     += 1
        deref slot = MarkSlot{key, value, .stamp}
        return true
    }

    // Finds the place of a key, which is free when the table does not have it.
    private mtd const slotOf(key: u64)->u64
    {
        let slots  = .slots.toSlice()
        let stamp  = .stamp
        let mask   = slots.count - 1
        let spread = key * #wrap 0x9E3779B97F4A7C15
        var at     = (spread ^ spread >> 32) & mask
        while slots[at].stamp == stamp and slots[at].key != key
        {
            at = (at + 1) & mask
        }

        return at
    }

    private mtd grow()
        where ends .slots
    {
        let old   = .slots
        let stamp = .stamp
        reset(ref .slots, Math.max(2 * old.count, 64), MarkSlot{})
        .stamp = 1
        for ref slot in old where slot.stamp == stamp
        {
            deref .slots.opIndexPtr(.slotOf(slot.key)) = MarkSlot{slot.key, slot.value, 1}
        }
    }
}
