#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core.Errors

// Matches tools/tagbin-reference/golden_vectors.json exactly.
#[Serialization.TagBinTypeId("00010203-0405-0607-0809-0a0b0c0d0e0f")]
#[Serialization.Version(1)]
struct TagBinPythonGolden
{
    #[Serialization.TagBinFieldId(1)]
    count: u64

    #[Serialization.TagBinFieldId(2)]
    text: String
}

enum TagBinPackedMode: u8
{
    Off
    Fast
    Exact
}

#[Serialization.TagBinTypeId("10010203-0405-0607-0809-0a0b0c0d0e0f")]
#[Serialization.Version(1)]
struct TagBinPackedDirect
{
    #[Serialization.TagBinFieldId(1)]
    signed: [3]s32

    #[Serialization.TagBinFieldId(2)]
    modes: [3]TagBinPackedMode

    #[Serialization.TagBinFieldId(3)]
    values: Array!{s32}

    #[Serialization.TagBinFieldId(4)]
    words: Array!{String}

    #[Serialization.TagBinFieldId(5)]
    runes: [2]rune

    #[Serialization.TagBinFieldId(6)]
    bytes: [4]u8
}

#[Serialization.TagBinTypeId("20010203-0405-0607-0809-0a0b0c0d0e0f")]
#[Serialization.Version(1)]
struct TagBinPackedEnumOnly
{
    #[Serialization.TagBinFieldId(1)]
    modes: [3]TagBinPackedMode
}

#[Serialization.TagBinTypeId("30010203-0405-0607-0809-0a0b0c0d0e0f")]
#[Serialization.Version(1)]
struct TagBinBulkScores
{
    #[Serialization.TagBinFieldId(1)]
    scores: Array!{s32}
}

#[Serialization.TagBinTypeId("31010203-0405-0607-0809-0a0b0c0d0e0f")]
#[Serialization.Version(1)]
struct TagBinCustomSerialize
{
    #[Serialization.TagBinFieldId(1)]
    value: s32
}

impl Serialization.ISerialize for TagBinCustomSerialize
{
    mtd impl read(_: Serialization.IDecoder)->bool fail                                             => false
    mtd impl write(_: Serialization.IEncoder)->bool fail                                            => false
    mtd impl readElement(_: TypeValue, _: maybe *void, _: Serialization.IDecoder)->bool fail        => false
    mtd impl writeElement(_: TypeValue, _: maybe *const void, _: Serialization.IEncoder)->bool fail => false
    mtd impl postRead(_: maybe *void, _: Serialization.IDecoder) fail {}
}

#[Serialization.TagBinTypeId("32010203-0405-0607-0809-0a0b0c0d0e0f")]
#[Serialization.Version(1)]
struct TagBinCustomSerializeParent
{
    #[Serialization.TagBinFieldId(1)]
    child: TagBinCustomSerialize
}

#[Serialization.TagBinTypeId("42010203-0405-0607-0809-0a0b0c0d0e0f")]
#[Serialization.Version(1)]
struct TagBinNestedInner
{
    #[Serialization.TagBinFieldId(1)]
    count: u64

    #[Serialization.TagBinFieldId(2)]
    label: String
}

#[Serialization.TagBinTypeId("41010203-0405-0607-0809-0a0b0c0d0e0f")]
#[Serialization.Version(1)]
struct TagBinNestedMiddle
{
    #[Serialization.TagBinFieldId(1)]
    inner: TagBinNestedInner

    #[Serialization.TagBinFieldId(2)]
    text: String
}

#[Serialization.TagBinTypeId("40010203-0405-0607-0809-0a0b0c0d0e0f")]
#[Serialization.Version(1)]
struct TagBinNestedGolden
{
    #[Serialization.TagBinFieldId(1)]
    middle: TagBinNestedMiddle

    #[Serialization.TagBinFieldId(2)]
    scores: Array!{s32}
}

#[Serialization.TagBinTypeId("51010203-0405-0607-0809-0a0b0c0d0e0f")]
#[Serialization.Version(1)]
struct TagBinManyFieldsRow
{
    #[Serialization.TagBinFieldId(1)]
    id: s64

    #[Serialization.TagBinFieldId(2)]
    name: String

    #[Serialization.TagBinFieldId(3)]
    active: bool

    #[Serialization.TagBinFieldId(4)]
    scores: Array!{s32}

    #[Serialization.TagBinFieldId(5)]
    payload: Array!{u8}
}

#[Serialization.TagBinTypeId("50010203-0405-0607-0809-0a0b0c0d0e0f")]
#[Serialization.Version(1)]
struct TagBinManyFieldsRoot
{
    #[Serialization.TagBinFieldId(1)]
    rows: Array!{TagBinManyFieldsRow}
}

#[Serialization.TagBinTypeId("52010203-0405-0607-0809-0a0b0c0d0e0f")]
#[Serialization.Version(1)]
struct TagBinCursorOrder
{
    // Deliberately declare fields out of stable-ID order: the wire ranges and cached
    // reader plan are sorted by ID, while source layout is not.
    #[Serialization.TagBinFieldId(30)]
    high: s32

    #[Serialization.TagBinFieldId(10)]
    low: s32

    #[Serialization.TagBinFieldId(20)]
    middle: s32
}

#[Serialization.TagBinTypeId("53010203-0405-0607-0809-0a0b0c0d0e0f")]
#[Serialization.Version(1)]
struct TagBinScalarVarintBounds
{
    #[Serialization.TagBinFieldId(1)]
    signedOneByteLow: s64

    #[Serialization.TagBinFieldId(2)]
    signedOneByteHigh: s64

    #[Serialization.TagBinFieldId(3)]
    signedTwoByteLow: s64

    #[Serialization.TagBinFieldId(4)]
    signedTwoByteHigh: s64

    #[Serialization.TagBinFieldId(5)]
    unsignedOneByteHigh: u64

    #[Serialization.TagBinFieldId(6)]
    unsignedTwoByteLow: u64

    #[Serialization.TagBinFieldId(7)]
    unsignedTwoByteHigh: u64

    #[Serialization.TagBinFieldId(8)]
    unsignedThreeByteLow: u64
}

#[Serialization.TagBinTypeId("54010203-0405-0607-0809-0a0b0c0d0e0f")]
#[Serialization.Version(1)]
struct TagBinVarintFramingBounds
{
    #[Serialization.TagBinFieldId(127)]
    valueLengthOneByte: Array!{u8}

    #[Serialization.TagBinFieldId(128)]
    valueLengthTwoBytes: Array!{u8}
}

func updateTagBinDocumentLengthAndChecksum(document: *Array!{u8})
{
    var stream = ByteStream.openWrite(document)
    stream.setPosition(36)
    stream.writeLittleEndian((deref document).count - Serialization.TagBin.HeaderSize)
    stream.writeLittleEndian(Hash.crc32c((deref document).toSlice()[Serialization.TagBin.HeaderSize to]))
}

#test
{
    let source = TagBinCursorOrder{high: 300, low: -10, middle: 20}
    let bytes  = expect Serialization.TagBin.encodeTyped(ref source, #typeof(TagBinCursorOrder))
    var decoded: TagBinCursorOrder
    expect Serialization.TagBin.decodeTyped(bytes.toSlice(), ref decoded, #typeof(TagBinCursorOrder))
    Swag.require(decoded.high == source.high and
                 decoded.low == source.low and
                 decoded.middle == source.middle,
                 "direct field cursor must follow sorted IDs despite declaration order")
}

#test
{
    let source = TagBinScalarVarintBounds{
        signedOneByteLow: -64, signedOneByteHigh: 63,
        signedTwoByteLow: 64, signedTwoByteHigh: -8192,
        unsignedOneByteHigh: 127, unsignedTwoByteLow: 128,
        unsignedTwoByteHigh: 0x3FFF, unsignedThreeByteLow: 0x4000}
    let bytes = expect Serialization.TagBin.encodeTyped(ref source,
                                                        #typeof(TagBinScalarVarintBounds))
    var decoded: TagBinScalarVarintBounds
    expect Serialization.TagBin.decodeTyped(bytes.toSlice(), ref decoded, #typeof(TagBinScalarVarintBounds))
    Swag.require(decoded.signedOneByteLow == source.signedOneByteLow and
                 decoded.signedOneByteHigh == source.signedOneByteHigh and
                 decoded.signedTwoByteLow == source.signedTwoByteLow and
                 decoded.signedTwoByteHigh == source.signedTwoByteHigh and
                 decoded.unsignedOneByteHigh == source.unsignedOneByteHigh and
                 decoded.unsignedTwoByteLow == source.unsignedTwoByteLow and
                 decoded.unsignedTwoByteHigh == source.unsignedTwoByteHigh and
                 decoded.unsignedThreeByteLow == source.unsignedThreeByteLow,
                 "scalar varint fast paths must round trip across width boundaries")
}

#test
{
    var oneBytePayload: Array!{u8}
    var twoBytePayload: Array!{u8}
    oneBytePayload.resize(125)
    twoBytePayload.resize(126)
    let source = TagBinVarintFramingBounds{
        valueLengthOneByte: oneBytePayload,
        valueLengthTwoBytes: twoBytePayload}

    let bytes = expect Serialization.TagBin.encodeTyped(ref source,
                                                        #typeof(TagBinVarintFramingBounds))
    let bodyStart = Serialization.TagBin.HeaderSize
    Swag.require(bytes[bodyStart] == 2, "varint framing fixture must contain two fields")

    // The first value occupies exactly 127 bytes (kind + count + payload), while the
    // second occupies 128. Their IDs and value lengths also cross the one-byte boundary.
    let firstField = bodyStart + 1
    Swag.require(bytes[firstField] == 127 and bytes[firstField + 1] == 127,
                 "127-byte field ID and value length must use one-byte varints")
    let secondField = firstField + 1 + 1 + 127
    Swag.require(bytes[secondField] == 0x80 and
                 bytes[secondField + 1] == 1 and
                 bytes[secondField + 2] == 0x80 and
                 bytes[secondField + 3] == 1,
                 "128-byte field ID and value length must use canonical two-byte varints")

    var decoded: TagBinVarintFramingBounds
    expect Serialization.TagBin.decodeTyped(bytes.toSlice(), ref decoded, #typeof(TagBinVarintFramingBounds))
    Swag.require(Slice.equals(decoded.valueLengthOneByte.toSlice(), oneBytePayload.toSlice()) and
                 Slice.equals(decoded.valueLengthTwoBytes.toSlice(), twoBytePayload.toSlice()),
                 "one- and two-byte varint framing must round trip")
}

#test
{
    // Keep the document checksum valid while exercising the typed backend's bounded
    // general-varint checks at a two-byte field ID.
    var oneBytePayload: Array!{u8}
    var twoBytePayload: Array!{u8}
    oneBytePayload.resize(125)
    twoBytePayload.resize(126)
    let source = TagBinVarintFramingBounds{
        valueLengthOneByte: oneBytePayload,
        valueLengthTwoBytes: twoBytePayload}
    let bytes = expect Serialization.TagBin.encodeTyped(ref source,
                                                        #typeof(TagBinVarintFramingBounds))
    let secondField = Serialization.TagBin.HeaderSize + 1 + 1 + 1 + 127

    var noncanonical = bytes
    noncanonical[secondField + 1] = 0
    updateTagBinDocumentLengthAndChecksum(ref noncanonical)
    var noncanonicalDecoder: Serialization.Decoder!{Serialization.Read.TagBin}
    var noncanonicalError:   Swag.Error
    discard catch noncanonicalDecoder.readAll!{TagBinVarintFramingBounds}(noncanonical.toSlice()) into noncanonicalError
    Swag.require(noncanonicalError.value() is Errors.SerializationError and
                 Errors.message(noncanonicalError.value()) == "TagBin contains a noncanonical varint")

    var truncated = bytes
    truncated.count = secondField + 1
    updateTagBinDocumentLengthAndChecksum(ref truncated)
    var truncatedDecoder: Serialization.Decoder!{Serialization.Read.TagBin}
    var truncatedError:   Swag.Error
    discard catch truncatedDecoder.readAll!{TagBinVarintFramingBounds}(truncated.toSlice()) into truncatedError
    Swag.require(truncatedError.value() is Errors.SerializationError and
                 Errors.message(truncatedError.value()) == "TagBin varint is truncated")

    var overflow = bytes
    overflow[secondField] = 0x80
    for 8
    {
        overflow.insertAt(secondField + 1, 0x80)
    }

    overflow[secondField + 9] = 0x02
    updateTagBinDocumentLengthAndChecksum(ref overflow)
    var overflowDecoder: Serialization.Decoder!{Serialization.Read.TagBin}
    var overflowError:   Swag.Error
    discard catch overflowDecoder.readAll!{TagBinVarintFramingBounds}(overflow.toSlice()) into overflowError
    Swag.require(overflowError.value() is Errors.SerializationError and
                 Errors.message(overflowError.value()) == "TagBin varint exceeds u64")
}

#test
{
    // Python reference vector for a record nested two levels deep, with a packed s32
    // field crossing multiple nested length prefixes.
    const Expected = [
        0x53_u8, 0x57, 0x41, 0x47, 0x54, 0x42, 0x32, 0x00, 0x02, 0x00, 0x00, 0x00,
        0x00, 0x00, 0x00, 0x00, 0x40, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07,
        0x08, 0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x0E, 0x0F, 0x01, 0x00, 0x00, 0x00,
        0x55, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x11, 0xED, 0xE3, 0x22,
        0x02, 0x01, 0x40, 0x0B, 0x3E, 0x41, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06,
        0x07, 0x08, 0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x0E, 0x0F, 0x01, 0x02, 0x01,
        0x24, 0x0B, 0x22, 0x42, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08,
        0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x0E, 0x0F, 0x01, 0x02, 0x01, 0x04, 0x04,
        0x02, 0xAC, 0x02, 0x02, 0x08, 0x07, 0x06, 0x6E, 0x65, 0x73, 0x74, 0x65,
        0x64, 0x02, 0x04, 0x07, 0x02, 0x6F, 0x6B, 0x02, 0x10, 0x0E, 0x0E, 0x01,
        0x04, 0xFF, 0xFF, 0xFF, 0xFF, 0x0F, 0x01, 0x00, 0xFE, 0xFF, 0xFF, 0xFF,
        0x0F]
    var scores: Array!{s32}
    scores.add([-2147483648_s32, -1, 0, 2147483647])
    let source = TagBinNestedGolden{
        middle: TagBinNestedMiddle{
            inner: TagBinNestedInner{count: 300, label: String.from("nested")},
            text: String.from("ok")},
        scores: scores}

    let typed      = expect Serialization.TagBin.encodeTyped(ref source, #typeof(TagBinNestedGolden))
    let typedBytes = typed.toSlice()
    if not Slice.equals(typedBytes, Expected)
    {
        var firstDifference = 0_u64
        while firstDifference < Math.min(typedBytes.count, Expected.count) and
              typedBytes[firstDifference] == Expected[firstDifference]
        {
            firstDifference += 1
        }

        var message: StrConv.StringBuilder
        message.appendFormat("nested golden mismatch at % (actual size %, expected size %)",
                             firstDifference,
                             typedBytes.count,
                             Expected.count)
        if firstDifference < typedBytes.count and firstDifference < Expected.count
        {
            message.appendFormat(": actual %, expected %", typedBytes[firstDifference], Expected[firstDifference])
        }

        var bodyDifference = 48_u64
        while bodyDifference < Math.min(typedBytes.count, Expected.count) and
              typedBytes[bodyDifference] == Expected[bodyDifference]
        {
            bodyDifference += 1
        }

        message.appendFormat("; body offset %", bodyDifference)
        if bodyDifference < typedBytes.count and bodyDifference < Expected.count
        {
            message.appendFormat(": actual %, expected %", typedBytes[bodyDifference], Expected[bodyDifference])
        }

        Swag.require(false, message.toString())
    }

    var buffer:  ConcatBuffer
    var encoder: Serialization.Encoder!{Serialization.Write.TagBin}
    expect encoder.writeAll(ref buffer, source)
    Swag.require(Slice.equals(unwrap buffer.toSlice(), Expected),
                 "nested direct lengths must match the Python golden vector")
}

#test
{
    // The static benchmark fixture has 500 nested rows and 2,500 fields. Keep this
    // regression so field and record backpatching stays canonical at workload scale.
    var rows: Array!{TagBinManyFieldsRow}
    for index in 500
    {
        var scores: Array!{s32}
        scores.add([cast(s32, index), -cast(s32, index), 0, 2147483647])
        var payload: Array!{u8}
        payload.add([cast(u8, index % 256), 0x7F, 0x80, 0xFF])
        var row = TagBinManyFieldsRow{
            id: cast(s64, index), name: String.from("row"), active: index % 2 == 0,
            scores: scores, payload: payload}
        rows.add(#move row)
    }

    let source = TagBinManyFieldsRoot{rows: rows}
    let typed  = expect Serialization.TagBin.encodeTyped(ref source, #typeof(TagBinManyFieldsRoot))
    var buffer:  ConcatBuffer
    var encoder: Serialization.Encoder!{Serialization.Write.TagBin}
    expect encoder.writeAll(ref buffer, source)
    let direct = unwrap buffer.toSlice()
    Swag.require(Slice.equals(direct, typed.toSlice()),
                 "500-row typed and direct documents must have identical canonical bytes")

    let generic      = expect Serialization.TagBin.decode(direct)
    let genericAgain = expect Serialization.TagBin.encode(ref generic)
    Swag.require(Slice.equals(genericAgain.toSlice(), direct),
                 "500-row root and nested lengths must survive generic decode/re-encode")
}

#test
{
    const Expected = [
        0x53_u8, 0x57, 0x41, 0x47, 0x54, 0x42, 0x32, 0x00,
        0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07,
        0x08, 0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x0E, 0x0F,
        0x01, 0x00, 0x00, 0x00, 0x0D, 0x00, 0x00, 0x00,
        0x00, 0x00, 0x00, 0x00, 0x60, 0xEA, 0x16, 0x97,
        0x02, 0x01, 0x04, 0x04, 0x02, 0xAC, 0x02, 0x02,
        0x04, 0x07, 0x02, 0x68, 0x69]

    let source  = TagBinPythonGolden{count: 300, text: String.from("hi")}
    let encoded = expect Serialization.TagBin.encodeTyped(ref source, #typeof(TagBinPythonGolden))
    Swag.require(Slice.equals(encoded.toSlice(), Expected))

    var directBuffer:  ConcatBuffer
    var directEncoder: Serialization.Encoder!{Serialization.Write.TagBin}
    expect directEncoder.writeAll(ref directBuffer, source)
    directBuffer.makeLinear()
    let directBytes = unwrap directBuffer.toSlice()
    Swag.require(Slice.equals(directBytes, Expected))

    var decoded: TagBinPythonGolden
    expect Serialization.TagBin.decodeTyped(Expected, ref decoded, #typeof(TagBinPythonGolden))
    Swag.require(decoded.count == 300 and decoded.text == "hi")
    let reencoded = expect Serialization.TagBin.encodeTyped(ref decoded, #typeof(TagBinPythonGolden))
    Swag.require(Slice.equals(reencoded.toSlice(), Expected))

    var directDecoded: Serialization.Decoder!{Serialization.Read.TagBin}
    let directValue = expect directDecoded.readAll!{TagBinPythonGolden}(Expected)
    defer Memory.delete(directValue)
    Swag.require(directValue.count == 300 and directValue.text == "hi")
}

#test
{
    // Shared Python golden: every Value kind can be a map key and canonical wire ordering agrees.
    const Expected = [
        0x53_u8, 0x57, 0x41, 0x47, 0x54, 0x42, 0x32, 0x00, 0x02, 0x00, 0x00, 0x00,
        0x00, 0x00, 0x00, 0x00, 0x00, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07,
        0x08, 0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x0E, 0x0F, 0x01, 0x00, 0x00, 0x00,
        0xBE, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xAA, 0x1D, 0x0A, 0x13,
        0x01, 0x01, 0xBA, 0x01, 0x0A, 0xB7, 0x01, 0x0E, 0x00, 0x00, 0x03, 0x01,
        0x00, 0x01, 0x00, 0x03, 0x01, 0x02, 0x02, 0x00, 0x03, 0x01, 0x04, 0x03,
        0x01, 0x11, 0x03, 0x01, 0x06, 0x04, 0x01, 0x09, 0x03, 0x01, 0x08, 0x05,
        0x04, 0x00, 0x00, 0xA0, 0x3F, 0x03, 0x01, 0x0A, 0x06, 0x08, 0x00, 0x00,
        0x00, 0x00, 0x00, 0x00, 0x04, 0xC0, 0x03, 0x01, 0x0C, 0x07, 0x08, 0x74,
        0x65, 0x78, 0x74, 0x20, 0x6B, 0x65, 0x79, 0x03, 0x01, 0x0E, 0x08, 0x02,
        0x00, 0xFE, 0x03, 0x01, 0x10, 0x09, 0x0F, 0x02, 0x03, 0x01, 0x02, 0x07,
        0x09, 0x61, 0x72, 0x72, 0x61, 0x79, 0x20, 0x6B, 0x65, 0x79, 0x03, 0x01,
        0x12, 0x0A, 0x01, 0x00, 0x03, 0x01, 0x14, 0x0B, 0x20, 0x10, 0x21, 0x32,
        0x43, 0x54, 0x65, 0x76, 0x87, 0x98, 0xA9, 0xBA, 0xCB, 0xDC, 0xED, 0xFE,
        0x0F, 0x02, 0x01, 0x01, 0x0C, 0x07, 0x0A, 0x72, 0x65, 0x63, 0x6F, 0x72,
        0x64, 0x20, 0x6B, 0x65, 0x79, 0x03, 0x01, 0x16, 0x0C, 0x1E, 0xFF, 0xEE,
        0xDD, 0xCC, 0xBB, 0xAA, 0x99, 0x88, 0x77, 0x66, 0x55, 0x44, 0x33, 0x22,
        0x11, 0x00, 0x03, 0x65, 0x78, 0x74, 0x65, 0x6E, 0x73, 0x69, 0x6F, 0x6E,
        0x20, 0x6B, 0x65, 0x79, 0x03, 0x01, 0x18, 0xC8, 0x0A, 0x6F, 0x70, 0x61,
        0x71, 0x75, 0x65, 0x20, 0x6B, 0x65, 0x79, 0x03, 0x01, 0x1A]

    let rootTypeId = expect Guid128.parse("00010203-0405-0607-0809-0a0b0c0d0e0f")
    let keyTypeId  = expect Guid128.parse("10213243-5465-7687-98a9-bacbdcedfe0f")
    let extTypeId  = expect Guid128.parse("ffeeddcc-bbaa-9988-7766-554433221100")
    var arrayKey   = Serialization.Value.array()
    expect arrayKey.append(Serialization.Value.fromS64(1))
    expect arrayKey.append(expect Serialization.Value.fromText("array key"))
    var recordKey = expect Serialization.Value.record(keyTypeId, 2)
    expect recordKey.addField(1, expect Serialization.Value.fromText("record key"))

    var map = Serialization.Value.map()
    expect map.addEntry(Serialization.Value.nullValue(), Serialization.Value.fromS64(0))
    expect map.addEntry(Serialization.Value.fromBool(false), Serialization.Value.fromS64(1))
    expect map.addEntry(Serialization.Value.fromBool(true), Serialization.Value.fromS64(2))
    expect map.addEntry(Serialization.Value.fromS64(-9), Serialization.Value.fromS64(3))
    expect map.addEntry(Serialization.Value.fromU64(9), Serialization.Value.fromS64(4))
    expect map.addEntry(Serialization.Value.fromF32(1.25), Serialization.Value.fromS64(5))
    expect map.addEntry(Serialization.Value.fromF64(-2.5), Serialization.Value.fromS64(6))
    expect map.addEntry(expect Serialization.Value.fromText("text key"), Serialization.Value.fromS64(7))
    expect map.addEntry(Serialization.Value.fromBytes([0_u8, 0xFE]), Serialization.Value.fromS64(8))
    expect map.addEntry(arrayKey, Serialization.Value.fromS64(9))
    expect map.addEntry(Serialization.Value.map(), Serialization.Value.fromS64(10))
    expect map.addEntry(recordKey, Serialization.Value.fromS64(11))
    expect map.addEntry(expect Serialization.Value.extension(extTypeId, 3, "extension key"),
                        Serialization.Value.fromS64(12))
    expect map.addEntry(expect Serialization.Value.opaque(200, "opaque key"), Serialization.Value.fromS64(13))

    var root = expect Serialization.Value.record(rootTypeId, 1)
    expect root.addField(1, map)
    let encoded = expect Serialization.TagBin.encode(ref root)
    Swag.require(Slice.equals(encoded.toSlice(), Expected))

    let decoded = expect Serialization.TagBin.decode(Expected)
    let relayed = expect Serialization.TagBin.encode(ref decoded)
    Swag.require(Slice.equals(relayed.toSlice(), Expected))
}

#test
{
    // Shared Python golden: float map keys preserve signed zero and NaN payload bits.
    const Expected = [
        0x53_u8, 0x57, 0x41, 0x47, 0x54, 0x42, 0x32, 0x00, 0x02, 0x00, 0x00, 0x00,
        0x00, 0x00, 0x00, 0x00, 0x00, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07,
        0x08, 0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x0E, 0x0F, 0x01, 0x00, 0x00, 0x00,
        0x5E, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x1B, 0x75, 0x82, 0xB5,
        0x01, 0x01, 0x5B, 0x0A, 0x59, 0x08, 0x05, 0x04, 0x00, 0x00, 0x00, 0x00,
        0x03, 0x01, 0x00, 0x05, 0x04, 0x00, 0x00, 0x00, 0x80, 0x03, 0x01, 0x02,
        0x05, 0x04, 0xEF, 0xBE, 0xC0, 0x7F, 0x03, 0x01, 0x04, 0x05, 0x04, 0xFE,
        0xCA, 0xC0, 0x7F, 0x03, 0x01, 0x06, 0x06, 0x08, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x00, 0x00, 0x00, 0x03, 0x01, 0x08, 0x06, 0x08, 0x00, 0x00, 0x00,
        0x00, 0x00, 0x00, 0x00, 0x80, 0x03, 0x01, 0x0A, 0x06, 0x08, 0xEF, 0xBE,
        0x00, 0x00, 0x00, 0x00, 0xF8, 0x7F, 0x03, 0x01, 0x0C, 0x06, 0x08, 0xFE,
        0xCA, 0x00, 0x00, 0x00, 0x00, 0xF8, 0x7F, 0x03, 0x01, 0x0E]

    let rootTypeId = expect Guid128.parse("00010203-0405-0607-0809-0a0b0c0d0e0f")
    var map        = Serialization.Value.map()
    expect map.addEntry(Serialization.Value.fromF32(cast #bit (f32, 0x00000000_u32)), Serialization.Value.fromS64(0))
    expect map.addEntry(Serialization.Value.fromF32(cast #bit (f32, 0x80000000_u32)), Serialization.Value.fromS64(1))
    expect map.addEntry(Serialization.Value.fromF32(cast #bit (f32, 0x7FC0BEEF_u32)), Serialization.Value.fromS64(2))
    expect map.addEntry(Serialization.Value.fromF32(cast #bit (f32, 0x7FC0CAFE_u32)), Serialization.Value.fromS64(3))
    expect map.addEntry(Serialization.Value.fromF64(cast #bit (f64, 0x0000000000000000_u64)), Serialization.Value.fromS64(4))
    expect map.addEntry(Serialization.Value.fromF64(cast #bit (f64, 0x8000000000000000_u64)), Serialization.Value.fromS64(5))
    expect map.addEntry(Serialization.Value.fromF64(cast #bit (f64, 0x7FF800000000BEEF_u64)), Serialization.Value.fromS64(6))
    expect map.addEntry(Serialization.Value.fromF64(cast #bit (f64, 0x7FF800000000CAFE_u64)), Serialization.Value.fromS64(7))

    var root = expect Serialization.Value.record(rootTypeId, 1)
    expect root.addField(1, map)
    let encoded = expect Serialization.TagBin.encode(ref root)
    Swag.require(Slice.equals(encoded.toSlice(), Expected))

    let decoded = expect Serialization.TagBin.decode(Expected)
    let relayed = expect Serialization.TagBin.encode(ref decoded)
    Swag.require(Slice.equals(relayed.toSlice(), Expected))
}

#test
{
    var values: Array!{s32}
    values.add([-7_s32, 0, 130])
    var words: Array!{String}
    words.add([String.from("one"), String.from("two"), String.from("café")])
    let source = TagBinPackedDirect{
        signed: [-2147483648_s32, -1, 2147483647],
        modes: [.Off, .Fast, .Exact],
        values: values,
        words: words,
        runes: ['A', '🦀'],
        bytes: [0_u8, 0x7F, 0x80, 0xFF]}

    let expected = expect Serialization.TagBin.encodeTyped(ref source, #typeof(TagBinPackedDirect))
    var directBuffer:  ConcatBuffer
    var directEncoder: Serialization.Encoder!{Serialization.Write.TagBin}
    expect directEncoder.writeAll(ref directBuffer, source)
    let expectedBytes = expected.toSlice()
    let directBytes   = unwrap directBuffer.toSlice()
    Swag.require(expectedBytes[51] == Serialization.TagBin.PackedArrayKind,
                 "typed signed static array was not packed")
    Swag.require(directBytes[51] == Serialization.TagBin.PackedArrayKind,
                 "direct signed static array was not packed")
    if not Slice.equals(directBytes, expectedBytes)
    {
        var firstDifference = 48_u64
        while firstDifference < Math.min(directBytes.count, expectedBytes.count) and
              directBytes[firstDifference] == expectedBytes[firstDifference]
        {
            firstDifference += 1
        }

        if firstDifference < 66
        {
            var message: StrConv.StringBuilder
            message.appendFormat("packed signed mismatch at %: expected byte %, direct byte %",
                                 firstDifference,
                                 expectedBytes[firstDifference],
                                 directBytes[firstDifference])
            Swag.require(false, message.toString())
        }
        else if firstDifference < 75
        {
            Swag.require(false, "TagBin packed u8 enum parity failed")
        }
        else if firstDifference < 85
        {
            Swag.require(false, "TagBin packed dynamic signed array parity failed")
        }
        else if firstDifference < 105
        {
            Swag.require(false, "TagBin packed text array parity failed")
        }
        else if firstDifference < 116
        {
            Swag.require(false, "TagBin packed rune array parity failed")
        }
        else
        {
            Swag.require(false, "TagBin packed byte array parity failed")
        }
    }

    var directDecoder: Serialization.Decoder!{Serialization.Read.TagBin}
    let decoded = expect directDecoder.readAll!{TagBinPackedDirect}(expected.toSlice())
    defer Memory.delete(decoded)
    Swag.require(Slice.equals(decoded.signed, source.signed))
    Swag.require(decoded.modes[0] == .Off and decoded.modes[1] == .Fast and decoded.modes[2] == .Exact)
    Swag.require(decoded.values.count == 3 and decoded.values[0] == -7 and decoded.values[2] == 130)
    Swag.require(decoded.words.count == 3 and decoded.words[2] == "café")
    Swag.require(decoded.runes[0] == 'A' and decoded.runes[1] == '🦀')
    Swag.require(Slice.equals(decoded.bytes, source.bytes))
}

#test
{
    // Exercise the bulk direct path over a workload-sized array and preserve exact
    // s32 boundaries while matching the generic typed encoder's canonical bytes.
    var scores: Array!{s32}
    for index in 12000
    {
        var value = cast(s32, index) - 6000
        if index == 0
        {
            value = Swag.S32.Min
        }
        else if index == 11999
        {
            value = Swag.S32.Max
        }

        scores.add(value)
    }

    let source   = TagBinBulkScores{scores: scores}
    let expected = expect Serialization.TagBin.encodeTyped(ref source, #typeof(TagBinBulkScores))

    var directBuffer:  ConcatBuffer
    var directEncoder: Serialization.Encoder!{Serialization.Write.TagBin}
    expect directEncoder.writeAll(ref directBuffer, source)
    Swag.require(Slice.equals(unwrap directBuffer.toSlice(), expected.toSlice()))

    var directDecoder: Serialization.Decoder!{Serialization.Read.TagBin}
    let decoded = expect directDecoder.readAll!{TagBinBulkScores}(expected.toSlice())
    defer Memory.delete(decoded)
    Swag.require(decoded.scores.count == 12000)
    Swag.require(decoded.scores[0] == Swag.S32.Min and decoded.scores[11999] == Swag.S32.Max)
    Swag.require(decoded.scores[1] == -5999 and decoded.scores[6000] == 0)
}

#test
{
    // Packed signed values outside the declared s32 range must fail in the bulk path.
    let header = [
        0x53_u8, 0x57, 0x41, 0x47, 0x54, 0x42, 0x32, 0x00,
        0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x30, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07,
        0x08, 0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x0E, 0x0F,
        0x01, 0x00, 0x00, 0x00, 0x0C, 0x00, 0x00, 0x00,
        0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]
    var malformed: Array!{u8}
    malformed.add(header)
    malformed.add([1_u8, 1, 9, 14, 7, 1, 1, 0x80, 0x80, 0x80, 0x80, 0x10])
    var stream = ByteStream.openWrite(ref malformed)
    stream.setPosition(44)
    stream.writeLittleEndian(Hash.crc32c(malformed.toSlice()[48 until malformed.count]))

    var decoder: Serialization.Decoder!{Serialization.Read.TagBin}
    var error:   Swag.Error
    discard catch decoder.readAll!{TagBinBulkScores}(malformed.toSlice()) into error
    Swag.require(error.value() is Errors.SerializationError)
}

#test
{
    var scores: Array!{s32}
    scores.add([-64, 63, 64, -8192, 8192, -8193, 8193])
    let source  = TagBinBulkScores{scores: scores}
    let encoded = expect Serialization.TagBin.encodeTyped(ref source, #typeof(TagBinBulkScores))
    const ExpectedPayload = [
        1_u8, 1, 19, 14, 17, 1, 7,
        0x7F, 0x7E,
        0x80, 0x01,
        0xFF, 0x7F,
        0x80, 0x80, 0x01,
        0x81, 0x80, 0x01,
        0x82, 0x80, 0x01]
    Swag.require(Slice.equals(encoded.toSlice()[Serialization.TagBin.HeaderSize to],
                              ExpectedPayload),
                 "packed s32 writer must encode one-, two-, and three-byte ZigZag boundaries canonically")

    var directBuffer:  ConcatBuffer
    var directEncoder: Serialization.Encoder!{Serialization.Write.TagBin}
    expect directEncoder.writeAll(ref directBuffer, source)
    directBuffer.makeLinear()
    Swag.require(Slice.equals(unwrap directBuffer.toSlice(), encoded.toSlice()),
                 "packed s32 specialized writer must preserve typed/direct bytes")

    var decoder: Serialization.Decoder!{Serialization.Read.TagBin}
    let decoded = expect decoder.readAll!{TagBinBulkScores}(encoded.toSlice())
    defer Memory.delete(decoded)
    Swag.require(Slice.equals(decoded.scores.toSlice(), scores.toSlice()),
                 "packed s32 width-boundary values must round trip")
}

#test
{
    // Keep the document CRC valid while truncating the packed s32 varint at its frame
    // boundary. The bulk reader must reject it without reading into the following bytes.
    var scores: Array!{s32}
    scores.add(42)
    let source    = TagBinBulkScores{scores: scores}
    var malformed = expect Serialization.TagBin.encodeTyped(ref source, #typeof(TagBinBulkScores))
    malformed[malformed.count - 1] = 0x80
    var header = ByteStream.openWrite(ref malformed)
    header.setPosition(44)
    header.writeLittleEndian(Hash.crc32c(malformed.toSlice()[48 until malformed.count]))

    var decoder: Serialization.Decoder!{Serialization.Read.TagBin}
    var error:   Swag.Error
    discard catch decoder.readAll!{TagBinBulkScores}(malformed.toSlice()) into error
    Swag.require(error.value() is Errors.SerializationError)
}

#test
{
    // Two-byte packed s32 values use the fast path, which must still reject an
    // overlong representation after the document checksum has been recomputed.
    var scores: Array!{s32}
    scores.add(64)     // ZigZag value 128 is canonically encoded as 0x80, 0x01.
    let source    = TagBinBulkScores{scores: scores}
    var malformed = expect Serialization.TagBin.encodeTyped(ref source, #typeof(TagBinBulkScores))
    Swag.require(malformed[malformed.count - 2] == 0x80 and malformed[malformed.count - 1] == 0x01)
    malformed[malformed.count - 1] = 0
    var header = ByteStream.openWrite(ref malformed)
    header.setPosition(44)
    header.writeLittleEndian(Hash.crc32c(malformed.toSlice()[48 until malformed.count]))

    var decoder: Serialization.Decoder!{Serialization.Read.TagBin}
    var error:   Swag.Error
    discard catch decoder.readAll!{TagBinBulkScores}(malformed.toSlice()) into error
    Swag.require(error.value() is Errors.SerializationError)
}

#test
{
    // Enum<u8> arrays are packed unsigned values; raw Bytes kind 8 is not an alias.
    let source    = TagBinPackedEnumOnly{modes: [.Off, .Fast, .Exact]}
    var malformed = expect Serialization.TagBin.encodeTyped(ref source, #typeof(TagBinPackedEnumOnly))
    malformed[51] = 8
    var header = ByteStream.openWrite(ref malformed)
    header.setPosition(44)
    header.writeLittleEndian(Hash.crc32c(malformed.toSlice()[48 until malformed.count]))
    var decoder: Serialization.Decoder!{Serialization.Read.TagBin}
    var error:   Swag.Error
    discard catch decoder.readAll!{TagBinPackedEnumOnly}(malformed.toSlice()) into error
    Swag.require(error.value() is Errors.SerializationError)
}

#test
{
    // The typed Value fallback must not silently bypass custom serializer behavior.
    let source = TagBinCustomSerialize{value: 42}
    var error: Swag.Error
    discard catch Serialization.TagBin.encodeTyped(ref source, #typeof(TagBinCustomSerialize)) into error
    Swag.require(error.value() is Errors.UnsupportedFormatError)

    let typeId       = expect Guid128.parse("31010203-0405-0607-0809-0a0b0c0d0e0f")
    let parentTypeId = expect Guid128.parse("32010203-0405-0607-0809-0a0b0c0d0e0f")
    var wire         = expect Serialization.Value.record(typeId, 1)
    expect wire.addField(1, Serialization.Value.fromS64(42))
    let bytes       = expect Serialization.TagBin.encode(ref wire)
    var destination = TagBinCustomSerialize{value: 0}
    discard catch Serialization.TagBin.decodeTyped(bytes.toSlice(), ref destination, #typeof(TagBinCustomSerialize)) into error
    Swag.require(error.value() is Errors.UnsupportedFormatError)

    let parent = TagBinCustomSerializeParent{child: source}
    discard catch Serialization.TagBin.encodeTyped(ref parent, #typeof(TagBinCustomSerializeParent)) into error
    Swag.require(error.value() is Errors.UnsupportedFormatError)

    // The direct writer's plan must classify custom serializers correctly. A serializer
    // returning false still hands the value back to reflected field writing.
    let customItf = Swag.makeInterface(ref source, #typeof(source), Serialization.ISerialize)
    Swag.require(customItf != null)
    let customPlan = expect Serialization.tagBinPlanFor(#typeof(source))
    Swag.require(customPlan.hasISerialize)

    var childWire = expect Serialization.Value.record(typeId, 1)
    expect childWire.addField(1, Serialization.Value.fromS64(42))
    var expectedParent = expect Serialization.Value.record(parentTypeId, 1)
    expect expectedParent.addField(1, childWire)
    let expectedBytes = expect Serialization.TagBin.encode(ref expectedParent)

    var directBuffer:  ConcatBuffer
    var directEncoder: Serialization.Encoder!{Serialization.Write.TagBin}
    expect directEncoder.writeAll(ref directBuffer, parent)
    var cachedBuffer:  ConcatBuffer
    var cachedEncoder: Serialization.Encoder!{Serialization.Write.TagBin}
    expect cachedEncoder.writeAll(ref cachedBuffer, parent)
    Swag.require(Slice.equals(directBuffer.toSlice(), expectedBytes.toSlice()))
    Swag.require(Slice.equals(cachedBuffer.toSlice(), expectedBytes.toSlice()))

    var parentWire = expect Serialization.Value.record(parentTypeId, 1)
    expect parentWire.addField(1, wire)
    let parentBytes       = expect Serialization.TagBin.encode(ref parentWire)
    var parentDestination = TagBinCustomSerializeParent{child: TagBinCustomSerialize{value: 0}}
    discard catch Serialization.TagBin.decodeTyped(parentBytes.toSlice(), ref parentDestination, #typeof(TagBinCustomSerializeParent)) into error
    Swag.require(error.value() is Errors.UnsupportedFormatError)
}
