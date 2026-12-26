#global #[Swag.StrictSafety]

using Core.Errors

// Provides a bounded cursor over borrowed bytes or a caller-owned byte array.
//
// A read stream borrows its input slice. A write stream borrows its destination
// array and can reallocate that array while it grows.
public struct ByteStream
{
    internal
    {
        readBuffer: maybe [..] const u8     // Borrowed read-only bytes.
        #[Swag.View]
        writeBuffer: maybe *Array!{u8}     // Borrowed writable destination.
        seek:        u64      // Current byte position.
        eof:         bool     // Whether a read advanced to the end.
    }
}

public impl ByteStream
{
    // Creates a stream that reads the borrowed bytes of `readBuffer`.
    func openRead(readBuffer: [..] const u8)->ByteStream
    {
        var result: #returntype
        result.readBuffer = readBuffer
        return result
    }

    // Creates a stream that writes into the borrowed array `writeBuffer`, growing it as needed.
    func openWrite(writeBuffer: *Array!{u8})->ByteStream
    {
        var result: #returntype
        result.writeBuffer = writeBuffer
        return result
    }

    // Returns the unread bytes from the current position to the end.
    mtd remainingBytes()->[..] const u8 => .bytes()[.seek until]

    // Returns the unread bytes as a borrowed string.
    mtd remainingString()->string => cast(string, .remainingBytes())

    // Returns the total length of the underlying buffer, in bytes.
    #[Swag.Inline]
    mtd const length()->u64 => .writeBuffer ? .writeBuffer.count : (.readBuffer).count

    // Returns the start of the underlying buffer.
    #[Swag.Inline]
    internal mtd data()->[*] const u8
    {
        if .writeBuffer
        {
            return .writeBuffer.storage()
        }

        return .readBuffer.buffer orelse cast([*] const u8, cast(u64, 1))
    }

    // Returns the whole underlying buffer.
    #[Swag.Inline]
    internal mtd bytes()->[..] const u8 => .writeBuffer ? .writeBuffer.toSlice() : .readBuffer orelse []

    // Returns whether [[Core.ByteStream.advance]], [[Core.ByteStream.readU8]], or [[Core.ByteStream.setPosition]] reached the end of the buffer.
    mtd const isEof()->bool => .eof

    // Writes `val`, a number or a struct of numbers, as the host lays it out and advances past it.
    mtd writeNative!{T}(val: T)
        where Slice.isRecordValue(T)
        where ends .writeBuffer.buffer
    {
        Swag.assert(.writeBuffer != null)

        let wb = unwrap .writeBuffer
        .growTo(.seek + #sizeof(T))
        Slice.storeAt(wb.toSlice(), .seek, val)
        .seek += #sizeof(T)
    }

    // Makes the buffer reach `end`, which is past the position, when it is shorter. The caller writes all the bytes from the position to `end`.
    #[Swag.Inline]
    private mtd growTo(end: u64)
        where ends .writeBuffer.buffer
    {
        let wb = unwrap .writeBuffer
        if end > wb.count
        {
            if .seek > wb.count
            {
                wb.resize(.seek)
            }

            #[Swag.Trusted("The new bytes start at the position at the earliest, and each method that calls this writes from there to 'end' before it returns")]
            {
                discard wb.emplaceSlice(end - wb.count)
            }
        }
    }

    private mtd writeSegment(bytes: [..] const u8, sized: bool)
    {
        Swag.assert(.writeBuffer != null)
        let count  = bytes.count
        let prefix = sized ? 4_u64 : 0_u64
        if not count and not prefix
        {
            return
        }

        if prefix > Swag.U64.Max - .seek or count > Swag.U64.Max - .seek - prefix
        {
            Swag.panic("byte stream write exceeds the maximum length", #curlocation)
        }

        let wb           = .writeBuffer
        let source       = bytes.buffer
        let borrowed     = count and wb.buffer and source >= wb.buffer and source < wb.buffer + wb.count
        let sourceOffset = borrowed ? cast(u64, source - wb.buffer) : 0
        let end          = .seek + prefix + count
        .growTo(end)
        let buffer      = wb.toSlice()
        let destination = buffer[.seek until end]
        if borrowed
        {
            Slice.copyOverlapping(destination[prefix until], buffer[sourceOffset until sourceOffset + count])
        }
        else
        {
            Slice.copy(destination[prefix until], bytes)
        }

        // The source may overlap the prefix, so write it after moving the payload.
        if sized
        {
            Math.writeLittleEndian(destination, 0, cast(u32, count))
        }

        .seek = end
    }

    // Writes the bytes of `slice` and advances past them.
    //
    // `slice` may borrow from the destination.
    mtd writeBytes(slice: [..] const u8)
        where ends .writeBuffer.buffer => .writeSegment(slice, sized: false)

    // Reads a value of type `T` laid out as the host stores it, and advances past it.
    //
    // Fails with [[Core.Errors.BadParameterError]] for any other type than a number or a struct of numbers: chosen
    // bytes would make an address, or a value that the type does not have.
    mtd readNative!{T}()->T fail
    {
        #static if not Slice.isRecordValue(T)
        {
            fail BadParameterError{"byte stream native reads require a number or a struct of numbers"}
        }
        else
        {
            let bytes = .bytes()
            if .seek > bytes.count or #sizeof(T) > bytes.count - .seek
            {
                fail OverflowError{"byte stream overflow"}
            }

            let val = Slice.loadAt!{T}(bytes, .seek)
            .seek += #sizeof(T)
            return val
        }
    }

    // Fills `dest` with the next bytes and advances past them.
    //
    // `dest` may overlap the borrowed input.
    mtd readBytes(dest: [..] u8) fail
    {
        if dest.count > .length() - .seek
        {
            fail OverflowError{"byte stream overflow"}
        }

        Slice.copyOverlapping(dest, .bytes()[.seek until .seek + dest.count])
        .seek += dest.count
    }

    // Writes a value of type `T` in little-endian byte order.
    //
    // Use this instead of [[Core.ByteStream.writeNative]] for a persisted or transmitted format,
    // so the bytes do not depend on the architecture that produced them.
    mtd writeLittleEndian!{T}(value: T)
        where ends .writeBuffer.buffer
    {
        .writeNative!{T}(Math.nativeToLittleEndian(value))
    }

    // Reads a little-endian value of type `T`.
    mtd readLittleEndian!{T}()->T fail => Math.littleEndianToNative(try .readNative!{T}())

    // Writes a value of type `T` in big-endian byte order.
    mtd writeBigEndian!{T}(value: T)
        where ends .writeBuffer.buffer
    {
        .writeNative!{T}(Math.nativeToBigEndian(value))
    }

    // Reads a big-endian value of type `T`.
    mtd readBigEndian!{T}()->T fail => Math.bigEndianToNative(try .readNative!{T}())

    // Writes an unsigned value as a LEB128 varint.
    //
    // Seven value bits per byte, low bits first; the high bit of a byte marks a
    // continuation. Values below 128 take a single byte.
    mtd writeVarint(value: u64)
        where ends .writeBuffer.buffer
    {
        let width = Serialization.varintWidth(value)
        let end   = .seek + width
        let bytes = unwrap .writeBuffer
        .growTo(end)
        discard Serialization.putVarint(bytes.toSlice()[.seek until], value)
        .seek = end
    }

    // Reads an unsigned LEB128 varint written by [[Core.ByteStream.writeVarint]].
    //
    // Fails when the stream ends inside the value or the encoding exceeds 64 bits.
    mtd readVarint()->u64 fail
    {
        let bytes = .length() - .seek
        if not bytes
        {
            fail OverflowError{"byte stream overflow"}
        }

        let source = .bytes()[.seek until]
        let first  = source[0]
        if first < 0x80
        {
            .seek += 1
            return first
        }

        let ordinary = Math.min(bytes, 9_u64)
        var result   = cast(u64, first & 0x7F)
        for index in 1 until ordinary
        {
            let byte = source[index]
            result |= cast(u64, byte & 0x7F) << (index * 7)
            if byte < 0x80
            {
                .seek += index + 1
                return result
            }
        }

        .seek += ordinary
        if bytes <= ordinary
        {
            fail OverflowError{"byte stream overflow"}
        }

        let last = source[9]
        .seek += 1

        // At byte ten only bit 63 can carry a payload, and continuation is invalid.
        if last > 1
        {
            fail OverflowError{"varint is too long"}
        }

        return result | (cast(u64, last) << 63)
    }

    // Writes a string as a little-endian `u32` byte count followed by its bytes.
    //
    // This is the framing [[Core.ByteStream.readSizedString]] expects. The count is a byte count,
    // not a character count. `value` may borrow from the destination.
    // Panics when `value` exceeds the maximum encodable byte count.
    mtd writeSizedString(value: string)
        where ends .writeBuffer.buffer
    {
        if value.count > Swag.U32.Max
        {
            Swag.panic("sized string exceeds the 32-bit byte-count limit", #curlocation)
        }

        .writeSegment(cast([..] const u8, value), sized: true)
    }

    // Reads a string written by [[Core.ByteStream.writeSizedString]].
    //
    // Fails when the stored byte count exceeds `maxLength` or the remaining
    // bytes, so a corrupted or hostile input cannot request a huge allocation.
    mtd readSizedString(maxLength: u64 = Swag.U32.Max)->String fail
    {
        const PrefixSize = #sizeof(u32)
        let remaining = .length() - .seek
        if remaining < PrefixSize
        {
            fail OverflowError{"byte stream overflow"}
        }

        let source = .bytes()[.seek until]
        let count  = cast(u64, Math.readLittleEndian!{u32}(source, 0))
        .seek += PrefixSize
        if count > maxLength
        {
            fail OverflowError{"sized string is too long"}
        }

        if count > remaining - PrefixSize
        {
            fail OverflowError{"sized string is longer than the remaining input"}
        }

        .seek += count
        return String.from(cast(string, source[PrefixSize until PrefixSize + count]))
    }

    // Reads one byte and advances past it, or returns zero at the end of the buffer.
    mtd readU8()->u8
    {
        let c = .peekU8()
        .advance()
        return c
    }

    // Returns the byte at the current position without consuming it, or zero at the end of the buffer.
    mtd peekU8()->u8
    {
        if .seek >= .length()
        {
            return 0
        }

        return .bytes()[.seek]
    }

    // Advances by `count` bytes, clamping at the end of the buffer.
    #[Swag.Inline]
    mtd advance(count: u64 = 1)
    {
        let len = .length()
        if count >= len - .seek
        {
            .seek = len
            .eof  = true
            return
        }

        .seek += count
    }

    // Sets the absolute byte position.
    #[Swag.Inline]
    mtd setPosition(position: u64)
    {
        let len = .length()
        Swag.assert(position <= len)
        .seek = position
        .eof  = .seek >= len
    }

    // Returns the current absolute byte position.
    #[Swag.Inline]
    mtd const position()->u64 => .seek
}
