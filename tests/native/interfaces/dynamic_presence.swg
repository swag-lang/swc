#global private

interface IMetadata
{
    mtd answer()->u32
}

struct Metadata {marker: u32}
struct Other {marker: u32}
struct Fallback {marker: u32}
#[Swag.Strict]
alias MetadataAlias = IMetadata

impl IMetadata for Metadata
{
    mtd impl answer()->u32 => 42
}

impl IMetadata for Fallback
{
    mtd impl answer()->u32 => 7
}

func metadata(type: *const Swag.TypeInfoStruct)->maybe IMetadata
{
    return Swag.makeInterface(null, type, IMetadata)
}

#test
{
    let value = metadata(#typeof(Metadata))
    let raw   = cast(*const Swag.Interface, ref value)
    Swag.require(raw.obj == null)
    Swag.require(raw.itable != null)
    let present = unwrap value
    Swag.require(present.answer() == 42)
    Swag.require(present.buffer == null)
}

#test
{
    var instance      = Metadata{marker: 17}
    let value         = cast(IMetadata, instance)
    let readonlyValue = Swag.makeInterface(cast(*const Metadata, ref instance), Metadata, IMetadata)
    let payload       = value.buffer
    let readonlyData  = readonlyValue.buffer
    #assert(#typeof(payload) == #type maybe [*] void)
    #assert(#typeof(readonlyData) == #type maybe [*] const void)
    Swag.require(unwrap payload == ref instance)
    Swag.require(unwrap readonlyData == ref instance)

    var empty: maybe IMetadata
    Swag.require(empty?.buffer == null)
}

#test
{
    let value = metadata(#typeof(Metadata))
    Swag.require(cast(bool, value))
    Swag.require(value != null)
    Swag.require(not (value == null))
    Swag.require(not (not value))
    Swag.require(value and true)
    Swag.require(false or value)
    Swag.require((value ? 7 : 9) == 7)
    var seen = false
    if value
    {
        seen = true
    }
    Swag.require(seen)
    Swag.require(value.answer() == 42)
    Swag.require((value?.answer() orelse 0) == 42)
    let fallback = Swag.makeInterface(null, Fallback, IMetadata)
    let selected = value orelse fallback
    Swag.require(selected.answer() == 42)
    Swag.require(value != metadata(#typeof(Other)))
    Swag.require(value != metadata(#typeof(Fallback)))
    Swag.require(value == metadata(#typeof(Metadata)))
}

#test
{
    let value = metadata(#typeof(Other))
    Swag.require(not cast(bool, value))
    Swag.require(value == null)
    Swag.require(not (value != null))
    Swag.require(not value)
    Swag.require(not (value and true))
    Swag.require(not (false or value))
    Swag.require((value ? 7 : 9) == 9)
    var seen = false
    if value
    {
        seen = true
    }
    Swag.require(not seen)
    Swag.require((value?.answer() orelse 0) == 0)
    let fallback = Swag.makeInterface(null, Fallback, IMetadata)
    let selected = value orelse fallback
    Swag.require(selected.answer() == 7)
}

#test
{
    const value = #run metadata(#typeof(Metadata))
    #assert(cast(bool, value))
    #assert(value != null)
    #assert((unwrap value).buffer == null)
    const missing = #run metadata(#typeof(Other))
    #assert(not cast(bool, missing))
    #assert(missing == null)
    const aliasMissing = cast(maybe MetadataAlias, missing)
    #assert(aliasMissing == null)
    #assert(not cast(bool, aliasMissing))
    const fallback = #run metadata(#typeof(Fallback))
    const selected = missing orelse fallback
    #assert(cast(bool, selected))
    Swag.require(selected!.answer() == 7)
}

#test
{
    var value = cast(maybe MetadataAlias, metadata(#typeof(Metadata)))
    Swag.require(cast(bool, value))
    Swag.require(value != null)
    Swag.require((value ? 1 : 2) == 1)

    if let present = value
    {
        Swag.require(cast(IMetadata, present).answer() == 42)
    }
    else
    {
        Swag.require(false)
    }

    let boxed     = Swag.makeAny(ref value, #typeof(value))
    let extracted = assume cast (MetadataAlias, boxed)
    Swag.require(cast(IMetadata, extracted).answer() == 42)
    Swag.require(metadata(#typeof(Metadata))!.answer() == 42)
    Swag.require((metadata(#typeof(Metadata))?.answer() orelse 0) == 42)
}
