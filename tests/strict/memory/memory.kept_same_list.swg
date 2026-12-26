#global #[Swag.StrictSafety]
#global private
using Core

// The elements of one slice are several places: a view that goes from one to another is kept there. `values keeps values` tells it, about all that
// the elements lead to.

struct Item
{
    value: s32
    name:  String
}

struct Slot
{
    #[Swag.View]
    item: maybe *Item
}

struct Two
{
    slots: [2] Slot
}

struct Record
{
    #[Swag.View]
    text: string
    kind: u8
}

func copies(values: [..] Slot)
{
    values[0].item = values[1].item
}

func copiesTwo(two: *Two)
{
    two.slots[0].item = two.slots[1].item
}

internal func copiesSaid(values: [..] Slot)
    where values keeps values
{
    values[0].item = values[1].item
}

// Wrong: the first slot shows the item too.
func readsSlice()->s32
{
    var slots: [2] Slot
    if true
    {
        var item: Item
        slots[1].item = ref item
        copies(slots[0 until 2])
        slots[1].item = null
    }

    let last = slots[0].item     // swc-expected-error {{strict_err_ended_view}}
    return last ? last.value : 0
}

// Wrong.
func readsList()->s32
{
    var slots: Array!{Slot}
    slots.add({})
    slots.add({})
    if true
    {
        var item: Item
        slots[1].item = ref item
        copies(slots.toSlice())
        slots[1].item = null
    }

    let last = slots[0].item     // swc-expected-error {{strict_err_ended_view}}
    return last ? last.value : 0
}

// Wrong.
func readsTwo()->s32
{
    var two: Two
    if true
    {
        var item: Item
        two.slots[1].item = ref item
        copiesTwo(ref two)
        two.slots[1].item = null
    }

    let last = two.slots[0].item     // swc-expected-error {{strict_err_ended_view}}
    return last ? last.value : 0
}

// Wrong: the clause tells it.
func readsSaid()->s32
{
    var slots: [2] Slot
    if true
    {
        var item: Item
        slots[1].item = ref item
        copiesSaid(slots[0 until 2])
        slots[1].item = null
    }

    let last = slots[0].item     // swc-expected-error {{strict_err_ended_view}}
    return last ? last.value : 0
}

// Wrong: nothing tells that the elements change places.
internal func swapsUnsaid(values: [..] Record)
{
    let first = values[0]
    values[0] = values[1]     // swc-expected-error {{strict_err_missing_clause}}
    values[1] = first         // swc-expected-error {{strict_err_missing_clause}}
}

// Right.
internal func swapsSaid(values: [..] Record)
    where values keeps values
{
    let first = values[0]
    values[0] = values[1]
    values[1] = first
}

// Right: one text at a time.
internal func swapsTexts(values: [..] Record)
    where values keeps values
{
    let first = values[0].text
    values[0].text = values[1].text
    values[1].text = first
}
