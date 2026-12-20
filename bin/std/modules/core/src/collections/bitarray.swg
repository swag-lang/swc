using Swag, Math

// A resizable array of bits, stored 32 to a word.
//
// Each bit reads and writes as a `bool`, where `true` is a set bit. This makes it a compact store
// for a large number of flags, and the bitwise operations work a word, or a vector of words, at a
// time.
public struct BitArray
{
    public allocator: maybe IAllocator     // The allocator used for memory operations.

    public readonly count: u64     // The number of bits in the array.

    private
    {
        #[Swag.Owns]
        buffer:        maybe [*] u32
        capacityBytes: u64
    }
}

private impl BitArray
{
    mtd const wordCount()->u64
    {
        if not .count
        {
            return 0
        }

        var result = .count >> 5
        if result << 5 < .count
        {
            result += 1
        }

        return result
    }

    mtd dataPtr()->[*] u32 => unwrap .buffer

    mtd const constDataPtr()->[*] const u32 => cast([*] const u32, unwrap .buffer)

    // Releases the storage and leaves the array empty; does nothing when nothing is allocated.
    mtd release()
    {
        if not .buffer
        {
            return
        }

        Memory.free(.buffer, .capacityBytes, .allocator)
        .buffer        = null
        .count         = 0
        .capacityBytes = 0
    }

    // Reallocates the storage to `newCapacityBytes` bytes.
    mtd realloc(newCapacityBytes: u64)
    {
        if not .allocator
        {
            .allocator = Swag.getContext().allocator
        }

        .buffer        = cast(maybe [*] u32, Memory.realloc(.buffer, newCapacityBytes, .capacityBytes, .allocator))
        .capacityBytes = newCapacityBytes
    }

    mtd clearUnusedBits()
    {
        let usedBits = .count & 31
        if not usedBits
        {
            return
        }

        let lastWord = .wordCount() - 1
        let mask     = (1_u32 << cast(u32, usedBits)) - 1
        .dataPtr()[lastWord] &= mask
    }
}

public impl BitArray
{
    // Returns the number of bits in the array.
    mtd const opCount()->u64 => .count

    // Returns the number of bits set to `true`.
    mtd const countSetBits()->u64
    {
        if not .count
        {
            return 0
        }

        let buffer = .constDataPtr()
        var result = 0_u64
        for index in .wordCount()
        {
            result += Math.countOnes(buffer[index])
        }

        return result
    }

    // Releases the storage.
    mtd opDrop()
    {
        .release()
    }

    // Gives a copied array its own storage holding the same bits.
    mtd opPostCopy()
    {
        if let sourceBuffer = .buffer
        {
            let bitCount  = .count
            let byteCount = .capacityBytes
            .buffer        = null
            .count         = 0
            .capacityBytes = 0

            .realloc(byteCount)
            .count = bitCount
            Memory.copy(.dataPtr(), sourceBuffer, byteCount)
        }
    }

    // Returns the bit at `index`.
    mtd const opIndex(index: u64)->bool => .get(index)

    // Sets the bit at `index` to `value`.
    mtd opIndexSet(index: u64, value: bool)
    {
        .set(index, value)
    }

    // Replaces the content with one bit per element of `values`.
    mtd opSet(values: [..] const bool)
    {
        .resize(values.count)
        for value, index in values
        {
            .set(index, value)
        }
    }

    // Returns whether both arrays have the same bit count and identical bits.
    mtd const opEquals(other: BitArray)->bool
    {
        if .count != other.count
        {
            return false
        }

        if not .count
        {
            return true
        }

        let buffer      = .constDataPtr()
        let otherBuffer = other.constDataPtr()
        let wordCount   = .wordCount()
        const VectorWords = #sizeof(Simd.U32x4) / #sizeof(u32)
        var offset = 0_u64
        while wordCount - offset >= 4 * VectorWords
        {
            let left  = buffer + offset
            let right = otherBuffer + offset
            if not Simd.allTrue(Simd.load(left) == Simd.load(right)) or
               not Simd.allTrue(Simd.load(left + VectorWords) == Simd.load(right + VectorWords)) or
               not Simd.allTrue(Simd.load(left + 2 * VectorWords) == Simd.load(right + 2 * VectorWords)) or
               not Simd.allTrue(Simd.load(left + 3 * VectorWords) == Simd.load(right + 3 * VectorWords))
            {
                return false
            }

            offset += 4 * VectorWords
        }

        while wordCount - offset >= VectorWords
        {
            if not Simd.allTrue(Simd.load(buffer + offset) == Simd.load(otherBuffer + offset))
            {
                return false
            }

            offset += VectorWords
        }

        while offset < wordCount
        {
            if buffer[offset] != otherBuffer[offset]
            {
                return false
            }

            offset += 1
        }

        return true
    }

    // Visits every bit in order, binding `item` to its value and `index` to its position.
    //
    // Bits are visited by value only.
    #[Macro]
    mtd opVisit!{ptr: bool}(stmt: #code(item: bool, index: u64))
        where not ptr
    {
        if not .count
        {
            return
        }

        let totalWords = .wordCount()
        var countBits  = 0_u64
        let buffer     = unwrap .buffer

        scope(Up)
        for idx in totalWords
        {
            let bitsInWord = Math.min(.count - countBits, 32_u64)
            for bitIndex in bitsInWord
            {
                scope(Down)
                {
                    #inject(stmt,
                            item = cast(bool, (buffer[idx] & (1_u32 << cast(u32, bitIndex)))),
                            index = countBits,
                            break = break to Up,
                            continue = break to Down)
                }

                countBits += 1
            }
        }
    }

    // Sets the number of bits to `bitCount` and every bit to `initialValue`.
    //
    // The previous bits are not preserved. A zero `bitCount` releases the storage. If growth
    // allocation fails, the original count and bits remain unchanged.
    mtd resize(bitCount: u64, initialValue = false)
    {
        if not bitCount
        {
            .release()
            return
        }

        var wordCount = bitCount >> 5
        if wordCount << 5 < bitCount
        {
            wordCount += 1
        }

        let byteCount = wordCount * #sizeof(u32)
        if byteCount != .capacityBytes
        {
            .realloc(byteCount)
        }

        .count = bitCount
        Memory.set(.dataPtr(), initialValue ? 0xFF : 0x00, .capacityBytes)
        .clearUnusedBits()
    }

    // Sets every bit to `value`.
    mtd setAll(value: bool)
    {
        if not .count
        {
            return
        }

        Memory.set(.dataPtr(), value ? 0xFF : 0x00, .capacityBytes)
        .clearUnusedBits()
    }

    // Sets the bit at `index` to `value`.
    mtd set(index: u64, value: bool)
    {
        Swag.assert(index < .count)
        let wordIndex = index >> 5
        let bitIndex  = index - (wordIndex << 5)
        let mask      = 1_u32 << cast(u32, bitIndex)
        let buffer    = .dataPtr()
        if value
        {
            buffer[wordIndex] |= mask
        }
        else
        {
            buffer[wordIndex] &= ~mask
        }
    }

    // Returns the bit at `index`.
    mtd const get(index: u64)->bool
    {
        Swag.assert(index < .count)
        let wordIndex = index >> 5
        let bitIndex  = index - (wordIndex << 5)
        let mask      = 1_u32 << cast(u32, bitIndex)
        return cast(bool, (.constDataPtr()[wordIndex] & mask))
    }

    // Inverts the bit at `index`.
    mtd invert(index: u64)
    {
        Swag.assert(index < .count)
        let wordIndex = index >> 5
        let bitIndex  = index - (wordIndex << 5)
        let mask      = 1_u32 << cast(u32, bitIndex)
        let buffer    = .dataPtr()
        buffer[wordIndex] ^= mask
    }

    // Inverts every bit.
    mtd invert()
    {
        if not .count
        {
            return
        }

        const VectorWords = #sizeof(Simd.U32x4) / #sizeof(u32)
        let buffer = .dataPtr()
        let words  = .wordCount()
        var index  = 0_u64
        while words - index >= VectorWords
        {
            Simd.store(buffer + index, ~Simd.load(buffer + index))
            index += VectorWords
        }

        while index < words
        {
            buffer[index] = ~buffer[index]
            index         += 1
        }

        .clearUnusedBits()
    }

    // Replaces every bit with its AND with the bit at the same index in `other`.
    //
    // Both arrays must have the same bit count.
    mtd andWith(other: BitArray)
    {
        Swag.assert(.count == other.count)
        if not .count
        {
            return
        }

        let buffer      = .dataPtr()
        let otherBuffer = other.constDataPtr()
        const VectorWords = #sizeof(Simd.U32x4) / #sizeof(u32)
        let words = .wordCount()
        var index = 0_u64
        while words - index >= VectorWords
        {
            Simd.store(buffer + index, Simd.load(buffer + index) & Simd.load(otherBuffer + index))
            index += VectorWords
        }

        while index < words
        {
            buffer[index] &= otherBuffer[index]
            index         += 1
        }

        .clearUnusedBits()
    }

    // Replaces every bit with its OR with the bit at the same index in `other`.
    //
    // Both arrays must have the same bit count.
    mtd orWith(other: BitArray)
    {
        Swag.assert(.count == other.count)
        if not .count
        {
            return
        }

        let buffer      = .dataPtr()
        let otherBuffer = other.constDataPtr()
        const VectorWords = #sizeof(Simd.U32x4) / #sizeof(u32)
        let words = .wordCount()
        var index = 0_u64
        while words - index >= VectorWords
        {
            Simd.store(buffer + index, Simd.load(buffer + index) | Simd.load(otherBuffer + index))
            index += VectorWords
        }

        while index < words
        {
            buffer[index] |= otherBuffer[index]
            index         += 1
        }

        .clearUnusedBits()
    }

    // Replaces every bit with its XOR with the bit at the same index in `other`.
    //
    // Both arrays must have the same bit count.
    mtd xorWith(other: BitArray)
    {
        Swag.assert(.count == other.count)
        if not .count
        {
            return
        }

        let buffer      = .dataPtr()
        let otherBuffer = other.constDataPtr()
        const VectorWords = #sizeof(Simd.U32x4) / #sizeof(u32)
        let words = .wordCount()
        var index = 0_u64
        while words - index >= VectorWords
        {
            Simd.store(buffer + index, Simd.load(buffer + index) ^ Simd.load(otherBuffer + index))
            index += VectorWords
        }

        while index < words
        {
            buffer[index] ^= otherBuffer[index]
            index         += 1
        }

        .clearUnusedBits()
    }
}
