#global #[Swag.StrictSafety]

#global internal

using Swag, Core

// A TIFF directory entry: tag, field type, value count, then the inline value or its offset.
alias TiffEntry = [4] u32

// Reports whether the value field of `entry` holds one SHORT, which fills only its first two bytes.
private func isInlineShort(entry: TiffEntry)->bool => entry[1] == 3 and entry[2] == 1

// Appends a little-endian directory entry.
func writeLittleTiffEntry(writer: *ByteStream, tag, kind: u16, count, value: u32)
    where ends writer.writeBuffer.buffer
{
    writer.writeLittleEndian(tag)
    writer.writeLittleEndian(kind)
    writer.writeLittleEndian(count)
    writer.writeLittleEndian(value)
}

// Appends a big-endian directory entry, moving a single SHORT to the front of the value field.
func writeBigTiffEntry(writer: *ByteStream, tag, kind: u16, count, value: u32)
    where ends writer.writeBuffer.buffer
{
    writer.writeBigEndian(tag)
    writer.writeBigEndian(kind)
    writer.writeBigEndian(count)
    writer.writeBigEndian(isInlineShort([tag, kind, count, value]) ? value << 16 : value)
}

// Stores the `size` low bytes of `value` at `offset`.
func putTiffNumber(bytes: [..] u8, offset, size: u64, value: u32, littleEndian: bool)
{
    for index in size
    {
        bytes[offset + index] = Math.byteAt(value, littleEndian ? index : size - index - 1)
    }
}

// Stores one directory entry at `offset`.
func putTiffEntry(bytes: [..] u8, offset: u64, entry: TiffEntry, littleEndian: bool)
{
    putTiffNumber(bytes, offset, 2, entry[0], littleEndian)
    putTiffNumber(bytes, offset + 2, 2, entry[1], littleEndian)
    putTiffNumber(bytes, offset + 4, 4, entry[2], littleEndian)
    putTiffNumber(bytes, offset + 8, isInlineShort(entry) ? 2 : 4, entry[3], littleEndian)
}

// Stores a whole directory at `offset`: its entry count, its entries, then the offset of the `next` one.
func putTiffDirectory(bytes: [..] u8, offset: u64, entries: [..] const TiffEntry, next: u32, littleEndian: bool)
{
    putTiffNumber(bytes, offset, 2, cast(u32, entries.count), littleEndian)
    for entry, index in entries
    {
        putTiffEntry(bytes, offset + 2 + index * 12, entry, littleEndian)
    }

    putTiffNumber(bytes, offset + 2 + entries.count * 12, 4, next, littleEndian)
}
