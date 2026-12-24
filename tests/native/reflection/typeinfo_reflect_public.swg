#global private

using Swag

#[AttrUsage(AttributeUsage.StructVariable)]
attr Marker(id: s32)

struct Base
{
    value: u32
}

#[Swag.ReflectPublic]
struct Record
{
    private hidden: u64 = 123

    #[Marker(1)]
    using base: Base

    #[Marker(2)]
    internal state: u32

    #[Marker(3)]
    public label: string = ""
}

#[Swag.ReflectPublic]
struct Handle
{
    private next: maybe *Handle
}

struct Ordinary
{
    private hidden: u32
}

func marker(attributes: maybe [..] const Attribute)->s32
{
    for attribute in attributes where attribute.type == #typeof(Marker)
    {
        return assume cast(s32, attribute.params![0].value)
    }

    return 0
}

const RecordInfo = cast(*const TypeInfoStruct, #typeof(Record))
#assert(RecordInfo.fields.count == 2)
#assert(RecordInfo.usingFields.count == 1)

#test
{
    var record: Record
    let info   = cast(*const TypeInfoStruct, #typeof(Record))
    let fields = unwrap info.fields
    Swag.require(fields[0].name() == "base")
    Swag.require(fields[0].pointedType() == Base)
    Swag.require(fields[0].offset == 8)
    Swag.require(fields[1].name() == "label")
    Swag.require(fields[1].pointedType() == string)
    Swag.require(fields[1].offset == 16)
    Swag.require(record.hidden == 123)
    Swag.require(RecordInfo.sizeof == #sizeof(Record))
    Swag.require(marker(fields[1].attributes()) == 3)
    let parents = unwrap info.usingFields
    Swag.require(parents[0].name() == "base")
    Swag.require(marker(parents[0].attributes()) == 1)
}

#test
{
    let handle   = cast(*const TypeInfoStruct, #typeof(Handle))
    let ordinary = cast(*const TypeInfoStruct, #typeof(Ordinary))
    Swag.require(handle.fields.count == 0)
    Swag.require(ordinary.fields.count == 1)
}

var dropped: u32

struct Resource
{
    value: u32 = 7
}

impl Resource
{
    mtd opDrop() { dropped += .value }
}

#[Swag.ReflectPublic]
struct Owner
{
    private resource: Resource
}

#test
{
    let info = cast(*const TypeInfoStruct, #typeof(Owner))
    Swag.require(info.fields.count == 0)
    Swag.require(info.flags & TypeInfoFlags.HasDrop != 0)
    dropped = 0
    scope {
        var owner: Owner
        Swag.require(owner.resource.value == 7)
    }

    Swag.require(dropped == 7)
}
