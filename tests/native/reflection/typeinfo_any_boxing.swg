#global private

using Swag

struct BoxedTypeInfoPair
{
    left:  s32
    right: s32
}

#test
{
    func boxStructTypeInfoInAny()->bool
    {
        let box: any = #typeof(BoxedTypeInfoPair)
        let unboxed  = assume cast(typeinfo, box)
        return unboxed == #type BoxedTypeInfoPair and
               unboxed.kind == TypeInfoKind.Struct and
               unboxed.name == "BoxedTypeInfoPair"
    }

    Swag.require(boxStructTypeInfoInAny())
}
