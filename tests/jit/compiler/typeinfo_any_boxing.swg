#global private

using Swag

#test
{
    func boxArrayTypeInfoInAny()->bool
    {
        let info     = #typeof([1, 2.5])
        let box: any = info
        let unboxed  = assume cast(typeinfo, box)
        return unboxed == #type [2] const f32 and
               unboxed.kind == TypeInfoKind.Array and
               unboxed.name == "[2] const f32"
    }

    Swag.require(boxArrayTypeInfoInAny())
}
