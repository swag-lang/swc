#global #[Swag.StrictSafety]
#global public
using Core

// Generic code says which values it can end, and each instance replaces the type by what its end does.

struct Cleaner
{
    #[Swag.View]
    text: maybe *String
}

impl Cleaner
{
    mtd opDrop()
        where ends .text
    {
        .text!.clear()
    }
}

struct Slot!{T}
{
    value: T
    isSet: bool
}

impl Slot
{
    // Right.
    mtd reset()
        where ends .value
        where drops T
    {
        .value = {}
        .isSet = false
    }

    mtd resetSilently()
        where ends .value
    {
        .value = {}     // swc-expected-error {{strict_err_missing_clause}}
        .isSet = false
    }
}

func endedByTheInstance()
{
    var name = String.from("a")
    let text = name.toString()
    var slot = Slot!{Own!{Cleaner}}{Own!{Cleaner}.create(Cleaner{ref name}), true}
    slot.reset()
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

// Right: this instance ends nothing else.
func anotherInstance()
{
    var name = String.from("a")
    let text = name.toString()
    var slot = Slot!{String}{String.from("b"), true}
    slot.reset()
    slot.resetSilently()
    discard text.count
}
