#global private

using Core.Errors, Core.Serialization

const TaggedRecordId = "e1af1182-21f0-4201-a4c1-2867bb83df6f"
const TaggedRootId   = "12b726be-26fb-463e-a9a8-fa5e68736946"

#[Swag.Incomplete]
enum Tag: s8
{
    Empty = 0
    Text = 5
    Number = -3
    Alternate = -2
    Unsupported = 12
}

#[Serialization.TagBinTypeId(TaggedRootId)]
union Payload(Tag)
{
    case .Text: text: String
    case .Number, .Alternate: number: s32
    case .Unsupported: unsupported: struct { value: s32 }
}

#[Serialization.TagBinTypeId(TaggedRecordId)]
struct Envelope
{
    #[Serialization.TagBinFieldId(1)]
    payload: Payload = .Empty
}

struct TaggedOldTextAllocator
{
    #[Swag.Align(16)]
    storage: [128] u8
    drops:   u32
}

impl Swag.IAllocator for TaggedOldTextAllocator
{
    mtd impl alloc(request: *Swag.AllocatorRequest)
    {
        Swag.require(request.size <= .storage.count)
        request.address = ref .storage[0]
    }

    mtd impl realloc(request: *Swag.AllocatorRequest) => .alloc(request)

    mtd impl free(request: *Swag.AllocatorRequest)
    {
        Swag.require(request.address == ref .storage[0])
        .drops += 1
    }
}

func wireCase(bits: u64, payload: Value = {}, hasPayload = true)->Value
{
    var value = Value.array()
    expect value.append(Value.fromU64(bits))
    if hasPayload
    {
        expect value.append(payload)
    }

    return value
}

func document(id: string, value: Value, version = 0_u32)->Array!{u8}
{
    var record = expect Value.record(expect Guid128.parse(id), version)
    expect record.addField(1, value)
    return expect TagBin.encode(ref record)
}

#test
{
    let source = Envelope{payload: .Alternate{71}}
    let encoded = expect TagBin.encodeTyped(ref source, #typeof(Envelope))
    let record = expect TagBin.decode(encoded.toSlice())
    let field = unwrap record.findField(1)
    Swag.require(record.count() == 1 and field.count() == 2)
    let key = expect field.item(0)
    let number = expect field.item(1)
    Swag.require((expect key.asU64()) == 254 and (expect number.asS64()) == 71)

    var result: Envelope
    expect TagBin.decodeTyped(encoded.toSlice(), ref result, #typeof(Envelope))
    Swag.require(result.payload is .Alternate and result.payload.number == 71)
    Swag.require((expect TagBin.fastPlanFor(#typeof(Envelope))) == null)
}

#test
{
    const Previous = "a prior owned payload that needs a real allocation"
    var allocator: TaggedOldTextAllocator
    var oldText: String
    oldText.allocator = ref allocator
    oldText.append(Previous)
    var destination: Payload = .Text{#move oldText}

    let unknown = document(TaggedRootId, wireCase(128, hasPayload: false))
    requireError(try TagBin.decodeTyped(unknown.toSlice(), ref destination, #typeof(Payload)), SerializationError)
    let overflow = document(TaggedRootId, wireCase(253 + 256, Value.fromS64(9)))
    requireError(try TagBin.decodeTyped(overflow.toSlice(), ref destination, #typeof(Payload)), SerializationError)
    let wronglyTyped = document(TaggedRootId, wireCase(253, expect Value.fromText("not an integer")))
    requireError(try TagBin.decodeTyped(wronglyTyped.toSlice(), ref destination, #typeof(Payload)), SerializationError)
    let outOfRange = document(TaggedRootId, wireCase(253, Value.fromS64(Swag.S64.Max)))
    requireError(try TagBin.decodeTyped(outOfRange.toSlice(), ref destination, #typeof(Payload)), SerializationError)
    let missing = document(TaggedRootId, wireCase(253, hasPayload: false))
    requireError(try TagBin.decodeTyped(missing.toSlice(), ref destination, #typeof(Payload)), SerializationError)
    let unexpected = document(TaggedRootId, wireCase(0, Value.fromS64(9)))
    requireError(try TagBin.decodeTyped(unexpected.toSlice(), ref destination, #typeof(Payload)), SerializationError)
    Swag.require(destination is .Text and destination.text == Previous)
    Swag.require(allocator.drops == 0)

    let replacement: Payload = .Text{String.from("the replacement")}
    let encoded = expect TagBin.encodeTyped(ref replacement, #typeof(Payload))
    expect TagBin.decodeTyped(encoded.toSlice(), ref destination, #typeof(Payload))
    Swag.require(destination is .Text and destination.text == "the replacement")
    Swag.require(allocator.drops == 1)

    let empty: Payload = .Empty
    let emptyDocument = expect TagBin.encodeTyped(ref empty, #typeof(Payload))
    let decodedDocument = expect TagBin.decode(emptyDocument.toSlice())
    let field = unwrap decodedDocument.findField(1)
    Swag.require(field.count() == 1)
    expect TagBin.decodeTyped(emptyDocument.toSlice(), ref destination, #typeof(Payload))
    Swag.require(destination is .Empty)
}

#test
{
    let id = expect Guid128.parse(TaggedRootId)
    let source: Payload = .Text{String.from("named payload")}
    let encoded = expect TagBin.encodeNamed(ref source, #typeof(Payload), id)
    var result: Payload = .Number{11}
    expect TagBin.decodeNamed(encoded.toSlice(), ref result, #typeof(Payload), id)
    Swag.require(result is .Text and result.text == "named payload")

    let invalid = document(TaggedRootId, wireCase(5, Value.fromU64(12)), 1)
    requireError(try TagBin.decodeNamed(invalid.toSlice(), ref result, #typeof(Payload), id), SerializationError)
    Swag.require(result is .Text and result.text == "named payload")

    let unsupported: Payload = .Unsupported{value: 19}
    requireError(try TagBin.encodeTyped(ref unsupported, #typeof(Payload)), SerializationError)
    requireError(try TagBin.encodeNamed(ref unsupported, #typeof(Payload), id), SerializationError)
    requireError(try Serialization.tagBinPlanFor(#typeof(Payload)), UnsupportedFormatError)

    var stream: ConcatBuffer
    var encoder: Serialization.Encoder!{Serialization.Write.TagBin}
    requireError(try encoder.writeAll(ref stream, source), UnsupportedFormatError)

    let typed = expect TagBin.encodeTyped(ref source, #typeof(Payload))
    var decoder: Serialization.Decoder!{Serialization.Read.TagBin}
    let reader: Serialization.IDecoder = ref decoder
    expect reader.start(typed.toSlice())
    requireError(try reader.read(ref result, #typeof(Payload)), UnsupportedFormatError)
    Swag.require(result is .Text and result.text == "named payload")
}

#[Swag.ReflectPublic]
union FilteredPayload(Tag)
{
    private case .Text: text: String
    public case .Number: number: s32
}

#[Swag.Extensible]
enum WideTag: u64
{
    Empty
    Large = 0xFEDC_BA98_7654_3210
}

union WidePayload(WideTag)
{
    case .Large: number: u64
}

#test
{
    let id = expect Guid128.parse(TaggedRootId)
    let hiddenCase: FilteredPayload = .Text{String.from("not reflected")}
    requireError(try TagBin.encodeNamed(ref hiddenCase, #typeof(FilteredPayload), id), SerializationError)
    Swag.require(not (#typeof(FilteredPayload).flags & .CompleteUnionCases))

    var result: FilteredPayload = .Number{11}
    let hidden = document(TaggedRootId, wireCase(5, expect Value.fromText("not reflected")), 1)
    requireError(try TagBin.decodeNamed(hidden.toSlice(), ref result, #typeof(FilteredPayload), id), SerializationError)
    Swag.require(result is .Number and result.number == 11)
}

#test
{
    let id = expect Guid128.parse(TaggedRootId)
    let source: WidePayload = .Large{47}
    let encoded = expect TagBin.encodeNamed(ref source, #typeof(WidePayload), id)
    let record = expect TagBin.decode(encoded.toSlice())
    let field  = unwrap record.findField(1)
    let tag    = expect field.item(0)
    Swag.require((expect tag.asU64()) == 0xFEDC_BA98_7654_3210)

    var result: WidePayload = .Empty
    expect TagBin.decodeNamed(encoded.toSlice(), ref result, #typeof(WidePayload), id)
    Swag.require(result is .Large and result.number == 47)

    let unknown = document(TaggedRootId, wireCase(42, hasPayload: false), 1)
    requireError(try TagBin.decodeNamed(unknown.toSlice(), ref result, #typeof(WidePayload), id), SerializationError)
    Swag.require(result is .Large and result.number == 47)
}

#test
{
    // A forged discriminator has no selected case even if its storage type can hold it.
    var value: Payload = .Empty
    let storage = cast(*s8, ref value)
    deref storage = -128
    defer deref storage = 0
    requireError(try TagBin.encodeTyped(ref value, #typeof(Payload)), SerializationError)
}

#test
{
    let values: [1] Payload = [.Empty]
    let id = expect Guid128.parse(TaggedRootId)
    requireError(try TagBin.encodeNamed(ref values, #typeof(values), id), UnsupportedFormatError)
    let namedBytes = document(TaggedRootId, Value.array(), 1)
    var destination: [1] Payload = [.Number{23}]
    requireError(try TagBin.decodeNamed(namedBytes.toSlice(), ref destination, #typeof(destination), id), UnsupportedFormatError)
    let previous = destination[0]
    Swag.require(previous is .Number and previous.number == 23)
}

#test
{
    let id = expect Guid128.parse(TaggedRootId)
    let encoded = document(TaggedRootId, wireCase(253, Value.fromS64(13)), 1)
    var destination: Payload = .Text{String.from("unchanged")}
    var called = false
    let substitute: TagBin.NamedValueDecoder = func|ref called|(_, _, _) -> bool fail
    {
        called = true
        return false
    }

    requireError(try TagBin.decodeNamed(encoded.toSlice(), ref destination, #typeof(Payload), id, substitute), UnsupportedFormatError)
    Swag.require(not called and destination is .Text and destination.text == "unchanged")
}
