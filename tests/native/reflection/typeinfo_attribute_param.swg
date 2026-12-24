#global private
using Swag

struct StoredDefaultPair
{
    left:  s16
    right: s16
}

const STORED_DEFAULT_TYPE = #typeof(StoredDefaultPair{left: 1, right: 2})

#[AttrUsage(AttributeUsage.Struct)]
attr StoredDefaultTypeAttr(t: typeinfo = STORED_DEFAULT_TYPE)

#[StoredDefaultTypeAttr]
struct ReflectedStoredDefaultType
{
    value: s32
}

const REFLECTED_STORED_DEFAULT_INFO = cast(*const TypeInfoStruct, #typeof(ReflectedStoredDefaultType))

#test
{
    Swag.require(REFLECTED_STORED_DEFAULT_INFO.attributes.count == 1)

    let attribute = REFLECTED_STORED_DEFAULT_INFO.attributes[0]
    let value     = assume cast(maybe typeinfo, attribute.params[0].value)

    Swag.require(attribute.params[0].name == "t")
    Swag.require(value == StoredDefaultPair)
}
