#global private

interface IConstrainedDynamicValue
{
    mtd value()->s32
}

struct ConstrainedDynamicValue {}

impl IConstrainedDynamicValue for ConstrainedDynamicValue
{
    mtd value!{T}(input: T)->s32 where #sizeof(T) == 4
    {
        return cast(s32, input)
    }

    mtd value()->s32 where #sizeof(s32) == 4
    {
        let owner: typeinfo = ConstrainedDynamicValue
        Swag.assert(owner.kind == .Struct)
        return 42
    }
}

struct RejectedDynamicValue
{
    number: s32 = 42
}

impl IConstrainedDynamicValue for RejectedDynamicValue
{
    mtd value()->s32 where false
    {
        return .number
    }
}

#test
{
    var value: RejectedDynamicValue
    #assert(not (RejectedDynamicValue is IConstrainedDynamicValue))
    let boxed: any = ref value
    Swag.require(not (boxed is IConstrainedDynamicValue))
}

struct GenericConstrainedDynamicValue!{T}
{
    number: T
}

impl IConstrainedDynamicValue for GenericConstrainedDynamicValue
{
    mtd value()->s32 where #sizeof(T) == 4
    {
        return cast(s32, .number)
    }
}

#test
{
    var accepted  = GenericConstrainedDynamicValue!{s32}{42}
    let boxedAccepted: any = ref accepted
    let converted = catch cast(maybe IConstrainedDynamicValue, boxedAccepted) orelse null
    Swag.require(converted != null)
    Swag.require(converted.value() == 42)

    var rejected = GenericConstrainedDynamicValue!{s64}{42}
    #assert(not (GenericConstrainedDynamicValue!{s64} is IConstrainedDynamicValue))
    let boxedRejected: any = ref rejected
    Swag.require(not (boxedRejected is IConstrainedDynamicValue))
}

#test
{
    var value:  ConstrainedDynamicValue
    let direct: IConstrainedDynamicValue = ref value
    let boxed:  any = ref value
    let converted   = catch cast(maybe IConstrainedDynamicValue, boxed) orelse null
    Swag.require(converted != null)
    if let view = converted
    {
        Swag.require(view.value() == 42)
        Swag.require(view == direct)
    }
}
