#global #[Swag.StrictSafety]
#global private
using Core

// Right: only what a parameter shows for a time needs a clause, and not a type, an allocator or the content of an owner.

struct Handle
{
    #[Swag.Owns]
    data: maybe *void
}

impl Handle
{
    mtd opDrop()
    {
        .data = null
    }
}

public func named(type: *const Swag.TypeInfoStruct, name: string)->string => type.name.count ? name : ""

public func made(name: string, allocator: maybe Swag.IAllocator = null)->string
{
    discard allocator
    return name
}

public func open(name: string, options: [..] const string)->Handle
{
    discard name
    discard options
    return {}
}

public func twoOfThem(name, other: string)->string     // swc-expected-error {{strict_err_wrong_result}}
{
    return name.count ? name : other
}

func readAfter()
{
    var name = String.from("a")
    let text = made(name.toString())
    name.clear()
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

public func nameOf(type: *const Swag.TypeInfoStruct)->string => unwrap type.name

public func nameOfTwo(type: *const Swag.TypeInfoStruct, other: string)->string
    where result from other
{
    return other.count ? other : unwrap type.name
}

struct Named
{
    #[Swag.View]
    name: string
}

public func keepsTheName(named: *Named, type: *const Swag.TypeInfoStruct)
{
    named.name = unwrap type.name
}

public func endsAnother(all: *Array!{String}, type: *const Swag.TypeInfoStruct)->u64
    where ends any String
    where ends all
{
    let name = unwrap type.name
    all.clear()
    return name.count
}
