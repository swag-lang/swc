#global private
using Swag

attr VariadicTypeInfoParamAttr(value: typeinfo...)

struct VariadicTypeInfoParamPayload
{
    value: s32
}

#[VariadicTypeInfoParamAttr(VariadicTypeInfoParamPayload)]
struct VariadicTypeInfoParamReflected
{
    value: s32
}

const VARIADIC_TYPE_INFO_PARAM_INFO = cast(*const TypeInfoStruct, #typeof(VariadicTypeInfoParamReflected))

#test
{
    Swag.require(VARIADIC_TYPE_INFO_PARAM_INFO.attributes.count == 1)

    let attribute = VARIADIC_TYPE_INFO_PARAM_INFO.attributes[0]
    let value     = assume cast(maybe typeinfo, attribute.params[0].value)

    Swag.require(attribute.type == #typeof(VariadicTypeInfoParamAttr))
    Swag.require(attribute.params[0].name == "value")
    Swag.require(value == VariadicTypeInfoParamPayload)
}
