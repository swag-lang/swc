#global #[Swag.StrictSafety]
#global internal
#global namespace Semantic

using Core

// Holds sets of small numbers, one after the other: a set goes into another one 64 numbers at a time.
struct RegionSets
{
    width: u64          // Words of a set
    bits:  Array!{u64}
}

impl RegionSets
{
    mtd start(count: u64)
        where ends .bits
    {
        .width = (count + 63) >> 6
        .bits.clear()
    }

    // Returns the place of a new set.
    mtd add()->u64
        where ends .bits
    {
        let result = .bits.count
        for _ in .width
        {
            .bits.add(0)
        }

        return result
    }

    mtd empty(set: u64)
    {
        for i in .width
        {
            .bits[set + i] = 0
        }
    }

    mtd const isEmpty(set: u64)->bool
    {
        for i in .width where .bits[set + i] != 0
        {
            return false
        }

        return true
    }

    mtd put(set: u64, bit: u32)
    {
        .bits[set + (bit >> 6)] |= 1_u64 << (bit & 63)
    }

    mtd const has(set: u64, bit: u32)->bool => .bits[set + (bit >> 6)] >> (bit & 63) & 1 != 0

    mtd const isShared(set, other: u64)->bool
    {
        for i in .width where .bits[set + i] & .bits[other + i] != 0
        {
            return true
        }

        return false
    }

    // Moves a set to another one, which it replaces.
    mtd take(from, into: u64)
    {
        for i in .width
        {
            .bits[into + i] = .bits[from + i]
            .bits[from + i] = 0
        }
    }

    mtd join(from, into: u64)
    {
        for i in .width
        {
            .bits[into + i] |= .bits[from + i]
        }
    }

    // Adds a set to another one, and what is new there to a third one. Returns whether something is.
    mtd give(from, into, fresh: u64)->bool
    {
        var result = false
        for i in .width
        {
            let added = .bits[from + i] & ~.bits[into + i]
            .bits[into + i]  |= added
            .bits[fresh + i] |= added
            result = result or added != 0
        }

        return result
    }
}
