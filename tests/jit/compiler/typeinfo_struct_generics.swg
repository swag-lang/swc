#global private
using Swag

struct GenericBuffer!{T, N: s32}
{
    values: [N] T
}

const STRUCT_INFO = cast(*const Swag.TypeInfoStruct, #typeof(GenericBuffer!{u16, 7}))
const COUNT_VALUE = cast(maybe *const s32, STRUCT_INFO.generics[1].value)

#assert(STRUCT_INFO.fromGeneric != null)
#assert(STRUCT_INFO.generics.count == 2)
#assert(STRUCT_INFO.generics[0].name == "T")
#assert(STRUCT_INFO.generics[0].pointedType == u16)
#assert(STRUCT_INFO.generics[1].name == "N")
#assert(STRUCT_INFO.generics[1].pointedType == s32)
#assert(deref COUNT_VALUE == 7)

#test
{
    Swag.require(STRUCT_INFO.fromGeneric != null)
    Swag.require(STRUCT_INFO.generics.count == 2)
    Swag.require(STRUCT_INFO.generics[0].pointedType == u16)
    Swag.require(STRUCT_INFO.generics[1].pointedType == s32)
    Swag.require(deref COUNT_VALUE == 7)
}
