#global private

#[Swag.DynCast]
struct DynamicBase
{
    value: s32 = 12
}

struct DynamicChild
{
    prefix:     u64 = 31
    using base: DynamicBase
    extra:      s32 = 45
}

struct DynamicGrandchild
{
    using child: DynamicChild
    tail:        s32 = 67
}

struct DynamicSibling
{
    using base: DynamicBase
}

struct DynamicPair
{
    using first:  DynamicChild
    using second: DynamicChild
}

struct ReadOnlyDynamicWrapper
{
    using base: *const DynamicBase
}

#test
{
    var value: DynamicBase
    var wrapper = ReadOnlyDynamicWrapper{ref value}
    Swag.require((catch cast(maybe *const DynamicBase, ref wrapper) orelse null) == ref value)
    Swag.require((catch cast(maybe *DynamicBase, ref wrapper) orelse null) == null)
    Swag.require(ref wrapper is DynamicBase)
}

func copyDynamicBase(value: DynamicBase)->DynamicBase
{
    return value
}

#test
{
    var owner: DynamicGrandchild
    let base  = ref owner.child.base
    var moved = #relocate deref base
    deref base = DynamicBase{value: 23}
    Swag.require((catch cast(maybe *DynamicGrandchild, base) orelse null) == ref owner)
    Swag.require(base.value == 23)
    Swag.require(not (ref moved is DynamicChild))
}

#[Swag.DynCast]
struct ResetDynamicBase { value: s32 = 7 }

impl ResetDynamicBase
{
    mtd opDrop() {}
}

struct ResetDynamicChild
{
    using base: ResetDynamicBase
    extra:      s32
}

#test
{
    var owner: ResetDynamicChild
    let base  = ref owner.base
    var moved = #move deref base
    Swag.require((catch cast(maybe *ResetDynamicChild, base) orelse null) == ref owner)
    Swag.require(not (ref moved is ResetDynamicChild))
}

func inspectDynamic(base: *DynamicBase)
{
    let child = catch cast(maybe *DynamicChild, base) orelse null
    Swag.assert(child != null)
    Swag.assert(child.extra == 45)
    Swag.assert(not (base is DynamicSibling))
    let assumed = assume cast (*DynamicChild, base)
    Swag.assert(assumed == child)
}

#test
{
    var value: DynamicGrandchild
    inspectDynamic(ref value)
    let base: *DynamicBase = ref value
    let grandchild         = catch cast(maybe *DynamicGrandchild, base) orelse null
    Swag.require(grandchild == ref value)
    Swag.require(grandchild!.tail == 67)
}

#test
{
    var base: DynamicBase
    Swag.require(not (ref base is DynamicChild))
    let absent: maybe *DynamicBase = null
    Swag.require(not (absent is DynamicChild))
}

#test
{
    var value: DynamicGrandchild
    var copied = value.child.base
    Swag.require(not (ref copied is DynamicChild))
    value.child.base = copied
    let base: *DynamicBase = ref value
    Swag.require((catch cast(maybe *DynamicGrandchild, base) orelse null) == ref value)
    var moved = #move value
    let movedBase: *DynamicBase = ref moved
    Swag.require((catch cast(maybe *DynamicGrandchild, movedBase) orelse null) == ref moved)
}

func inspectPresentDynamic(base: maybe *DynamicBase)->bool
{
    while base
    {
        let child = catch cast(maybe *DynamicChild, base) orelse null
        if child and child.extra == 45
        {
            return true
        }
        return false
    }
    return false
}

#test
{
    var child: DynamicChild
    var base:  DynamicBase
    Swag.require(inspectPresentDynamic(ref child))
    Swag.require(not inspectPresentDynamic(ref base))
    Swag.require(not inspectPresentDynamic(null))
}

#test
{
    var value: DynamicGrandchild
    var copied = copyDynamicBase(value.child.base)
    Swag.require(not (ref copied is DynamicChild))
    Swag.require(copied.value == 12)
    var values: [3] DynamicGrandchild
    var copies = values
    copies = values
    for ref item in copies
    {
        let base: *DynamicBase = item
        Swag.require((catch cast(maybe *DynamicGrandchild, base) orelse null) == item)
    }
}

#test
{
    var pair:   DynamicPair
    let first:  *DynamicBase = ref pair.first
    let second: *DynamicBase = ref pair.second
    Swag.require((catch cast(maybe *DynamicChild, first) orelse null) == ref pair.first)
    Swag.require((catch cast(maybe *DynamicChild, second) orelse null) == ref pair.second)
    Swag.require(assume cast (*DynamicChild, second) == ref pair.second)
    Swag.require(assume cast (*DynamicPair, second) == ref pair)
    Swag.require(cast(maybe *DynamicBase, second) == second)
}
