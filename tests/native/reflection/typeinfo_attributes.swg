#global private
using Swag

attr ReflectionMarker()
attr ReflectionTypeAttr(tag: s32, label: string)
attr DefaultedAttr(priority: s32, enabled: bool = true)
attr VariadicAttr(values: s32...)

#[AttrUsage(AttributeUsage.Variable)]
attr ParamReflectionAttr(name: string)

#[AttrUsage(AttributeUsage.StructVariable)]
attr FieldReflectionAttr(weight: s32)

#[AttrUsage(AttributeUsage.Enum)]
attr EnumReflectionAttr(label: string)

#[AttrUsage(AttributeUsage.EnumValue)]
attr EnumValueReflectionAttr(weight: s32)

#[AttrUsage(AttributeUsage.Struct)]
attr StructReflectionAttr(name: string)

#[StructReflectionAttr("demo")]
struct ReflectedStruct
{
    #[FieldReflectionAttr(11)]
    value: s32
}

#[EnumReflectionAttr("state")]
enum ReflectedEnum: u8
{
    #[EnumValueReflectionAttr(1)]
    First = 1

    #[EnumValueReflectionAttr(2)]
    Second = 2
}

#[ReflectionTypeAttr(7, "hello"), ReflectionMarker, DefaultedAttr(5), VariadicAttr(3, 5, 8)]
func reflectedFunction(#[ParamReflectionAttr("payload")]
    first: s32, second: bool)
{
    discard first
    discard second
}

const REFLECTED_FUNCTION_INFO = cast(*const Swag.TypeInfoFunc, #typeof(reflectedFunction))
const REFLECTED_STRUCT_INFO   = cast(*const Swag.TypeInfoStruct, #typeof(ReflectedStruct))
const REFLECTED_ENUM_INFO     = cast(*const Swag.TypeInfoEnum, #typeof(ReflectedEnum))

#[Swag.ConstExpr]
func secondParameterType(function: *const Swag.TypeInfoFunc)->maybe *const Swag.TypeInfo
{
    return function.parameters![1].pointedType
}

#assert(#sizeof(Swag.TypeParameter) == 40)
#assert(#sizeof(Swag.TypeEnumValue) == 48)
#assert(REFLECTED_ENUM_INFO.values![1].name == "Second")
#assert(secondParameterType(REFLECTED_FUNCTION_INFO) == bool)

#test
{
    Swag.require(REFLECTED_FUNCTION_INFO.attributes.count == 4)

    var foundTyped     = false
    var foundMarker    = false
    var foundDefaulted = false
    var foundVariadic  = false

    for attribute in REFLECTED_FUNCTION_INFO.attributes
    {
        if attribute.type == #typeof(ReflectionTypeAttr)
        {
            foundTyped = true
            Swag.require(attribute.params.count == 2)
            let params = unwrap attribute.params
            Swag.require(params[0].name == "tag")
            Swag.require(assume cast(s32, params[0].value) == 7)
            Swag.require(params[1].name == "label")
            Swag.require(assume cast(maybe string, params[1].value) == "hello")
            continue
        }

        if attribute.type == #typeof(ReflectionMarker)
        {
            foundMarker = true
            Swag.require(attribute.params.count == 0)
            continue
        }

        if attribute.type == #typeof(DefaultedAttr)
        {
            foundDefaulted = true
            Swag.require(attribute.params.count == 2)
            let params = unwrap attribute.params
            Swag.require(params[0].name == "priority")
            Swag.require(assume cast (s32, params[0].value) == 5)
            Swag.require(params[1].name == "enabled")
            Swag.require(assume cast (bool, params[1].value))
            continue
        }

        if attribute.type == #typeof(VariadicAttr)
        {
            foundVariadic = true
            Swag.require(attribute.params.count == 3)
            let params = unwrap attribute.params
            Swag.require(params[0].name == "values")
            Swag.require(params[1].name == "values")
            Swag.require(params[2].name == "values")
            Swag.require(assume cast (s32, params[0].value) == 3)
            Swag.require(assume cast (s32, params[1].value) == 5)
            Swag.require(assume cast (s32, params[2].value) == 8)
        }
    }

    Swag.require(foundTyped)
    Swag.require(foundMarker)
    Swag.require(foundDefaulted)
    Swag.require(foundVariadic)
}

#test
{
    Swag.require(REFLECTED_FUNCTION_INFO.parameters.count == 2)

    var foundParamAttribute = false
    let parameters = unwrap REFLECTED_FUNCTION_INFO.parameters
    let first      = parameters[0].toValue()
    let second     = parameters[1].toValue()
    Swag.require(first.name == "first")
    Swag.require(first.pointedType == s32)
    Swag.require(first.attributes.count == parameters[0].attributes.count)
    Swag.require(second.name == "second" and
                 second.pointedType == bool and
                 second.attributes.count == parameters[1].attributes.count)
    for attribute in parameters[0].attributes
    {
        if attribute.type != #typeof(ParamReflectionAttr)
        {
            continue
        }

        foundParamAttribute = true
        Swag.require(attribute.params.count == 1)
        let params = unwrap attribute.params
        Swag.require(params[0].name == "name")
        Swag.require(assume cast(maybe string, params[0].value) == "payload")
    }

    Swag.require(foundParamAttribute)
}

#test
{
    Swag.require(REFLECTED_STRUCT_INFO.attributes.count == 1)

    let attribute = REFLECTED_STRUCT_INFO.attributes![0]
    Swag.require(attribute.type == #typeof(StructReflectionAttr))
    Swag.require(attribute.params.count == 1)
    let params = unwrap attribute.params
    Swag.require(params[0].name == "name")
    Swag.require(assume cast(maybe string, params[0].value) == "demo")

    Swag.require(REFLECTED_STRUCT_INFO.fields.count == 1)

    var foundFieldAttribute = false
    let fields = unwrap REFLECTED_STRUCT_INFO.fields
    let value  = fields[0].toValue()
    let copy   = value
    Swag.require(copy.name == fields[0].name())
    Swag.require(copy.pointedType == fields[0].pointedType())
    Swag.require(copy.offset == fields[0].offset)
    Swag.require(copy.crc == fields[0].crc)
    Swag.require(copy.attributes.count == fields[0].attributes().count)

    for fieldAttribute in copy.attributes
    {
        if fieldAttribute.type != #typeof(FieldReflectionAttr)
        {
            continue
        }

        foundFieldAttribute = true
        Swag.require(fieldAttribute.params.count == 1)
        let fieldParams = unwrap fieldAttribute.params
        Swag.require(fieldParams[0].name == "weight")
        Swag.require(assume cast(s32, fieldParams[0].value) == 11)
    }

    Swag.require(foundFieldAttribute)
}

#test
{
    Swag.require(REFLECTED_ENUM_INFO.attributes.count == 1)
    Swag.require(REFLECTED_ENUM_INFO.values.count == 2)

    let enumAttribute = REFLECTED_ENUM_INFO.attributes![0]
    Swag.require(enumAttribute.type == #typeof(EnumReflectionAttr))
    Swag.require(enumAttribute.params.count == 1)
    let enumParams = unwrap enumAttribute.params
    Swag.require(enumParams[0].name == "label")
    Swag.require(assume cast(maybe string, enumParams[0].value) == "state")

    var foundFirstValueAttribute  = false
    var foundSecondValueAttribute = false
    for enumValue in REFLECTED_ENUM_INFO.values
    {
        let reflected = enumValue.toValue(REFLECTED_ENUM_INFO)
        Swag.require(reflected.pointedType == #typeof(ReflectedEnum))
        Swag.require(reflected.name == enumValue.name and
                     reflected.value == enumValue.value and
                     reflected.crc == enumValue.crc)

        for enumValueAttribute in enumValue.attributes
        {
            if enumValueAttribute.type != #typeof(EnumValueReflectionAttr)
            {
                continue
            }

            Swag.require(enumValueAttribute.params.count == 1)
            let valueParams = unwrap enumValueAttribute.params
            Swag.require(valueParams[0].name == "weight")

            if enumValue.name == "First"
            {
                foundFirstValueAttribute = true
                Swag.require(assume cast(s32, valueParams[0].value) == 1)
                continue
            }

            if enumValue.name == "Second"
            {
                foundSecondValueAttribute = true
                Swag.require(assume cast (s32, valueParams[0].value) == 2)
            }
        }
    }

    Swag.require(foundFirstValueAttribute)
    Swag.require(foundSecondValueAttribute)
}
