#global private
using Swag

var DropCount:     s32
var PostCopyCount: s32
var PostMoveCount: s32

var EventCount: s32
var Events:     [8] s32

struct LifecycleProbe
{
    value: s32
}

impl LifecycleProbe
{
    mtd opDrop()
    {
        DropCount += 1
    }

    mtd opPostCopy()
    {
        PostCopyCount += 1
        .value        += 10
    }

    mtd opPostMove()
    {
        PostMoveCount += 1
        .value        += 100
    }
}

struct LifecycleContainer
{
    value: LifecycleProbe
}

struct GenericLifecycleContainer!{T}
{
    value: T
}

struct GenericDirectLifecycleProbe!{T}
{
    value: T
}

impl GenericDirectLifecycleProbe
{
    mtd opDrop()
    {
        DropCount += 10
    }

    mtd opPostCopy()
    {
        PostCopyCount += 10
    }

    mtd opPostMove()
    {
        PostMoveCount += 10
    }
}

func pushEvent(value: s32)
{
    Events[EventCount] = value
    EventCount         += 1
}

struct OrderedLifecycleProbe
{
    value: s32
}

impl OrderedLifecycleProbe
{
    mtd opDrop()
    {
        pushEvent(2)
    }

    mtd opPostCopy()
    {
        pushEvent(3)
        .value += 1
    }

    mtd opPostMove()
    {
        pushEvent(4)
        .value += 10
    }
}

struct OrderedLifecycleContainer
{
    child: OrderedLifecycleProbe
    value: s32
}

impl OrderedLifecycleContainer
{
    mtd opDrop()
    {
        pushEvent(1)
    }

    mtd opPostCopy()
    {
        pushEvent(5)
        .value += 100
    }

    mtd opPostMove()
    {
        pushEvent(6)
        .value += 1000
    }
}

func resetCounts()
{
    DropCount     = 0
    PostCopyCount = 0
    PostMoveCount = 0
}

func resetEvents()
{
    EventCount = 0
}

func typeStruct(type: typeinfo)->*const Swag.TypeInfoStruct
{
    return assume cast(*const Swag.TypeInfoStruct, type)
}

func hasDropFlag(type: typeinfo)->bool        => (type.flags & Swag.TypeInfoFlags.HasDrop) ? true : false
func hasPostCopyFlag(type: typeinfo)->bool    => (type.flags & Swag.TypeInfoFlags.HasPostCopy) ? true : false
func hasPostMoveFlag(type: typeinfo)->bool    => (type.flags & Swag.TypeInfoFlags.HasPostMove) ? true : false
func hasDropPointer(type: typeinfo)->bool     => typeStruct(type).opDrop != null
func hasPostCopyPointer(type: typeinfo)->bool => typeStruct(type).opPostCopy != null
func hasPostMovePointer(type: typeinfo)->bool => typeStruct(type).opPostMove != null

func runDrop(type: typeinfo, value: *void)
{
    let info = typeStruct(type)
    let op   = unwrap info.opDrop
    op(value)
}

func runPostCopy(type: typeinfo, value: *void)
{
    let info = typeStruct(type)
    let op   = unwrap info.opPostCopy
    op(value)
}

func runPostMove(type: typeinfo, value: *void)
{
    let info = typeStruct(type)
    let op   = unwrap info.opPostMove
    op(value)
}

func typeinfoDirectDropWorks()->bool
{
    resetCounts()

    if not hasDropFlag(#typeof(LifecycleProbe)) or not hasDropPointer(#typeof(LifecycleProbe))
    {
        return false
    }

    var value = LifecycleProbe{}
    runDrop(#typeof(LifecycleProbe), ref value)
    return DropCount == 1
}

func typeinfoDirectCopyWorks()->bool
{
    resetCounts()

    if not hasPostCopyFlag(#typeof(LifecycleProbe)) or not hasPostCopyPointer(#typeof(LifecycleProbe))
    {
        return false
    }

    var value = LifecycleProbe{value: 5}
    runPostCopy(#typeof(LifecycleProbe), ref value)
    return PostCopyCount == 1 and value.value == 15
}

func typeinfoDirectMoveWorks()->bool
{
    resetCounts()

    if not hasPostMoveFlag(#typeof(LifecycleProbe)) or not hasPostMovePointer(#typeof(LifecycleProbe))
    {
        return false
    }

    var value = LifecycleProbe{value: 7}
    runPostMove(#typeof(LifecycleProbe), ref value)
    return PostMoveCount == 1 and value.value == 107
}

func typeinfoComposedLifecycleWorks()->bool
{
    resetCounts()

    let type = #typeof(LifecycleContainer)
    if not hasDropFlag(type) or not hasPostCopyFlag(type) or not hasPostMoveFlag(type)
    {
        return false
    }
    if not hasDropPointer(type) or not hasPostCopyPointer(type) or not hasPostMovePointer(type)
    {
        return false
    }

    var value = LifecycleContainer{value: LifecycleProbe{value: 4}}
    runPostCopy(type, ref value)
    if PostCopyCount != 1 or value.value.value != 14
    {
        return false
    }

    runPostMove(type, ref value)
    if PostMoveCount != 1 or value.value.value != 114
    {
        return false
    }

    runDrop(type, ref value)
    return DropCount == 1
}

func typeinfoGenericComposedLifecycleWorks()->bool
{
    resetCounts()

    let type = #typeof(GenericLifecycleContainer!{LifecycleProbe})
    Swag.assert(hasDropFlag(type))
    Swag.assert(hasPostCopyFlag(type))
    Swag.assert(hasPostMoveFlag(type))
    Swag.assert(hasDropPointer(type))
    Swag.assert(hasPostCopyPointer(type))
    Swag.assert(hasPostMovePointer(type))

    var value = GenericLifecycleContainer!{LifecycleProbe}{value: LifecycleProbe{value: 3}}
    runPostCopy(type, ref value)
    Swag.assert(PostCopyCount == 1)
    Swag.assert(value.value.value == 13)

    runPostMove(type, ref value)
    Swag.assert(PostMoveCount == 1)
    Swag.assert(value.value.value == 113)

    runDrop(type, ref value)
    Swag.assert(DropCount == 1)
    return true
}

func typeinfoGenericDirectLifecycleWorks()->bool
{
    resetCounts()

    let type = #typeof(GenericDirectLifecycleProbe!{s32})
    Swag.assert(hasDropFlag(type))
    Swag.assert(hasPostCopyFlag(type))
    Swag.assert(hasPostMoveFlag(type))
    Swag.assert(hasDropPointer(type))
    Swag.assert(hasPostCopyPointer(type))
    Swag.assert(hasPostMovePointer(type))

    var value = GenericDirectLifecycleProbe!{s32}{value: 3}
    runPostCopy(type, ref value)
    Swag.assert(PostCopyCount == 10)

    runPostMove(type, ref value)
    Swag.assert(PostMoveCount == 10)

    runDrop(type, ref value)
    Swag.assert(DropCount == 10)
    return true
}

func typeinfoOrderedDropWorks()->bool
{
    resetEvents()

    let type = #typeof(OrderedLifecycleContainer)
    if not hasDropFlag(type) or not hasDropPointer(type)
    {
        return false
    }

    var value = OrderedLifecycleContainer{}
    runDrop(type, ref value)
    return EventCount == 2 and Events[0] == 1 and Events[1] == 2
}

func typeinfoOrderedCopyWorks()->bool
{
    resetEvents()

    let type = #typeof(OrderedLifecycleContainer)
    if not hasPostCopyFlag(type) or not hasPostCopyPointer(type)
    {
        return false
    }

    var value = OrderedLifecycleContainer{child: OrderedLifecycleProbe{value: 8}, value: 11}
    runPostCopy(type, ref value)
    return EventCount == 2 and
           Events[0] == 3 and
           Events[1] == 5 and
           value.child.value == 9 and
           value.value == 111
}

func typeinfoOrderedMoveWorks()->bool
{
    resetEvents()

    let type = #typeof(OrderedLifecycleContainer)
    if not hasPostMoveFlag(type) or not hasPostMovePointer(type)
    {
        return false
    }

    var value = OrderedLifecycleContainer{child: OrderedLifecycleProbe{value: 8}, value: 11}
    runPostMove(type, ref value)
    return EventCount == 2 and
           Events[0] == 4 and
           Events[1] == 6 and
           value.child.value == 18 and
           value.value == 1011
}

#test
{
    Swag.require(typeinfoDirectDropWorks())
    Swag.require(typeinfoDirectCopyWorks())
    Swag.require(typeinfoDirectMoveWorks())
    Swag.require(typeinfoComposedLifecycleWorks())
    Swag.require(typeinfoGenericComposedLifecycleWorks())
    Swag.require(typeinfoGenericDirectLifecycleWorks())
    Swag.require(typeinfoOrderedDropWorks())
    Swag.require(typeinfoOrderedCopyWorks())
    Swag.require(typeinfoOrderedMoveWorks())
}
