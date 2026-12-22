#global namespace Serialization
#global namespace TagBin

using Core.Errors

// Wire primitives shared by the generic value codec, the reflected reader and writer, and the
// fast record path. An integer travels as a varint of seven payload bits per byte, least
// significant first, in its shortest form.

const MaxVarintBytes  = 10_u64
const DocumentMagic   = "SWAGTB2\0"
const DocumentVersion = 2_u16

// Offset in the document header of the payload length, which its checksum follows.
const PayloadLengthOffset = 36_u64

// Returns the number of bytes the varint of `value` takes.
#[Swag.Inline]
func varintWidth(value: u64)->u64
{
    var width     = 1_u64
    var remaining = value >> 7
    while remaining
    {
        width     += 1
        remaining >>= 7
    }

    return width
}

// Writes `value` as a varint at `destination` and returns its width.
#[Swag.Inline]
func putVarint(destination: [*] u8, value: u64)->u64
{
    var current = value
    var width: u64
    while current >= 0x80
    {
        destination[width] = cast(u8, (current & 0x7F) | 0x80)
        width   += 1
        current >>= 7
    }

    destination[width] = cast(u8, current)
    return width + 1
}

// Reads the varint at `cursor` in `bytes` and moves the cursor past it. The cursor does not move
// on failure: when the varint is truncated, exceeds 64 bits, or is not in its shortest form.
func readVarint(bytes: [..] const u8, cursor: *u64)->u64 fail
{
    let buffer = bytes.buffer
    var index  = deref cursor
    if index >= bytes.count
    {
        fail SerializationError{"TagBin varint is truncated"}
    }

    let first = buffer[index]
    index += 1
    if first < 0x80
    {
        deref cursor = index
        return first
    }

    const LastShift = 63_u32
    var value = cast(u64, first & 0x7F)
    var shift = 7_u32
    while shift <= LastShift
    {
        if index >= bytes.count
        {
            fail SerializationError{"TagBin varint is truncated"}
        }

        let byte = buffer[index]
        index += 1
        if shift == LastShift and byte > 1
        {
            break
        }

        value |= cast(u64, byte & 0x7F) << shift
        if byte < 0x80
        {
            if not byte
            {
                fail SerializationError{"TagBin contains a noncanonical varint"}
            }

            deref cursor = index
            return value
        }

        shift += 7
    }

    fail SerializationError{"TagBin varint exceeds u64"}
}

// Maps a signed integer to an unsigned one that stays small when the magnitude is small.
func zigzag(value: s64)->u64
{
    let raw = cast #wrap (u64, value)
    return (raw << 1) ^ (0_u64 - #wrap (raw >> 63))
}

// Reverses [[zigzag]].
#[Swag.NoDoc]
public func unzigzag(code: u64)->s64 => cast(s64, code >> 1) ^ -cast(s64, code & 1)

// Converts a decoded integer to the type of its destination, and fails when it does not fit.
#[Swag.NoDoc]
public func narrow!{T, V}(value: V)->T fail
{
    let result = cast #wrap (T, value)
    if result != value
    {
        fail SerializationError{"TagBin integer does not fit the type of its field"}
    }

    return result
}

// Writes `count` integers as ZigZag varints at `destination`, which holds at least five bytes for
// each, and returns the number of bytes written.
//
// Most integer arrays hold this type, so it has its own loops, narrower than those of [[zigzag]].
func putPackedS32(destination: [*] u8, values: [*] const s32, count: u64)->u64
{
    var used: u64
    for index in count
    {
        let raw  = cast #wrap (u32, values[index])
        let code = (raw << 1) ^ (0_u32 - #wrap (raw >> 31))
        if code < 0x80
        {
            destination[used] = cast(u8, code)
            used += 1
        }
        else if code < 0x4000
        {
            destination[used]     = cast(u8, (code & 0x7F) | 0x80)
            destination[used + 1] = cast(u8, code >> 7)
            used += 2
        }
        else
        {
            used += putVarint(destination + used, code)
        }
    }

    return used
}

// Reads `count` integers written by [[putPackedS32]] at `cursor` and moves the cursor past them.
//
// Codes of one and two bytes dominate. They are read in place while two bytes remain.
func readPackedS32(bytes: [..] const u8, cursor: *u64, values: [*] s32, count: u64) fail
{
    let buffer   = bytes.buffer
    var position = deref cursor
    for index in count
    {
        if position + 1 < bytes.count
        {
            let first = cast(u32, buffer[position])
            if first < 0x80
            {
                values[index] = cast(s32, first >> 1) ^ -cast(s32, first & 1)
                position      += 1
                continue
            }

            let second = cast(u32, buffer[position + 1])
            if second < 0x80 and second != 0
            {
                let code = (first & 0x7F) | (second << 7)
                values[index] = cast(s32, code >> 1) ^ -cast(s32, code & 1)
                position      += 2
                continue
            }
        }

        // `position` stays in a register: only a copy goes by address.
        var next = position
        let code = try readVarint(bytes, ref next)
        position = next
        if code > Swag.U32.Max
        {
            fail SerializationError{"TagBin packed s32 varint exceeds u32"}
        }

        values[index] = cast(s32, unzigzag(code))
    }

    deref cursor = position
}

// Returns the packed array subtype for elements of `type`, or `PackedUnsupported` when an array of
// them travels as a plain sequence of values.
func packedSubtype(type: typeinfo)->u8
{
    let native = Reflection.enumUnderlyingType(type)
    if native == Core.String
    {
        return PackedText
    }

    if native.kind != .Native
    {
        return PackedUnsupported
    }

    switch (assume cast(*const Swag.TypeInfoNative, native)).nativeKind
    {
    case .Bool:                   return PackedBool
    case .S8, .S16, .S32, .S64:   return PackedSigned
    case .U16, .U32, .U64, .Rune: return PackedUnsigned
    case .F32:                    return PackedFloat32
    case .F64:                    return PackedFloat64
    case .String:                 return PackedText

    // Bytes travel as one blob, unless they are the values of an enum.
    case .U8: return Reflection.isEnum(type) ? PackedUnsigned : PackedUnsupported
    default:  return PackedUnsupported
    }
}

// Appends a document header to the empty `output`. [[finishDocument]] completes it.
func beginDocument(output: *Array!{u8}, typeId: Guid128, version: u32)
{
    var header = ByteStream.openWrite(output)
    header.writeBytes(DocumentMagic)
    header.writeLittleEndian(DocumentVersion)
    header.writeLittleEndian(0_u16)
    header.writeLittleEndian(0_u32)
    header.writeBytes(typeId.bytes)
    header.writeLittleEndian(version)
    header.writeLittleEndian(0_u64)
    header.writeLittleEndian(0_u32)
}

// Stores the length and the checksum of the payload that follows the document header.
func finishDocument(output: *Array!{u8})
{
    let payload  = output.toSlice()[HeaderSize to]
    let checksum = Hash.crc32c(payload)
    var header   = ByteStream.openWrite(output)
    header.setPosition(PayloadLengthOffset)
    header.writeLittleEndian(payload.count)
    header.writeLittleEndian(checksum)
}

// Checks the header and the checksum of a complete document, and returns its root type ID and
// schema version. The payload starts after `HeaderSize` bytes.
func readDocumentHeader(bytes: [..] const u8)->{ typeId: Guid128, version: u32 } fail
{
    if bytes.count < HeaderSize or bytes.count > MaxDocumentBytes
    {
        fail SerializationError{"TagBin document length is invalid"}
    }

    if not hasSignature(bytes)
    {
        fail SerializationError{"TagBin magic is invalid"}
    }

    var header = ByteStream.openRead(bytes)
    header.advance(DocumentMagic.count)

    // Minor versions only add to the framing, so any of them reads. No header flag is assigned.
    let major = try header.readLittleEndian!{u16}()
    discard try header.readLittleEndian!{u16}()
    let flags = try header.readLittleEndian!{u32}()
    if major != DocumentVersion or flags
    {
        fail SerializationError{"TagBin version or flags are unsupported"}
    }

    let typeId = readTypeId(header.remainingBytes())
    if typeId.isNull()
    {
        fail SerializationError{"TagBin root type ID cannot be null"}
    }

    header.advance(#sizeof(Guid128))
    let version       = try header.readLittleEndian!{u32}()
    let payloadLength = try header.readLittleEndian!{u64}()
    let checksum      = try header.readLittleEndian!{u32}()
    let payload       = header.remainingBytes()
    if payloadLength != payload.count
    {
        fail SerializationError{"TagBin payload length does not match the document"}
    }

    if Hash.crc32c(payload) != checksum
    {
        fail SerializationError{"TagBin payload checksum does not match"}
    }

    return {typeId, version}
}

// Reads the type ID held by the first bytes of `bytes`, which has enough of them.
func readTypeId(bytes: [..] const u8)->Guid128
{
    var typeId: Guid128
    Memory.copy(ref typeId.bytes, bytes.buffer, #sizeof(Guid128))
    return typeId
}
