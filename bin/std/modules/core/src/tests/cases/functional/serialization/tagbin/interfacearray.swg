#global if #command == Swag.CompilerCommand.Test
#global private

using Swag

// Round-trip of an array of BARE (non-null) interfaces: the decode path appends
// raw slots (no implicit default exists for a non-null interface) and fully
// initializes them from the stream.

interface ITagBinArrayThing
{
    mtd value()->s32
}

#[Serialization.TypeKey("core.test.tagbin-array-thing")]
struct TagBinArrayThing
{
    v: s32
}

impl ITagBinArrayThing for TagBinArrayThing
{
    mtd impl value()->s32 => .v
}

struct TagBinArrayHolder
{
    things: Array!{ITagBinArrayThing}
}

struct TagBinUnkeyedThing
{
    v: s32
}

impl ITagBinArrayThing for TagBinUnkeyedThing
{
    mtd impl value()->s32 => .v
}

struct TagBinUnkeyedHolder
{
    thing: ITagBinArrayThing
}

#[Serialization.TypeKey("core.test.duplicate-thing")]
struct TagBinDuplicateThingA
{
    v: s32
}

impl ITagBinArrayThing for TagBinDuplicateThingA
{
    mtd impl value()->s32 => .v
}

#[Serialization.TypeKey("core.test.duplicate-thing")]
struct TagBinDuplicateThingB
{
    v: s32
}

impl ITagBinArrayThing for TagBinDuplicateThingB
{
    mtd impl value()->s32 => .v
}

struct TagBinDuplicateHolder
{
    thing: ITagBinArrayThing
}

func releaseTagBinArrayHolder(holder: *TagBinArrayHolder)
{
    for it in holder.things
    {
        Memory.delete(cast(*TagBinArrayThing, it.buffer))
    }

    holder.things.clear()
}

#test
{
    Reflection.registerType(#typeof(TagBinArrayThing))

    var holder: TagBinArrayHolder
    for i in 3
    {
        let t = Memory.new!{TagBinArrayThing}()
        t.v = cast(s32, (10 + i))
        holder.things.add(t)
    }

    defer releaseTagBinArrayHolder(ref holder)

    let schema = expect Guid128.parse("4f48263b-0c30-48f9-a554-b703fdefadc9")
    let bytes  = expect Serialization.TagBin.encodeNamed(ref holder, TagBinArrayHolder, schema)
    var loaded: TagBinArrayHolder
    expect Serialization.TagBin.decodeNamed(bytes.toSlice(), ref loaded, TagBinArrayHolder, schema)
    defer releaseTagBinArrayHolder(ref loaded)

    Swag.require(loaded.things.count == 3)
    for it, i in loaded.things
    {
        Swag.require(it.value() == cast(s32, (10 + i)))
    }
}

// A dynamic object cannot fall back to its Swag type name.
#test
{
    let thing = Memory.new!{TagBinUnkeyedThing}()
    defer Memory.delete(thing)

    Reflection.registerType(#typeof(TagBinUnkeyedThing))
    var holder = TagBinUnkeyedHolder{thing: cast(ITagBinArrayThing, deref thing)}

    var errOutcome: Swag.Error
    let schema = expect Guid128.parse("4f48263b-0c30-48f9-a554-b703fdefadc9")
    discard catch Serialization.TagBin.encodeNamed(ref holder, #typeof(holder), schema) into errOutcome
    let err = errOutcome.value()
    Swag.require(err != null)
    Swag.require(Utf8.contains(Errors.message(err), "registered type key"))
}

// A key shared by two concrete types is ambiguous and cannot reach the wire.
#test
{
    let thing = Memory.new!{TagBinDuplicateThingA}()
    defer Memory.delete(thing)

    Reflection.registerType(#typeof(TagBinDuplicateThingA))
    Reflection.registerType(#typeof(TagBinDuplicateThingB))
    var holder = TagBinDuplicateHolder{thing: cast(ITagBinArrayThing, deref thing)}

    var errOutcome: Swag.Error
    let schema = expect Guid128.parse("4f48263b-0c30-48f9-a554-b703fdefadc9")
    discard catch Serialization.TagBin.encodeNamed(ref holder, #typeof(holder), schema) into errOutcome
    let err = errOutcome.value()
    Swag.require(err != null)
    Swag.require(Utf8.contains(Errors.message(err), "does not resolve to one registered type"))
}
