#global public
#global namespace Compress
#global #[Swag.StrictSafety]

// Reads little-endian bit fields from a borrowed byte slice.
//
// Bits are consumed least significant first, as in Deflate. The source slice must remain
// valid until the stream is reset or discarded.
struct BitStream
{
    internal
    {
        stream:     maybe [..] const u8     // Borrowed input bytes.
        curByte:    u64      // Index of the next byte to load into 'codeBuffer'.
        codeBuffer: u64      // Buffered low-order bits.
        numBits:    u8       // Number of buffered bits.
        eof:        bool     // Whether refill reached the end.
    }
}

impl BitStream
{
    // Resets the stream over `buffer`, which it borrows until the next reset.
    mtd reset(buffer: [..] const u8)
        where .stream keeps buffer
    {
        Swag.init(me, 1)
        .stream = buffer
    }

    // Returns the source bytes not yet loaded into the bit buffer, which the stream borrows.
    #[Swag.Inline]
    mtd const remaining()->[..] const u8
        where result from .stream => (unwrap .stream)[.curByte until]

    // Returns the source size in bytes.
    #[Swag.Inline]
    mtd size()->u64 => (.stream).count

    // Returns the index of the next source byte not yet loaded into the bit buffer.
    #[Swag.Inline]
    mtd bytePosition()->u64 => .curByte

    // Returns whether a refill reached the end of the source.
    #[Swag.Inline]
    mtd isEof()->bool => .eof

    // Skips `count` whole source bytes; the bit buffer must be empty.
    mtd advanceBytes(count: u64)
    {
        Swag.assert(.numBits == 0)
        Swag.assert(count <= .size() - .curByte)
        .curByte += count
        .eof     = .curByte == .size()
    }

    // Refills the bit buffer until it holds more than `width` bits, unless the source ends first.
    // `width` must be at most 56 so the slow path can append one full byte to the 64-bit buffer.
    mtd refill(width = 24_u8)
    {
        Swag.assert(width <= 56, "bit refill width exceeds 56 bits")

        // Fast path: a single unaligned 64-bit load refills the buffer to at least
        // 56 bits at once, as long as 8 bytes remain so the load stays in bounds.
        // This avoids the per-byte loop for the bulk of the stream.
        if .numBits <= 56 and .curByte <= (.stream).count and (.stream).count - .curByte >= 8
        {
            .codeBuffer |= Math.readLittleEndian!{u64}(unwrap .stream, .curByte) << #wrap .numBits
            let nbytes = (64 - cast(u64, .numBits)) >> 3
            .curByte += nbytes
            .numBits += cast(u8, (nbytes << 3))

            // Zero any partial high byte brought in above 'numBits' so the invariant
            // "bits at or above numBits are zero" holds (skip when the buffer is full).
            if .numBits != 64
            {
                .codeBuffer &= (1_u64 << .numBits) - 1
            }

            return
        }

        // Slow path: byte-by-byte, used near the end of the stream.
        while .numBits <= width
        {
            // Detect and reset broken state (if buffer was empty and numBits was max)
            if .codeBuffer == 0 and .numBits == cast #bit (u8, -1)
            {
                .numBits = 0
            }

            // If buffer is already full, prevent overflow
            if .codeBuffer >= 1_u64 << .numBits
            {
                .numBits = 255
                return
            }

            // Stop if we reached end of stream
            if .curByte >= (.stream).count
            {
                .eof = true
                return
            }

            // Read next byte and shift it into the buffer
            let stream = unwrap .stream
            let c      = stream[.curByte]
            .curByte    += 1
            .codeBuffer |= cast(u64, c) << .numBits
            .numBits    += 8
        }
    }

    // Returns up to 32 bits without consuming them, refilling the bit buffer when needed.
    //
    // `width` must be at most 32 because the result is a `u32`.
    #[Swag.Inline]
    mtd peekBits(width: u8)->u32
    {
        Swag.assert(width <= 32, "bit width exceeds 32 bits")
        if .numBits < width
        {
            .refill()
        }

        return cast(u32, (.codeBuffer & ((1_u64 << width) - 1)))
    }

    // Returns the next `width` bits without consuming them; the bit buffer must already hold them.
    //
    // `width` must be at most 32 because the result is a `u32`.
    mtd peekBitsUnchecked(width: u8)->u32
    {
        Swag.assert(width <= 32, "bit width exceeds 32 bits")
        Swag.assert(.numBits >= width)
        return cast(u32, (.codeBuffer & ((1_u64 << width) - 1)))
    }

    // Reads and consumes the next `width` bits, refilling the bit buffer when needed.
    #[Swag.Inline]
    mtd readBits(width: u8)->u32
    {
        let k = .peekBits(width)
        .consumeBits(width)
        return k
    }

    // Reads and consumes the next `width` bits, which the bit buffer must already hold.
    mtd readBitsUnchecked(width: u8)->u32
    {
        let k = .peekBitsUnchecked(width)
        .consumeBits(width)
        return k
    }

    // Discards the next `width` buffered bits.
    #[Swag.Inline]
    mtd consumeBits(width: u8)
    {
        .codeBuffer >>= width
        .numBits    -= #wrap width
    }

    // Discards the buffered bits up to the next byte boundary.
    #[Swag.Inline]
    mtd discardToNextByte()
    {
        .consumeBits(cast(u8, .numBits) & 7)
    }

    // Gives the whole bytes held in the bit buffer back to the source.
    //
    // The buffer must hold a whole number of bytes. Reading then resumes at the first byte
    // not yet consumed, which [[Core.Compress.BitStream.remaining]] starts with.
    mtd revert()
    {
        Swag.assert(not (.numBits & 7))     // Must be aligned
        .curByte    -= .numBits / 8
        .numBits    = 0
        .codeBuffer = 0
    }

    // Fills `dest` with the next bytes, which it consumes.
    mtd readBytes(dest: [..] u8)
    {
        for i in dest.count
        {
            dest[i] = cast(u8, .readBits(8))
        }
    }

    // Reads and consumes the next four bytes into `dest`, which has four bytes, in stream order.
    mtd read32(dest: [..] u8)
    {
        Swag.assert(dest.count == 4)
        .readBytes(dest)
    }

    // Reads and consumes the next four bytes as a big-endian 32-bit value stored in `dest`, which has four bytes, in native byte order.
    mtd read32Be(dest: [..] u8)
    {
        Swag.assert(dest.count == 4)
        for i in 4
        {
            dest[BIG_ENDIAN ? i : 3 - i] = cast(u8, .readBits(8))
        }
    }
}
