#global private

#[Swag.DynCast]
struct Base
{
    value: s32 = 10
}

struct Mid
{
    using base: Base
    midValue:   s32 = 20
}

struct Derived
{
    using mid:    Mid
    derivedValue: s32 = 30
}

struct PointerWrapper
{
    using base:   *Base
    wrapperValue: s32 = 40
}

interface INode {}

impl INode for Derived {}

#[Swag.Strict]
alias DynamicCastStrictDerivedPtr = *Derived

func runRuntimeTargetCasts()->bool
{
    let baseType:    typeinfo = Base
    let midType:     typeinfo = Mid
    let derivedType: typeinfo = Derived
    let intType:     typeinfo = s32
    let stringType:  typeinfo = string

    var number  = 45
    var derived = Derived{}

    if not (derivedType is baseType) or not (derivedType is midType) or not (s32 is intType)
    {
        return false
    }
    if intType is stringType
    {
        return false
    }

    let intView = catch cast(maybe any, cast(intType, ref number)) orelse null
    if intView == null
    {
        return false
    }

    let baseView = catch cast(maybe any, cast(baseType, ref derived)) orelse null
    if baseView == null
    {
        return false
    }

    let strictDerivedPtr = cast(DynamicCastStrictDerivedPtr, ref derived)
    let strictBaseView   = catch cast(maybe any, cast(baseType, cast(*Derived, strictDerivedPtr))) orelse null
    if strictBaseView == null
    {
        return false
    }

    let intPtr        = catch cast(maybe *s32, intView) orelse null
    let basePtr       = catch cast(maybe *Base, baseView) orelse null
    let strictBasePtr = catch cast(maybe *Base, strictBaseView) orelse null
    if intPtr == null or intPtr != ref number or deref intPtr != 45
    {
        return false
    }
    let boolType: typeinfo = bool
    if ref number is boolType
    {
        return false
    }
    if basePtr != ref derived.mid.base
    {
        return false
    }
    if strictBasePtr != ref derived.mid.base
    {
        return false
    }

    return true
}

#test
{
    var derived = Derived{}

    let derivedPtr = ref derived
    let asMid      = cast(maybe *Mid, derivedPtr)
    let asBase     = cast(maybe *Base, derivedPtr)
    Swag.require((derivedPtr is Derived))
    Swag.require((derivedPtr is Mid))
    Swag.require((derivedPtr is Base))
    Swag.require(not (derivedPtr is PointerWrapper))
    Swag.require(asMid == ref derived.mid)
    Swag.require(asBase == ref derived.mid.base)

    var base        = Base{value: 77}
    var wrapper     = PointerWrapper{base: ref base}
    let wrapperPtr  = ref wrapper
    let wrappedBase = catch cast(maybe *Base, wrapperPtr) orelse null
    Swag.require((wrapperPtr is Base))
    Swag.require(wrappedBase == ref base)

    let itf: INode = derived
    let itfBase    = catch cast(maybe *Base, itf) orelse null
    Swag.require((itf is Derived))
    Swag.require((itf is Mid))
    Swag.require((itf is Base))
    Swag.require(not (itf is PointerWrapper))
    Swag.require(itf.buffer != null)
    Swag.require(itfBase != null)
    Swag.require(itfBase.value == 10)

    let dyn: any = derived
    let dynBase  = catch cast(maybe *Base, dyn) orelse null
    Swag.require((dyn is Derived))
    Swag.require((dyn is Base))
    Swag.require(not (dyn is PointerWrapper))
    Swag.require(dynBase != null)
    Swag.require(dynBase.value == 10)

    let notStruct: any = 33
    Swag.require(not (notStruct is Base))
    Swag.require(not (notStruct is Base))
}

#test
{
    Swag.require(runRuntimeTargetCasts())
}
