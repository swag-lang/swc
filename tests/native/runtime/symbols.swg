#global private

using Swag

func writeDebugU32(bytes: [..] u8, offset: u32, value: u32)
{
    for index in 4
    {
        bytes[offset + index] = cast(u8, ((value >> (index * 8)) & 0xFF))
    }
}

func validDebugTable()->[64] u8
{
    var bytes: #returntype
    writeDebugU32(bytes, 0, 0x4244_5753)
    writeDebugU32(bytes, 4, 1)
    writeDebugU32(bytes, 8, 1)
    writeDebugU32(bytes, 12, 36)
    writeDebugU32(bytes, 16, 0x1000)
    writeDebugU32(bytes, 20, 16)
    writeDebugU32(bytes, 24, 36)
    writeDebugU32(bytes, 28, 41)
    writeDebugU32(bytes, 32, 12)
    Swag.memcpy(ref bytes[36], "name\0file.swg\0".buffer, 14)
    return bytes
}

func symbolizationFixture()->u32 => 7

#test
{
    var invalid: Swag.AtomicValue!{u32}
    parallel for |ref invalid| 64
    {
        let symbol = Swag.symbolizeStackAddress(cast(*void, ref symbolizationFixture))
        if symbol.found and not symbol.name.count
        {
            invalid.add(1)
        }
    }

    Swag.require(invalid.load() == 0)
}

#test
{
    var bytes = validDebugTable()
    Swag.require(Swag.validateDebugSection(ref bytes[0], bytes.count))
    var value = ""
    Swag.require(Swag.readDebugString(ref bytes[0], bytes.count, 36, 36, ref value) and value == "name")
    Swag.require(Swag.readDebugString(ref bytes[0], bytes.count, 36, 0, ref value) and value == "")

    writeDebugU32(bytes, 8, Swag.U32.Max)
    Swag.require(not Swag.validateDebugSection(ref bytes[0], bytes.count))

    bytes = validDebugTable()
    writeDebugU32(bytes, 24, 20)
    Swag.require(not Swag.validateDebugSection(ref bytes[0], bytes.count))

    bytes = validDebugTable()
    writeDebugU32(bytes, 16, 0xFFFF_FFF0)
    writeDebugU32(bytes, 20, 0x30)
    Swag.require(not Swag.validateDebugSection(ref bytes[0], bytes.count))

    bytes = validDebugTable()
    writeDebugU32(bytes, 24, 63)
    bytes[63] = 'x'
    Swag.require(not Swag.readDebugString(ref bytes[0], bytes.count, 36, 63, ref value))
}

#test
{
    let payload: [27] u8 = [
        0xF0, 10,
        0xFF, 3, 16, 112, 120, 24,
        0xC0, 4, 8, 18, 0, 7,
        'o', 'n', 'e', 0, 'f', 'i', 'l', 'e', 0, 't', 'w', 'o', 0]
    var packed: [51] u8
    writeDebugU32(packed, 0, 0x4244_5753)
    writeDebugU32(packed, 4, 5)
    writeDebugU32(packed, 8, 69)
    writeDebugU32(packed, 12, payload.count)
    writeDebugU32(packed, 16, 25)
    writeDebugU32(packed, 20, 2)
    Swag.memcpy(ref packed[24], ref payload[0], payload.count)

    var decoded: [69] u8
    let block = Swag.readCompressedDebugTable(ref packed[0], packed.count)
    Swag.require(block.decodedSize == decoded.count)
    let success = block.decode(ref packed[0], ref decoded[0])
    Swag.require(success and Swag.validateDebugSection(ref decoded[0], decoded.count))
    let startBytes: [4] u8 = [0, 0xFF, 0xFF, 0xFF]
    for byte, index in startBytes
    {
        Swag.require(decoded[16 + index] == byte)
    }
    Swag.require(decoded[36] == 0x20)
    Swag.require(decoded[32] == 12 and decoded[52] == 8)

    var name      = ""
    let foundName = Swag.readDebugString(ref decoded[0], decoded.count, 56, 65, ref name)
    Swag.require(foundName and name == "two")

    // The final entry ends at the string blob. Stop reading continuation bytes at that boundary.
    packed[37] = 0x87
    let malformed = block.decode(ref packed[0], ref decoded[0])
    Swag.require(not malformed)

    writeDebugU32(packed, 12, payload.count + 1)
    let truncated = Swag.readCompressedDebugTable(ref packed[0], packed.count)
    Swag.require(not truncated.decodedSize)
}

// A match can copy an earlier span or repeat bytes it is writing now.
#test
{
    let payload: [20] u8 = [
        0x80, 'a', 'b', 'c', 'd', 'e', 'f', 'g', 'h', 8, 0,
        0x03, 2, 0,
        0x50, '1', '2', '3', '4', '5']
    var packed: [36] u8
    writeDebugU32(packed, 0, 0x4244_5753)
    writeDebugU32(packed, 4, 4)
    writeDebugU32(packed, 8, 24)
    writeDebugU32(packed, 12, payload.count)
    for byte, index in payload
    {
        packed[16 + index] = byte
    }

    var decoded: [24] u8
    let block = Swag.readCompressedDebugTable(ref packed[0], packed.count)
    Swag.require(block.decodedSize == decoded.count)
    let success = block.decode(ref packed[0], ref decoded[0])
    Swag.require(success)
    Swag.require(cast(string, decoded[until decoded.count]) == "abcdefghabcdcdcdcdc12345")
}

// A lookup borrows the table's strings and treats the end address as exclusive.
#test
{
    var bytes = validDebugTable()
    let symbol = Swag.findDebugSymbol(bytes, 1, 0x1000)
    Swag.require(symbol.found and symbol.hasLine and symbol.line == 12)
    Swag.require(symbol.name == "name" and symbol.file == "file.swg")
    Swag.require(symbol.name.buffer == ref bytes[36] and symbol.file.buffer == ref bytes[41])

    Swag.require(Swag.findDebugSymbol(bytes, 1, 0x100F).found)
    Swag.require(not Swag.findDebugSymbol(bytes, 1, 0x1010).found)
    Swag.require(not Swag.findDebugSymbol(bytes[until 16], 1, 0x1000).found)

    writeDebugU32(bytes, 28, 0)
    let noLine = Swag.findDebugSymbol(bytes, 1, 0x1000)
    Swag.require(noLine.found and noLine.name == "name")
    Swag.require(not noLine.hasLine and noLine.file == "" and noLine.line == 0)

    var text = "previous"
    let empty = Swag.readDebugString(ref bytes[0], bytes.count, 36, 40, ref text)
    Swag.require(empty and text == "")
    text = "previous"
    let missing = Swag.readDebugString(ref bytes[0], 0, 0, 1, ref text)
    Swag.require(not missing and text == "previous")
}
