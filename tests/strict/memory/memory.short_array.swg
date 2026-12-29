#global #[Swag.StrictSafety]
#global public
using Core

// Refused today: the elements of an array of 8 or less are places of their own, so that one with an unknown index can be any part of any of them. What
// the loop put in the field 'given' of an element then counts as what its field 'bytes' has.

struct Slot
{
    #[Swag.View]
    given: maybe *u64
    bytes: Array!{u8}
}

func fillAll(value: *u64)
{
    var slots: [3] Slot
    for i in 3
    {
        let slot = ref slots[i]
        slot.given = value
        slot.bytes.add(1)
    }
}
