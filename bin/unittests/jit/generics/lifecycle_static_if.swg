#global private

var DropCount: s32

struct Gated!{T}
{
    value: s32
}

impl Gated
{
    #static if T == s32
    {
        mtd opPostCopy()
        {
            .value += 10
        }

        mtd opPostMove()
        {
            .value += 100
        }

        mtd opDrop()
        {
            DropCount += 1
        }
    }
}

struct Holder!{T}
{
    field: Gated!{T}
}

struct MixedHolder
{
    absent:  [2] Gated!{u32}
    present: Gated!{s32}
}

#test
{
    DropCount = 0
    var source: Holder!{u32} = Holder!{u32}{Gated!{u32}{3}}
    #assert(not #defined(source.field.opPostCopy))
    let copied = source
    Swag.require(copied.field.value == 3)
    Swag.postCopy(ref source)
    Swag.require(source.field.value == 3)
    Swag.postMove(ref source)
    Swag.require(source.field.value == 3)
    Swag.drop(ref source)
    Swag.require(DropCount == 0)
}

#test
{
    DropCount = 0
    var source: Holder!{s32} = Holder!{s32}{Gated!{s32}{3}}
    #assert(#defined(source.field.opPostCopy))
    let copied = source
    Swag.require(copied.field.value == 13)
    Swag.postCopy(ref source)
    Swag.require(source.field.value == 13)
    Swag.postMove(ref source)
    Swag.require(source.field.value == 113)
    Swag.drop(ref source)
    Swag.require(DropCount == 1)
}

#test
{
    let absent:  typeinfo = #typeof(Gated!{u32})
    let present: typeinfo = #typeof(Gated!{s32})
    let flags = Swag.TypeInfoFlags.HasDrop | Swag.TypeInfoFlags.HasPostCopy | Swag.TypeInfoFlags.HasPostMove
    Swag.require((absent.flags & flags) == .Zero)
    Swag.require((present.flags & flags) == flags)
}

#test
{
    var source: MixedHolder = MixedHolder{[Gated!{u32}{1}, Gated!{u32}{2}], Gated!{s32}{3}}
    let copied = source
    Swag.require(copied.absent[0].value == 1)
    Swag.require(copied.absent[1].value == 2)
    Swag.require(copied.present.value == 13)
}
