#global private
using Swag

struct AttributeUsingScope {}

impl AttributeUsingScope
{
    #[AttrUsage(AttributeUsage.StructVariable)]
    attr ScopedLabel(value: string)
}

#[Swag.Using(AttributeUsingScope)]
struct AttributeUsingRecord
{
    {
        #[ScopedLabel("grouped")]
        grouped = 1
    }

    #[ScopedLabel("direct")]
    direct: s32
}

const ATTRIBUTE_USING_INFO = cast(*const Swag.TypeInfoStruct, #typeof(AttributeUsingRecord))

#test
{
    Swag.require(ATTRIBUTE_USING_INFO.fields.count == 2)

    var foundGrouped = false
    var foundDirect  = false

    for field in ATTRIBUTE_USING_INFO.fields
    {
        for attribute in field.attributes()
        {
            if attribute.type != #typeof(AttributeUsingScope.ScopedLabel)
            {
                continue
            }

            Swag.require(attribute.params.count == 1)
            let params = unwrap attribute.params
            Swag.require(params[0].name == "value")

            if field.name() == "grouped"
            {
                foundGrouped = true
                Swag.require(assume cast(maybe string, params[0].value) == "grouped")
            }

            if field.name() == "direct"
            {
                foundDirect = true
                Swag.require(assume cast(maybe string, params[0].value) == "direct")
            }
        }
    }

    Swag.require(foundGrouped)
    Swag.require(foundDirect)
}
