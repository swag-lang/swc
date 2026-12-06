#global private
using Swag

func makeRepeated!{T, N: s32}(value: T)->[N] T
{
    var result: [N] T
    for i in N
    {
        result[i] = value
    }
    return result
}

const FUNC_INFO   = cast(*const Swag.TypeInfoFunc, #typeof(makeRepeated!{u16, 3}))
const COUNT_VALUE = cast(maybe *const s32, FUNC_INFO.generics[1].value)

#assert(FUNC_INFO.generics.count == 2)
#assert(FUNC_INFO.generics[0].name == "T")
#assert(FUNC_INFO.generics[0].pointedType == u16)
#assert(FUNC_INFO.generics[1].name == "N")
#assert(FUNC_INFO.generics[1].pointedType == s32)
#assert(COUNT_VALUE != null)
#assert(deref COUNT_VALUE == 3)
#assert(FUNC_INFO.returnType == #type [3] u16)

#test
{
    Swag.require(FUNC_INFO.generics.count == 2)
    Swag.require(FUNC_INFO.generics[0].pointedType == u16)
    Swag.require(FUNC_INFO.generics[1].pointedType == s32)
    Swag.require(deref COUNT_VALUE == 3)
    Swag.require(FUNC_INFO.returnType == #type [3] u16)
}
