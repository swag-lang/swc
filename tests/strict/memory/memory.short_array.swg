#global #[Swag.StrictSafety]
#global public
using Core

// An element with an unknown number of a short array of structures that hold a list has a place for each field, so that a view put in one field
// does not count as what another field has.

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

// Right: what a slot was given is not what a slot owns.
func readGiven(value: *u64, index: u64)->u64
{
    var slots: [3] Slot
    if index < 3
    {
        slots[index].given = value
        slots[index].bytes.add(1)
        return slots[index].given != null ? 1 : 0
    }

    return 0
}

struct Lent
{
    #[Swag.View]
    seen:  [..] const u8 = []
    bytes: Array!{u8}
}

// Wrong: the view of a list is read after the list grew.
func readGrown(index: u64)->u8
{
    var own: Array!{u8}
    own.add(1)
    var slots: [3] Lent
    if index < 3
    {
        slots[index].seen = own.toSlice()
    }

    own.add(2)
    return slots[0].seen.count != 0 ? slots[0].seen[0] : 0     // swc-expected-error {{strict_err_ended_view}}
}

// Wrong: one slot shows the list of another one, which grows.
func readOtherSlot(first, second: u64)->u8
{
    var slots: [3] Lent
    if first < 3 and second < 3
    {
        slots[first].bytes.add(1)
        slots[second].seen = slots[first].bytes.toSlice()
        slots[first].bytes.add(2)
        return slots[second].seen[0]     // swc-expected-error {{strict_err_ended_view}}
    }

    return 0
}

// Wrong: a constant number and an unknown one can name the same slot.
func readConstant(index: u64)->u8
{
    var slots: [3] Lent
    slots[0].bytes.add(1)
    slots[1].seen = slots[0].bytes.toSlice()
    if index < 3
    {
        slots[index].bytes.add(2)
    }

    return slots[1].seen[0]     // swc-expected-error {{strict_err_ended_view}}
}

// Wrong: the slots leave the function with a view of its list.
func leaves(index: u64)->Lent
{
    var own: Array!{u8}
    own.add(1)
    var slots: [3] Lent
    if index < 3
    {
        slots[index].seen = own.toSlice()
    }

    return {seen: slots[0].seen}     // swc-expected-error {{strict_err_escaping_view}}
}

