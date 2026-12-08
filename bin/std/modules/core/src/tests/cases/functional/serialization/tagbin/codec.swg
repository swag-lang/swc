#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core.Errors

// Build a checksummed wire document without asking the encoder to produce malformed values.
func tagBinDocument(payload: [..] const u8)->Array!{u8}
{
    let header = [
        0x53_u8, 0x57, 0x41, 0x47, 0x54, 0x42, 0x32, 0x00,
        0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07,
        0x08, 0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x0E, 0x0F,
        0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]
    var document: Array!{u8}
    document.add(header)
    document.add(payload)
    var stream = ByteStream.openWrite(ref document)
    stream.setPosition(36)
    stream.writeLittleEndian(payload.count)
    stream.writeLittleEndian(Hash.crc32c(payload))
    return document
}

func rejectTagBin(document: [..] const u8, message: string)
{
    var outcome: Swag.Error
    discard catch Serialization.TagBin.decode(document) into outcome
    let error = outcome.value()
    Swag.require(error is SerializationError, message)
    Swag.require(Errors.message(error) == message, message)
}

func rejectTagBinValueAllocation(valueBytes: [..] const u8, maxAllocationBytes: u64)
{
    var outcome: Swag.Error
    discard catch Serialization.TagBin.decodeValueBytes(valueBytes, maxAllocationBytes) into outcome
    let error = outcome.value()
    Swag.require(error is SerializationError, "allocation budget failure must be a serialization error")
    Swag.require(Errors.message(error) == "TagBin decoded allocation budget exceeded", Errors.message(error))
}

func tagBinNode(kind: u8, payload: [..] const u8)->Array!{u8}
{
    var node: Array!{u8}
    var stream = ByteStream.openWrite(ref node)
    stream.writeNative!{u8}(kind)
    stream.writeVarint(payload.count)
    stream.writeBytes(payload)
    return node
}

func tagBinSingleFieldDocument(node: [..] const u8)->Array!{u8}
{
    var body: Array!{u8}
    var stream = ByteStream.openWrite(ref body)
    stream.writeBytes([1_u8, 1])     // One field, with ID 1.
    stream.writeVarint(node.count)
    stream.writeBytes(node)
    return tagBinDocument(body.toSlice())
}

#test
{
    // Both documents have a valid outer length and checksum.
    let truncated = tagBinDocument([1_u8, 1, 3, 4, 1, 0x80])
    let trailing  = tagBinDocument([
        1_u8, 1, 21, 11, 19,
        0x00, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07,
        0x08, 0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x0E, 0x0F,
        1, 0, 0])

    var integerError, recordError: Swag.Error
    discard catch Serialization.TagBin.decode(truncated.toSlice()) into integerError
    discard catch Serialization.TagBin.decode(trailing.toSlice()) into recordError
    let recordFailure = recordError.value()
    Swag.check(integerError.value() is SerializationError, "a truncated integer varint must report a serialization error")
    Swag.check(recordFailure is SerializationError and Errors.message(recordFailure) == "TagBin nested record payload contains trailing bytes",
               "a nested record must consume its complete payload")
}

// Every cut of a complete document fails at the envelope boundary before payload decoding.
#test
{
    let document = tagBinDocument([1_u8, 1, 5, 8, 3, 0x00, 0x80, 0xFF])
    let bytes    = document.toSlice()
    Swag.require((expect Serialization.TagBin.decode(bytes)).count() == 1)
    for length in bytes.count
    {
        let message = length < 48 ? "TagBin document length is invalid" : "TagBin payload length does not match the document"
        rejectTagBin(bytes[until length], message)
    }

    struct HeaderMutation
    {
        offset:  u64
        message: string
    }

    const Unsupported = "TagBin version or flags are unsupported"
    for mutation in [HeaderMutation{0, "TagBin magic is invalid"},
                     HeaderMutation{8, Unsupported},
                     HeaderMutation{12, Unsupported},
                     HeaderMutation{15, Unsupported},
                     HeaderMutation{43, "TagBin payload length does not match the document"},
                     HeaderMutation{47, "TagBin payload checksum does not match"}]
    {
        var damaged = document
        damaged[mutation.offset] ^= 0x80
        rejectTagBin(damaged.toSlice(), mutation.message)
    }
}

#test
{
    // Major-2 minor versions only add compatible, length-delimited values/fields. A current
    // reader accepts a future minor, while a future major or nonzero flags remain invalid.
    let document    = tagBinDocument([1_u8, 1, 2, 0, 0])
    var futureMinor = document
    futureMinor[10] = 1
    Swag.require((expect Serialization.TagBin.decode(futureMinor.toSlice())).count() == 1)
}

// CRC-valid payloads still have to respect each child stream's declared bounds.
#test
{
    struct InvalidPayload
    {
        bytes:   [..] const u8
        message: string
    }

    const InvalidField = "TagBin record field framing is invalid"
    const InvalidValue = "TagBin value length is invalid"
    const Cases        = [
        InvalidPayload{[0_u8, 0], "TagBin root payload contains trailing bytes"},
        InvalidPayload{[2_u8, 1, 2, 0, 0], "TagBin record count or framing is invalid"},
        InvalidPayload{[1_u8, 1, 3, 0, 0], InvalidField},
        InvalidPayload{[2_u8, 2, 2, 0, 0, 2, 2, 0, 0], InvalidField},
        InvalidPayload{[1_u8, 1, 3, 0, 0, 0], "TagBin field contains trailing value bytes"},
        InvalidPayload{[1_u8, 1, 3, 0, 1, 0xA5], "TagBin null payload must be empty"},
        InvalidPayload{[1_u8, 1, 3, 2, 1, 0xA5], "TagBin boolean payload must be empty"},
        InvalidPayload{[1_u8, 1, 4, 4, 2, 1, 0], "TagBin integer payload has trailing bytes"},
        InvalidPayload{[1_u8, 1, 3, 5, 1, 0], "TagBin binary32 payload must contain four bytes"},
        InvalidPayload{[1_u8, 1, 3, 6, 1, 0], "TagBin binary64 payload must contain eight bytes"},
        InvalidPayload{[1_u8, 1, 3, 7, 1, 0xFF], "TagBin text is invalid or exceeds the string limit"},
        InvalidPayload{[1_u8, 1, 2, 14, 0], "TagBin packed array header is truncated"},
        InvalidPayload{[1_u8, 1, 4, 14, 2, 0, 0], "TagBin packed array count is invalid"},
        InvalidPayload{[1_u8, 1, 4, 14, 2, 0, 1], "TagBin packed boolean array length is invalid"},
        InvalidPayload{[1_u8, 1, 5, 14, 3, 1, 1, 0x80], "TagBin varint is truncated"},
        InvalidPayload{[1_u8, 1, 6, 14, 4, 2, 1, 0x81, 0], "TagBin contains a noncanonical varint"},
        InvalidPayload{[1_u8, 1, 14, 14, 12, 1, 1,
                        0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x02],
                       "TagBin varint exceeds u64"},
        InvalidPayload{[1_u8, 1, 5, 14, 3, 0, 1, 2], "TagBin packed boolean array has nonzero padding bits"},
        InvalidPayload{[1_u8, 1, 6, 14, 4, 1, 1, 1, 0], "TagBin packed array payload contains trailing bytes"},
        InvalidPayload{[1_u8, 1, 6, 14, 4, 5, 1, 1, 0xFF], "TagBin packed text is invalid UTF-8"},
        InvalidPayload{[1_u8, 1, 4, 9, 2, 0, 0], "TagBin array payload has trailing bytes"},
        InvalidPayload{[1_u8, 1, 4, 0x0A, 2, 0, 0], "TagBin map payload has trailing bytes"},
        InvalidPayload{[1_u8, 1, 12, 0x0A, 10, 2, 4, 1, 1, 0, 0, 0, 0, 0, 0], "TagBin map keys are duplicate or unsorted"},
        InvalidPayload{[1_u8, 1, 0x0B, 0x0A, 9, 2, 0, 0, 0, 0, 0, 0, 0, 0], "TagBin map keys are duplicate or unsorted"},
        InvalidPayload{[1_u8, 1, 2, 0x0B, 0], "TagBin nested record header is truncated"},
        InvalidPayload{[1_u8, 1, 2, 0x0C, 0], "TagBin extension header is truncated"},
        // A byte string inside either container cannot read into the next root field.
        InvalidPayload{[2_u8, 1, 5, 9, 3, 1, 8, 1, 2, 2, 0, 0], InvalidValue},
        InvalidPayload{[2_u8, 1, 7, 0x0A, 5, 1, 0, 0, 8, 1, 2, 2, 0, 0], InvalidValue}]

    for invalid in Cases
    {
        let document = tagBinDocument(invalid.bytes)
        rejectTagBin(document.toSlice(), invalid.message)
    }
}

// Test both sides of the depth limit with independent wire frames.
#test
{
    const Limit = Serialization.TagBin.MaxDepth
    const Error = "TagBin nesting depth exceeds the limit"
    let typeId = expect Guid128.parse("00010203-0405-0607-0809-0a0b0c0d0e0f")
    for depth in Limit to Limit + 1
    {
        var value = Serialization.Value.nullValue()
        var node: Array!{u8}
        node.add([0_u8, 0])
        for depth - 1
        {
            var parent = Serialization.Value.array()
            expect parent.append(value)
            value = #move parent

            var body: Array!{u8}
            body.add(1)
            body.add(node.toSlice())
            node = tagBinNode(9, body.toSlice())
        }

        var root = expect Serialization.Value.record(typeId, 1)
        expect root.addField(1, value)
        let document = tagBinSingleFieldDocument(node.toSlice())
        if depth == Limit
        {
            let encoded = expect Serialization.TagBin.encode(ref root)
            Swag.require(Slice.equals(encoded.toSlice(), document.toSlice()))
            let decoded = expect Serialization.TagBin.decode(document.toSlice())
            Swag.require(Slice.equals((expect Serialization.TagBin.encode(ref decoded)).toSlice(), document.toSlice()))
        }
        else
        {
            var outcome: Swag.Error
            discard catch Serialization.TagBin.encode(ref root) into outcome
            let error = outcome.value()
            Swag.require(error is SerializationError and Errors.message(error) == Error)
            rejectTagBin(document.toSlice(), Error)
        }
    }
}

// There are enough bytes for every declared member, so rejection requires the item cap.
#test
{
    const Count = Serialization.TagBin.MaxItems + 1
    var body: Array!{u8}
    var stream = ByteStream.openWrite(ref body)
    stream.writeVarint(Count)
    body.resize(body.count + Count * 2)     // Every item is a two-byte null node.
    let node     = tagBinNode(9, body.toSlice())
    let document = tagBinSingleFieldDocument(node.toSlice())
    rejectTagBin(document.toSlice(), "TagBin array count or framing is invalid")
}

#test
{
    let typeId = expect Guid128.parse("00010203-0405-0607-0809-0a0b0c0d0e0f")
    var root   = expect Serialization.Value.record(typeId, 1)
    expect root.addField(1, Serialization.Value.fromU64(300))
    expect root.addField(2, expect Serialization.Value.fromText("hi"))

    let expected = [
        0x53_u8, 0x57, 0x41, 0x47, 0x54, 0x42, 0x32, 0x00,
        0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07,
        0x08, 0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x0E, 0x0F,
        0x01, 0x00, 0x00, 0x00, 0x0D, 0x00, 0x00, 0x00,
        0x00, 0x00, 0x00, 0x00, 0x60, 0xEA, 0x16, 0x97,
        0x02, 0x01, 0x04, 0x04, 0x02, 0xAC, 0x02, 0x02,
        0x04, 0x07, 0x02, 0x68, 0x69]
    let encoded = expect Serialization.TagBin.encode(ref root)
    Swag.require(Slice.equals(encoded.toSlice(), expected))
    let decoded = expect Serialization.TagBin.decode(encoded.toSlice())
    Swag.require(expect decoded.getTypeId() == typeId)
    Swag.require(expect decoded.getSchemaVersion() == 1)
    Swag.require(Slice.equals(expect Serialization.TagBin.encode(ref decoded).toSlice(), expected))
}

// The golden document fixes nested framing, numeric and field varints, and encoded key order.
#test
{
    let expected = [
        0x53_u8, 0x57, 0x41, 0x47, 0x54, 0x42, 0x32, 0x00,
        0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07,
        0x08, 0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x0E, 0x0F,
        0x01, 0x00, 0x00, 0x00, 0x24, 0x00, 0x00, 0x00,
        0x00, 0x00, 0x00, 0x00, 0x29, 0x3A, 0x8F, 0x55,
        0x02, 0x02, 0x0F, 0x09, 0x0D, 0x03, 0x08, 0x03,
        0x00, 0xFF, 0x80, 0x04, 0x02, 0x80, 0x01, 0xD0,
        0x01, 0x01, 0x81, 0x01, 0x0F, 0x0A, 0x0D, 0x02,
        0x01, 0x00, 0x07, 0x02, 0xC3, 0xA9, 0x04, 0x02,
        0x80, 0x01, 0x00, 0x00]

    let typeId = expect Guid128.parse("00010203-0405-0607-0809-0a0b0c0d0e0f")
    var array  = Serialization.Value.array()
    expect array.append(Serialization.Value.fromBytes([0_u8, 0xFF, 0x80]))
    expect array.append(Serialization.Value.fromU64(128))
    expect array.append(expect Serialization.Value.opaque(0xD0, [1_u8]))
    var map = Serialization.Value.map()
    expect map.addEntry(Serialization.Value.fromU64(128), Serialization.Value.nullValue())
    expect map.addEntry(Serialization.Value.fromBool(false), expect Serialization.Value.fromText("é"))
    var root = expect Serialization.Value.record(typeId, 1)
    expect root.addField(129, map)
    expect root.addField(2, array)
    Swag.require(Slice.equals((expect Serialization.TagBin.encode(ref root)).toSlice(), expected))

    let decoded = expect Serialization.TagBin.decode(expected)
    let rows    = unwrap decoded.findField(2)
    let entries = unwrap decoded.findField(129)
    Swag.require(rows.count() == 3 and entries.count() == 2)
    Swag.require((expect (try rows.item(1)).asU64()) == 128)
    Swag.require((expect (try entries.entry(0)).value.asText()) == "é")
    Swag.require(Slice.equals((expect Serialization.TagBin.encode(ref decoded)).toSlice(), expected))
}

// Borrowed input slices can start between aligned addresses and end before the enclosing stream.
#test
{
    let typeId = expect Guid128.parse("00010203-0405-0607-0809-0a0b0c0d0e0f")
    for length in [127_u64, 128, 16_383, 16_384, 65_539]
    {
        var source: Array!{u8}
        source.resize(length)
        for ref element, index in source
        {
            deref element = cast(u8, (index ^ (index >> 8)) & 0xFF)
        }

        var root = expect Serialization.Value.record(typeId, 1)
        expect root.addField(1, Serialization.Value.fromBytes(source.toSlice()))
        let encoded = expect Serialization.TagBin.encode(ref root)

        var storage: Array!{u8}
        var stream = ByteStream.openWrite(ref storage)
        stream.writeNative!{u8}(0xA5)
        stream.writeLittleEndian(cast(u32, encoded.count))
        stream.writeBytes(encoded.toSlice())
        stream.writeNative!{u8}(0x5A)
        stream.setPosition(1)
        let size    = expect stream.readLittleEndian!{u32}()
        let decoded = expect Serialization.TagBin.decode(stream.remainingBytes()[until size])
        stream.advance(size)
        Swag.require(stream.position() == 5 + encoded.count and stream.peekU8() == 0x5A)

        // The returned Value owns the decoded bytes independently of the borrowed input.
        storage[stream.position() - 1] ^= 0xFF
        let body = expect (unwrap decoded.findField(1)).asBytes()
        Swag.require(Slice.equals(body.toSlice(), source.toSlice()))
        Swag.require(Slice.equals((expect Serialization.TagBin.encode(ref decoded)).toSlice(), encoded.toSlice()))
    }
}

#test
{
    let typeId = expect Guid128.parse("4d9b85e3-f2ec-4b30-81a9-4d7f6ca7fefa")
    var nested = expect Serialization.Value.record(typeId, 4)
    expect nested.addField(8, Serialization.Value.fromU64(9))
    expect nested.addField(9, Serialization.Value.fromBytes([0_u8, 0x7F, 0x80, 0xFF]))
    let nestedExtensionId = expect Guid128.parse("11223344-5566-7788-99aa-bbccddeeff00")
    expect nested.addField(11, expect Serialization.Value.extension(nestedExtensionId, 2, [0xAA_u8, 0x55]))
    var nestedRows = Serialization.Value.array()
    expect nestedRows.append(nested)

    var map = Serialization.Value.map()
    expect map.addEntry(Serialization.Value.fromU64(9), nested)
    expect map.addEntry(Serialization.Value.fromU64(1), Serialization.Value.fromS64(-9223372036854775808))
    var root = expect Serialization.Value.record(typeId, 5)
    expect root.addField(7, map)
    let extensionId = expect Guid128.parse("ffeeddcc-bbaa-9988-7766-554433221100")
    expect root.addField(10, expect Serialization.Value.extension(extensionId, 3, [0_u8, 0xFE, 0xFF]))
    expect root.addField(99, expect Serialization.Value.opaque(0xD0, "future"))
    expect root.addField(13, Serialization.Value.fromU64(0xFFFF_FFFF_FFFF_FFFF_u64))
    expect root.addField(14, Serialization.Value.fromS64(0x7FFF_FFFF_FFFF_FFFF))
    expect root.addField(15, Serialization.Value.fromF32(-0.0))
    expect root.addField(16, Serialization.Value.fromBytes([0_u8, 0x7F, 0x80, 0xFF]))
    expect root.addField(19, Serialization.Value.fromF32(cast #bit (f32, 0x7FC0BEEF_u32)))
    var values = Serialization.Value.array()
    expect values.append(Serialization.Value.fromS64(-1))
    expect values.append(Serialization.Value.fromS64(-7))
    for index in 23
    {
        expect values.append(Serialization.Value.fromS64(cast(s64, index) * 7 - 160))
    }

    expect root.addField(17, values)
    expect root.addField(18, nestedRows)
    let bytes = expect Serialization.TagBin.encode(ref root)
    Swag.require(bytes.count > 48)
    var decoded = expect Serialization.TagBin.decode(bytes.toSlice())
    Swag.require(decoded.count() == 10)
    let relayed = expect Serialization.TagBin.encode(ref decoded)
    Swag.require(Slice.equals(relayed.toSlice(), bytes.toSlice()))
    expect decoded.setField(12, Serialization.Value.fromF32(-0.0))
    let edited       = expect Serialization.TagBin.encode(ref decoded)
    let decodedAgain = expect Serialization.TagBin.decode(edited.toSlice())
    let stable       = expect Serialization.TagBin.encode(ref decodedAgain)
    Swag.require(Slice.equals(stable.toSlice(), edited.toSlice()))
    Swag.require(decodedAgain.hasField(7) and decodedAgain.hasField(10) and decodedAgain.hasField(99))
    Swag.require(expect (unwrap decodedAgain.findField(13)).asU64() == 0xFFFF_FFFF_FFFF_FFFF_u64)
    Swag.require(expect (unwrap decodedAgain.findField(14)).asS64() == 0x7FFF_FFFF_FFFF_FFFF)
    Swag.require(Slice.equals(expect (unwrap decodedAgain.findField(16)).asBytes().toSlice(), [0_u8, 0x7F, 0x80, 0xFF]))
    let valuesAgain = unwrap decodedAgain.findField(17)
    Swag.require(valuesAgain.valueKind() == .Array and valuesAgain.count() == 25)
    Swag.require(expect (try valuesAgain.item(0)).asS64() == -1)
    Swag.require(expect (try valuesAgain.item(1)).asS64() == -7)
    let rowsAgain = unwrap decodedAgain.findField(18)
    Swag.require(rowsAgain.valueKind() == .Array and rowsAgain.count() == 1)
    let rowAgain = expect rowsAgain.item(0)
    Swag.require(rowAgain.valueKind() == .Record and rowAgain.count() == 3)
    Swag.require(Slice.equals(expect (unwrap rowAgain.findField(9)).asBytes().toSlice(), [0_u8, 0x7F, 0x80, 0xFF]))
    let opaque = unwrap decodedAgain.findField(99)
    Swag.require(expect opaque.getOpaqueKind() == 0xD0)
    Swag.require(Slice.equals(expect opaque.opaquePayload().toSlice(), "future"))
    let decodedMap = unwrap decodedAgain.findField(7)
    Swag.require(decodedMap.valueKind() == .Map and decodedMap.count() == 2)
    let nestedAgain = expect decodedMap.entry(1)
    Swag.require(expect nestedAgain.key.asU64() == 9)
    Swag.require(nestedAgain.value.valueKind() == .Record and nestedAgain.value.count() == 3)
    Swag.require(Slice.equals(expect (unwrap nestedAgain.value.findField(9)).asBytes().toSlice(), [0_u8, 0x7F, 0x80, 0xFF]))
    let extensionAgain = unwrap nestedAgain.value.findField(11)
    Swag.require(expect extensionAgain.getSchemaVersion() == 2)
    Swag.require(Slice.equals(expect extensionAgain.extensionPayload().toSlice(), [0xAA_u8, 0x55]))
    Swag.require(nested.count() == 3 and root.count() == 10)
}

#test
{
    let typeId = expect Guid128.parse("00010203-0405-0607-0809-0a0b0c0d0e0f")
    var root   = expect Serialization.Value.record(typeId, 0)
    expect root.addField(1, Serialization.Value.fromBool(true))
    var bytes = expect Serialization.TagBin.encode(ref root)
    bytes[48] = 0x81
    bytes[49] = 0x00

    // The modified payload must fail checksum validation before noncanonical payload parsing.
    var error: Swag.Error
    discard catch Serialization.TagBin.decode(bytes.toSlice()) into error
    Swag.require(error.value() is Errors.SerializationError)

    bytes       = expect Serialization.TagBin.encode(ref root)
    bytes.count -= 1
    var truncated: Swag.Error
    discard catch Serialization.TagBin.decode(bytes.toSlice()) into truncated
    Swag.require(truncated.value() is Errors.SerializationError)
}

#test
{
    let typeId = expect Guid128.parse("00010203-0405-0607-0809-0a0b0c0d0e0f")
    var root   = expect Serialization.Value.record(typeId, 1)
    expect root.addField(1, Serialization.Value.fromU64(300))
    var bytes = expect Serialization.TagBin.encode(ref root)

    // Turn the canonical two-byte varint 0xAC 0x02 into overlong 0xAC 0x82 0x00.
    bytes.insertAt(54, 0_u8)
    bytes[50] = 5
    bytes[52] = 3
    bytes[54] = 0x82
    bytes[55] = 0
    var header = ByteStream.openWrite(ref bytes)
    header.setPosition(36)
    header.writeLittleEndian(8_u64)
    header.writeLittleEndian(Hash.crc32c(bytes.toSlice()[48 until bytes.count]))

    var error: Swag.Error
    discard catch Serialization.TagBin.decode(bytes.toSlice()) into error
    Swag.require(error.value() is Errors.SerializationError)
}

#test
{
    // Unknown homogeneous kind-9 fields stay byte-exact while another field is edited.
    let legacyArray = tagBinNode(9, [1_u8, 3, 1, 2])
    var body: Array!{u8}
    body.add([2_u8, 1, cast(u8, legacyArray.count)])
    body.add(legacyArray.toSlice())
    body.add([2_u8, 3, 3, 1, 10])
    let document = tagBinDocument(body.toSlice())
    var decoded  = expect Serialization.TagBin.decode(document.toSlice())
    expect decoded.setField(2, Serialization.Value.fromS64(7))

    let rewritten = expect Serialization.TagBin.encode(ref decoded)
    Swag.require(Slice.equals(rewritten.toSlice()[51 until 57], legacyArray.toSlice()))
    let reopened = expect Serialization.TagBin.decode(rewritten.toSlice())
    Swag.require(expect (unwrap reopened.findField(2)).asS64() == 7)

    let arrayField   = expect reopened.field(0)
    var changedArray = arrayField.value
    expect changedArray.setItem(0, Serialization.Value.fromS64(2))
    expect reopened.setField(1, changedArray)
    let repacked = expect Serialization.TagBin.encode(ref reopened)
    Swag.require(repacked[51] == Serialization.TagBin.PackedArrayKind)
    Swag.require(repacked[53] == Serialization.TagBin.PackedSigned)
}

#test
{
    let futureNode = tagBinNode(Serialization.TagBin.PackedArrayKind,
                                [0x9A_u8, 1, 0xDE, 0xAD, 0xBE, 0xEF])
    let document = tagBinSingleFieldDocument(futureNode.toSlice())
    let decoded  = expect Serialization.TagBin.decode(document.toSlice())
    let future   = unwrap decoded.findField(1)
    Swag.require(future.valueKind() == .Opaque)
    Swag.require(expect future.getOpaqueKind() == Serialization.TagBin.PackedArrayKind)
    Swag.require(Slice.equals(expect Serialization.TagBin.encode(ref decoded).toSlice(), document.toSlice()))
}

#test
{
    // Every unassigned wire kind remains opaque and byte-exact through decode and re-encode.
    let typeId = expect Guid128.parse("00010203-0405-0607-0809-0a0b0c0d0e0f")
    var root   = expect Serialization.Value.record(typeId, 1)
    var kind   = 13_u32
    while kind <= 255
    {
        if kind != Serialization.TagBin.PackedArrayKind
        {
            let wireKind = cast(u8, kind)
            let payload  = [wireKind, 0_u8, 0xFF_u8]
            expect root.addField(kind, expect Serialization.Value.opaque(wireKind, payload))
        }

        kind += 1
    }

    let encoded = expect Serialization.TagBin.encode(ref root)
    let decoded = expect Serialization.TagBin.decode(encoded.toSlice())
    Swag.require(decoded.count() == 242)
    kind = 13
    while kind <= 255
    {
        if kind != Serialization.TagBin.PackedArrayKind
        {
            let wireKind = cast(u8, kind)
            let opaque   = unwrap decoded.findField(kind)
            Swag.require(expect opaque.getOpaqueKind() == wireKind)
            Swag.require(Slice.equals(expect opaque.opaquePayload().toSlice(), [wireKind, 0_u8, 0xFF_u8]))
        }

        kind += 1
    }

    let relayed = expect Serialization.TagBin.encode(ref decoded)
    Swag.require(Slice.equals(relayed.toSlice(), encoded.toSlice()))
}

#test
{
    let rootTypeId = expect Guid128.parse("e75d4d11-2a54-4b6f-8e10-f1a8b7ce0d31")
    let rowTypeId  = expect Guid128.parse("095eef32-48a1-4d7e-9dc1-ae8f644fc209")
    var scores     = Serialization.Value.array()
    for index in 24
    {
        expect scores.append(Serialization.Value.fromS64(cast(s64, index) * 7 - 160))
    }

    var payload: Array!{u8}
    for 48
    {
        payload.add(0)
    }

    var row = expect Serialization.Value.record(rowTypeId, 1)
    expect row.addField(1, Serialization.Value.fromS64(0))
    expect row.addField(2, expect Serialization.Value.fromText("capture-00000"))
    expect row.addField(3, Serialization.Value.fromBool(false))
    expect row.addField(4, scores)
    expect row.addField(5, Serialization.Value.fromBytes(payload.toSlice()))
    var rows = Serialization.Value.array()
    expect rows.append(row)
    var root = expect Serialization.Value.record(rootTypeId, 1)
    expect root.addField(1, rows)

    let encoded = expect Serialization.TagBin.encode(ref root)
    let decoded = expect Serialization.TagBin.decode(encoded.toSlice())
    let stable  = expect Serialization.TagBin.encode(ref decoded)
    Swag.require(Slice.equals(stable.toSlice(), encoded.toSlice()))
    let decodedRows = unwrap decoded.findField(1)
    let decodedRow  = expect decodedRows.item(0)
    Swag.require((expect (unwrap decodedRow.findField(5)).asBytes()).count == 48)
    Swag.require((unwrap decodedRow.findField(4)).count() == 24)
}

#test
{
    let rootId   = expect Guid128.parse("00010203-0405-0607-0809-0a0b0c0d0e0f")
    let nestedId = expect Guid128.parse("11223344-5566-7788-99aa-bbccddeeff00")
    var nested   = expect Serialization.Value.record(nestedId, 1)
    var root     = expect Serialization.Value.record(rootId, 1)
    expect root.addField(1, nested)
    var bytes = expect Serialization.TagBin.encode(ref root)
    for index in 53 until 69
    {
        bytes[index] = 0
    }

    var header = ByteStream.openWrite(ref bytes)
    header.setPosition(44)
    header.writeLittleEndian(Hash.crc32c(bytes.toSlice()[48 until bytes.count]))
    var error: Swag.Error
    discard catch Serialization.TagBin.decode(bytes.toSlice()) into error
    Swag.require(error.value() is Errors.SerializationError)
}

#test
{
    let rootId      = expect Guid128.parse("00010203-0405-0607-0809-0a0b0c0d0e0f")
    let extensionId = expect Guid128.parse("11223344-5566-7788-99aa-bbccddeeff00")
    var root        = expect Serialization.Value.record(rootId, 1)
    expect root.addField(1, expect Serialization.Value.extension(extensionId, 1, []))
    var bytes = expect Serialization.TagBin.encode(ref root)
    for index in 53 until 69
    {
        bytes[index] = 0
    }

    var header = ByteStream.openWrite(ref bytes)
    header.setPosition(44)
    header.writeLittleEndian(Hash.crc32c(bytes.toSlice()[48 until bytes.count]))
    var error: Swag.Error
    discard catch Serialization.TagBin.decode(bytes.toSlice()) into error
    Swag.require(error.value() is Errors.SerializationError)
}

#test
{
    let duplicateKey = tagBinNode(5, [0xEF_u8, 0xBE, 0xC0, 0x7F])
    var mapPayload: Array!{u8}
    var stream       = ByteStream.openWrite(ref mapPayload)
    stream.writeVarint(2)
    mapPayload.add(duplicateKey.toSlice())
    mapPayload.add([0_u8, 0])
    mapPayload.add(duplicateKey.toSlice())
    mapPayload.add([0_u8, 0])
    let mapNode  = tagBinNode(10, mapPayload.toSlice())
    let document = tagBinSingleFieldDocument(mapNode.toSlice())
    rejectTagBin(document.toSlice(), "TagBin map keys are duplicate or unsorted")
}

#test
{
    let typeId = expect Guid128.parse("00010203-0405-0607-0809-0a0b0c0d0e0f")
    let root   = expect Serialization.Value.record(typeId, 1)
    var bytes  = expect Serialization.TagBin.encode(ref root)
    for index in 16 until 32
    {
        bytes[index] = 0
    }

    var error: Swag.Error
    discard catch Serialization.TagBin.decode(bytes.toSlice()) into error
    Swag.require(error.value() is Errors.SerializationError)
}

#test
{
    let typeId = expect Guid128.parse("00010203-0405-0607-0809-0a0b0c0d0e0f")
    let root   = expect Serialization.Value.record(typeId, 1)
    var bytes  = expect Serialization.TagBin.encode(ref root)
    bytes.insertAt(49, 0_u8)
    bytes.insertAt(50, 0_u8)
    bytes[48] = 0xC1
    bytes[49] = 0x84
    bytes[50] = 0x3D
    var header = ByteStream.openWrite(ref bytes)
    header.setPosition(36)
    header.writeLittleEndian(3_u64)
    header.writeLittleEndian(Hash.crc32c(bytes.toSlice()[48 until bytes.count]))
    var error: Swag.Error
    discard catch Serialization.TagBin.decode(bytes.toSlice()) into error
    Swag.require(error.value() is Errors.SerializationError)
}

#test
{
    let typeId = expect Guid128.parse("00010203-0405-0607-0809-0a0b0c0d0e0f")
    var map    = Serialization.Value.map()
    expect map.addEntry(Serialization.Value.fromU64(9), Serialization.Value.nullValue())
    expect map.addEntry(Serialization.Value.fromU64(1), Serialization.Value.nullValue())
    var root = expect Serialization.Value.record(typeId, 1)
    expect root.addField(1, map)
    var bytes = expect Serialization.TagBin.encode(ref root)

    // Both integer keys have three-byte nodes. Swap their payload bytes to reverse key order.
    let firstKey = bytes[56]
    bytes[56] = bytes[61]
    bytes[61] = firstKey
    var header = ByteStream.openWrite(ref bytes)
    header.setPosition(44)
    header.writeLittleEndian(Hash.crc32c(bytes.toSlice()[48 until bytes.count]))
    var error: Swag.Error
    discard catch Serialization.TagBin.decode(bytes.toSlice()) into error
    Swag.require(error.value() is Errors.SerializationError)
}

#test
{
    let typeId = expect Guid128.parse("00010203-0405-0607-0809-0a0b0c0d0e0f")
    var root   = expect Serialization.Value.record(typeId, 1)
    expect root.addField(1, Serialization.Value.nullValue())
    expect root.addField(2, Serialization.Value.nullValue())
    var bytes = expect Serialization.TagBin.encode(ref root)

    // The first field ends after the node kind. Its length varint is still physically
    // present before the second field, but must not be read across the field boundary.
    bytes[50] = 1
    var header = ByteStream.openWrite(ref bytes)
    header.setPosition(44)
    header.writeLittleEndian(Hash.crc32c(bytes.toSlice()[48 until bytes.count]))
    var error: Swag.Error
    discard catch Serialization.TagBin.decode(bytes.toSlice()) into error
    Swag.require(error.value() is Errors.SerializationError)
}

#test
{
    // Shared Python golden: six packed subtypes plus signed/unsigned and raw IEEE boundaries.
    const Expected = [
        0x53_u8, 0x57, 0x41, 0x47, 0x54, 0x42, 0x32, 0x00, 0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x0E, 0x0F, 0x01, 0x00, 0x00, 0x00, 0x6F, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x71, 0xF6, 0xE1, 0x41, 0x06, 0x01, 0x05, 0x0E, 0x03, 0x00, 0x03, 0x05, 0x02, 0x1B, 0x0E, 0x19, 0x01, 0x05, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x01, 0x01, 0x00, 0x02, 0xFE, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x01, 0x03, 0x11, 0x0E, 0x0F, 0x02, 0x03, 0x00, 0x80, 0x01, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x01, 0x04, 0x0C, 0x0E, 0x0A, 0x03, 0x02, 0x00, 0x00, 0x00, 0x80, 0xEF, 0xBE, 0xC0, 0x7F, 0x05, 0x14, 0x0E, 0x12, 0x04, 0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x80, 0xEF, 0xBE, 0x00, 0x00, 0x00, 0x00, 0xF8, 0x7F, 0x06, 0x11, 0x0E, 0x0F, 0x05, 0x03, 0x00, 0x05, 0x68, 0x65, 0x6C, 0x6C, 0x6F, 0x05, 0x63, 0x61, 0x66, 0xC3, 0xA9]

    let typeId   = expect Guid128.parse("00010203-0405-0607-0809-0a0b0c0d0e0f")
    var booleans = Serialization.Value.array()
    expect booleans.append(Serialization.Value.fromBool(true))
    expect booleans.append(Serialization.Value.fromBool(false))
    expect booleans.append(Serialization.Value.fromBool(true))
    var signed = Serialization.Value.array()
    expect signed.append(Serialization.Value.fromS64(Swag.S64.Min))
    expect signed.append(Serialization.Value.fromS64(-1))
    expect signed.append(Serialization.Value.fromS64(0))
    expect signed.append(Serialization.Value.fromS64(1))
    expect signed.append(Serialization.Value.fromS64(Swag.S64.Max))
    var unsigned = Serialization.Value.array()
    expect unsigned.append(Serialization.Value.fromU64(0))
    expect unsigned.append(Serialization.Value.fromU64(128))
    expect unsigned.append(Serialization.Value.fromU64(Swag.U64.Max))
    var floats32 = Serialization.Value.array()
    expect floats32.append(Serialization.Value.fromF32(cast #bit (f32, 0x80000000_u32)))
    expect floats32.append(Serialization.Value.fromF32(cast #bit (f32, 0x7FC0BEEF_u32)))
    var floats64 = Serialization.Value.array()
    expect floats64.append(Serialization.Value.fromF64(cast #bit (f64, 0x8000000000000000_u64)))
    expect floats64.append(Serialization.Value.fromF64(cast #bit (f64, 0x7FF800000000BEEF_u64)))
    var text = Serialization.Value.array()
    expect text.append(expect Serialization.Value.fromText(""))
    expect text.append(expect Serialization.Value.fromText("hello"))
    expect text.append(expect Serialization.Value.fromText("café"))

    var root = expect Serialization.Value.record(typeId, 1)
    expect root.addField(1, booleans)
    expect root.addField(2, signed)
    expect root.addField(3, unsigned)
    expect root.addField(4, floats32)
    expect root.addField(5, floats64)
    expect root.addField(6, text)
    let encoded = expect Serialization.TagBin.encode(ref root)
    Swag.require(Slice.equals(encoded.toSlice(), Expected))

    let decoded = expect Serialization.TagBin.decode(Expected)
    let stable  = expect Serialization.TagBin.encode(ref decoded)
    Swag.require(Slice.equals(stable.toSlice(), Expected))

    var cacheProbe = Serialization.Value.array()
    expect cacheProbe.append(Serialization.Value.fromU64(1))
    expect cacheProbe.append(Serialization.Value.fromU64(2))
    Swag.require(Serialization.TagBin.encodeValueBytes(ref cacheProbe)[0] == Serialization.TagBin.PackedArrayKind)

    expect cacheProbe.append(Serialization.Value.fromBool(true))
    Swag.require(Serialization.TagBin.encodeValueBytes(ref cacheProbe)[0] == 9)
    discard expect cacheProbe.removeItem(2)

    expect cacheProbe.setItem(0, Serialization.Value.fromBool(true))
    Swag.require(Serialization.TagBin.encodeValueBytes(ref cacheProbe)[0] == 9)

    discard expect cacheProbe.removeItem(0)
    Swag.require(Serialization.TagBin.encodeValueBytes(ref cacheProbe)[0] == Serialization.TagBin.PackedArrayKind)
}

// Packed booleans emit each complete byte and the final partial byte independently.
#test
{
    let typeId = expect Guid128.parse("00010203-0405-0607-0809-0a0b0c0d0e0f")
    for count in [1_u64, 7, 8, 9, 15, 16, 17]
    {
        var values = Serialization.Value.array()
        for index in count
        {
            expect values.append(Serialization.Value.fromBool(index % 3 == 0))
        }

        var root = expect Serialization.Value.record(typeId, 1)
        expect root.addField(1, values)
        let encoded = expect Serialization.TagBin.encode(ref root)
        let decoded = expect Serialization.TagBin.decode(encoded.toSlice())
        let field   = expect decoded.field(0)
        for index in count
        {
            let item = expect field.value.item(index)
            Swag.require(expect item.asBool() == (index % 3 == 0),
                         "packed boolean byte boundaries must preserve each value")
        }
    }
}

// Text-only map keys are ordered by their canonical encoded nodes, independent of
// insertion order. This covers empty, equal-byte-length, and multibyte UTF-8 keys.
#test
{
    let typeId = expect Guid128.parse("00010203-0405-0607-0809-0a0b0c0d0e0f")
    var first  = Serialization.Value.map()
    expect first.addEntry(expect Serialization.Value.fromText("é"), Serialization.Value.fromU64(5))
    expect first.addEntry(expect Serialization.Value.fromText("z"), Serialization.Value.fromU64(3))
    expect first.addEntry(expect Serialization.Value.fromText(""), Serialization.Value.fromU64(0))
    expect first.addEntry(expect Serialization.Value.fromText("aa"), Serialization.Value.fromU64(4))
    expect first.addEntry(expect Serialization.Value.fromText("a"), Serialization.Value.fromU64(2))

    var second = Serialization.Value.map()
    expect second.addEntry(expect Serialization.Value.fromText("a"), Serialization.Value.fromU64(2))
    expect second.addEntry(expect Serialization.Value.fromText("aa"), Serialization.Value.fromU64(4))
    expect second.addEntry(expect Serialization.Value.fromText(""), Serialization.Value.fromU64(0))
    expect second.addEntry(expect Serialization.Value.fromText("é"), Serialization.Value.fromU64(5))
    expect second.addEntry(expect Serialization.Value.fromText("z"), Serialization.Value.fromU64(3))

    var firstRoot  = expect Serialization.Value.record(typeId, 1)
    var secondRoot = expect Serialization.Value.record(typeId, 1)
    expect firstRoot.addField(1, first)
    expect secondRoot.addField(1, second)
    let firstBytes  = expect Serialization.TagBin.encode(ref firstRoot)
    let secondBytes = expect Serialization.TagBin.encode(ref secondRoot)
    Swag.require(Slice.equals(firstBytes.toSlice(), secondBytes.toSlice()))

    let decoded = expect Serialization.TagBin.decode(firstBytes.toSlice())
    let map     = unwrap decoded.findField(1)
    Swag.require((expect (try map.entry(0)).key.asText()) == "")
    Swag.require((expect (try map.entry(1)).key.asText()) == "a")
    Swag.require((expect (try map.entry(2)).key.asText()) == "z")
    Swag.require((expect (try map.entry(3)).key.asText()) == "aa")
    Swag.require((expect (try map.entry(4)).key.asText()) == "é")
}

// A record inserted in field-ID order stays byte-identical to one needing canonical sort.
#test
{
    let typeId   = expect Guid128.parse("00010203-0405-0607-0809-0a0b0c0d0e0f")
    var sorted   = expect Serialization.Value.record(typeId, 1)
    var unsorted = expect Serialization.Value.record(typeId, 1)
    expect sorted.addField(1, Serialization.Value.fromU64(10))
    expect sorted.addField(2, Serialization.Value.fromU64(20))
    expect sorted.addField(3, Serialization.Value.fromU64(30))
    expect unsorted.addField(3, Serialization.Value.fromU64(30))
    expect unsorted.addField(1, Serialization.Value.fromU64(10))
    expect unsorted.addField(2, Serialization.Value.fromU64(20))
    let sortedBytes   = expect Serialization.TagBin.encode(ref sorted)
    let unsortedBytes = expect Serialization.TagBin.encode(ref unsorted)
    Swag.require(Slice.equals(sortedBytes.toSlice(), unsortedBytes.toSlice()))
}

// Duplicate text keys remain an encoding error on the direct text-key path.
#test
{
    let typeId = expect Guid128.parse("00010203-0405-0607-0809-0a0b0c0d0e0f")
    var map    = Serialization.Value.map()
    expect map.addEntry(expect Serialization.Value.fromText("same"), Serialization.Value.nullValue())
    expect map.addEntry(expect Serialization.Value.fromText("same"), Serialization.Value.nullValue())
    var root = expect Serialization.Value.record(typeId, 1)
    expect root.addField(1, map)
    var outcome: Swag.Error
    discard catch Serialization.TagBin.encode(ref root) into outcome
    let error = outcome.value()
    Swag.require(error is SerializationError and Errors.message(error) == "TagBin map contains duplicate encoded keys")
}

// Generic maps accept heterogeneous Value keys and sort their canonical wire nodes.
#test
{
    let typeId    = expect Guid128.parse("00010203-0405-0607-0809-0a0b0c0d0e0f")
    let keyTypeId = expect Guid128.parse("10111213-1415-1617-1819-1a1b1c1d1e1f")
    var arrayKey  = Serialization.Value.array()
    expect arrayKey.append(Serialization.Value.fromS64(-3))
    var recordKey = expect Serialization.Value.record(keyTypeId, 2)
    expect recordKey.addField(1, Serialization.Value.fromText("record key"))

    var keys: Array!{Serialization.Value}
    keys.add(Serialization.Value.nullValue())
    keys.add(Serialization.Value.fromBool(true))
    keys.add(Serialization.Value.fromS64(-9))
    keys.add(Serialization.Value.fromU64(9))
    keys.add(Serialization.Value.fromF32(cast #bit (f32, 0x7FC0BEEF_u32)))
    keys.add(Serialization.Value.fromF64(-2.5))
    keys.add(expect Serialization.Value.fromText("text key"))
    keys.add(Serialization.Value.fromBytes([0_u8, 0xFE, 0xFF]))
    keys.add(arrayKey)
    keys.add(recordKey)
    keys.add(expect Serialization.Value.extension(keyTypeId, 3, [0xAA_u8, 0xBB]))
    keys.add(expect Serialization.Value.opaque(200, [0xCC_u8, 0xDD]))
    keys.add(Serialization.Value.map())

    var firstMap  = Serialization.Value.map()
    var secondMap = Serialization.Value.map()
    for index in keys.count
    {
        expect firstMap.addEntry(keys[index], Serialization.Value.fromU64(index))
        let reverseIndex = keys.count - index - 1
        expect secondMap.addEntry(keys[reverseIndex], Serialization.Value.fromU64(reverseIndex))
    }

    var firstRoot  = expect Serialization.Value.record(typeId, 1)
    var secondRoot = expect Serialization.Value.record(typeId, 1)
    expect firstRoot.addField(1, firstMap)
    expect secondRoot.addField(1, secondMap)
    let firstBytes  = expect Serialization.TagBin.encode(ref firstRoot)
    let secondBytes = expect Serialization.TagBin.encode(ref secondRoot)
    Swag.require(Slice.equals(firstBytes.toSlice(), secondBytes.toSlice()))

    let decoded = expect Serialization.TagBin.decode(firstBytes.toSlice())
    let map     = unwrap decoded.findField(1)
    Swag.require(map.count() == keys.count)
    let relayed = expect Serialization.TagBin.encode(ref decoded)
    Swag.require(Slice.equals(relayed.toSlice(), firstBytes.toSlice()))
}

// Duplicate non-text keys fail after canonical key encoding.
#test
{
    let typeId = expect Guid128.parse("00010203-0405-0607-0809-0a0b0c0d0e0f")
    var map    = Serialization.Value.map()
    expect map.addEntry(Serialization.Value.fromU64(42), Serialization.Value.nullValue())
    expect map.addEntry(Serialization.Value.fromU64(42), Serialization.Value.fromBool(true))
    var root = expect Serialization.Value.record(typeId, 1)
    expect root.addField(1, map)
    var outcome: Swag.Error
    discard catch Serialization.TagBin.encode(ref root) into outcome
    let error = outcome.value()
    Swag.require(error is SerializationError and Errors.message(error) == "TagBin map contains duplicate encoded keys")
}

// Float map keys use their exact IEEE-754 wire bits, including signed zero and NaN payloads.
#test
{
    let typeId = expect Guid128.parse("00010203-0405-0607-0809-0a0b0c0d0e0f")
    var keys: Array!{Serialization.Value}
    keys.add(Serialization.Value.fromF32(cast #bit (f32, 0x00000000_u32)))
    keys.add(Serialization.Value.fromF32(cast #bit (f32, 0x80000000_u32)))
    keys.add(Serialization.Value.fromF32(cast #bit (f32, 0x7FC0BEEF_u32)))
    keys.add(Serialization.Value.fromF32(cast #bit (f32, 0x7FC0CAFE_u32)))
    keys.add(Serialization.Value.fromF64(cast #bit (f64, 0x0000000000000000_u64)))
    keys.add(Serialization.Value.fromF64(cast #bit (f64, 0x8000000000000000_u64)))
    keys.add(Serialization.Value.fromF64(cast #bit (f64, 0x7FF800000000BEEF_u64)))
    keys.add(Serialization.Value.fromF64(cast #bit (f64, 0x7FF800000000CAFE_u64)))

    var forward = Serialization.Value.map()
    var reverse = Serialization.Value.map()
    for index in keys.count
    {
        expect forward.addEntry(keys[index], Serialization.Value.fromU64(index))
        let reverseIndex = keys.count - index - 1
        expect reverse.addEntry(keys[reverseIndex], Serialization.Value.fromU64(reverseIndex))
    }

    var firstRoot  = expect Serialization.Value.record(typeId, 1)
    var secondRoot = expect Serialization.Value.record(typeId, 1)
    expect firstRoot.addField(1, forward)
    expect secondRoot.addField(1, reverse)
    let encoded = expect Serialization.TagBin.encode(ref firstRoot)
    Swag.require(Slice.equals(encoded.toSlice(), (expect Serialization.TagBin.encode(ref secondRoot)).toSlice()))
    let decoded = expect Serialization.TagBin.decode(encoded.toSlice())
    Swag.require(Slice.equals(encoded.toSlice(), (expect Serialization.TagBin.encode(ref decoded)).toSlice()))
    let decodedMap = unwrap decoded.findField(1)
    Swag.require(decodedMap.count() == keys.count)

    var duplicate = Serialization.Value.map()
    let nanKey    = Serialization.Value.fromF32(cast #bit (f32, 0x7FC0BEEF_u32))
    expect duplicate.addEntry(nanKey, Serialization.Value.nullValue())
    expect duplicate.addEntry(nanKey, Serialization.Value.fromBool(true))
    var duplicateRoot = expect Serialization.Value.record(typeId, 1)
    expect duplicateRoot.addField(1, duplicate)
    var outcome: Swag.Error
    discard catch Serialization.TagBin.encode(ref duplicateRoot) into outcome
    let error = outcome.value()
    Swag.require(error is SerializationError and Errors.message(error) == "TagBin map contains duplicate encoded keys")
}

// Announced container counts are charged before reserving child storage.
#test
{
    // Two null nodes form a valid array body; a zero-byte budget must fail on the
    // announced two-slot reservation before `reserveArrayItems` is reached.
    let arrayNode = tagBinNode(9, [2_u8, 0, 0, 0, 0])
    rejectTagBinValueAllocation(arrayNode.toSlice(), 0)
}

#test
{
    // One null key and one null value form a valid map body and exercise the map-entry
    // reservation budget independently of the array path.
    let mapNode = tagBinNode(10, [1_u8, 0, 0, 0, 0])
    rejectTagBinValueAllocation(mapNode.toSlice(), 0)
}

#test
{
    // A nested record with one valid null field exercises ValueField reservation.
    let typeId = expect Guid128.parse("00010203-0405-0607-0809-0a0b0c0d0e0f")
    var recordPayload: Array!{u8}
    recordPayload.add(typeId.bytes)
    var stream = ByteStream.openWrite(ref recordPayload)
    stream.setPosition(recordPayload.count)
    stream.writeVarint(1)     // Schema version.
    stream.writeVarint(1)     // Field count.
    stream.writeVarint(1)     // Field ID.
    stream.writeVarint(2)     // One complete null node.
    stream.writeBytes([0_u8, 0])
    let recordNode = tagBinNode(11, recordPayload.toSlice())
    rejectTagBinValueAllocation(recordNode.toSlice(), 0)
}

// Decoded string copies share one cumulative budget rather than resetting per node.
#test
{
    var textPayload: Array!{u8}
    textPayload.resize(128)
    for ref byte in textPayload
    {
        deref byte = 0x61
    }

    let textNode = tagBinNode(7, textPayload.toSlice())

    var arrayPayload: Array!{u8}
    var stream = ByteStream.openWrite(ref arrayPayload)
    stream.writeVarint(2)
    stream.writeBytes(textNode.toSlice())
    stream.writeBytes(textNode.toSlice())
    let arrayNode = tagBinNode(9, arrayPayload.toSlice())

    // The limit funds the two Value slots and first copied string, but is one byte
    // short of also funding the second sibling's retained text allocation.
    let slotsCharge = 2_u64 * (2_u64 * #sizeof(Serialization.Value)) + 64
    let textCharge  = 2_u64 * 128 + 64
    rejectTagBinValueAllocation(arrayNode.toSlice(), slotsCharge + 2 * textCharge - 1)
}

#test
{
    // Generic record decoding appends already-canonical field IDs directly, avoiding a
    // duplicate scan for every field in a large record.
    let typeId = expect Guid128.parse("8c9daebf-c0d1-e2f3-0415-263748596a7b")
    var source = expect Serialization.Value.record(typeId, 1)
    for index in 1024
    {
        expect source.addField(cast(u32, index + 1), Serialization.Value.fromU64(index))
    }

    let bytes   = expect Serialization.TagBin.encode(ref source)
    let decoded = expect Serialization.TagBin.decode(bytes.toSlice())
    Swag.require(decoded.count() == 1024)
    let last = expect decoded.field(1023)
    Swag.require(last.id == 1024 and expect last.value.asU64() == 1023)
}
