#global #[Swag.StrictSafety, Swag.NeverLocks]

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

private const BitWordShift = 5
private const BitsPerWord  = 1_u64 << BitWordShift
private const BitIndexMask = BitsPerWord - 1

private const WordsPerVector = #sizeof(Simd.U32x4) / #sizeof(u32)

#[Inline]
private func bitWordCount(bitCount: u64)->u64
{
    if not bitCount
    {
        return 0
    }

    return ((bitCount - 1) >> BitWordShift) + 1
}

// Loads the vector of words that starts at `index`.
#[Inline]
private func vectorAt(words: [..] const u32, index: u64)->Simd.U32x4 => Slice.loadAt!{Simd.U32x4}(words, index)

#[Inline]
private func maskForBit(index: u64)->u32 => 1_u32 << cast(u32, index & BitIndexMask)

private impl BitArray
{
    mtd const wordCount()->u64 => bitWordCount(.count)

    // Returns the words that hold the bits.
    #[Inline]
    mtd words()->[..] u32
        where result from .buffer => .slots()[until .wordCount()]

    #[Inline]
    mtd const words()->[..] const u32
        where result from .buffer => .slots()[until .wordCount()]

    // Returns all the words of the storage, which can be more than the bits need.
    #[Inline]
    mtd slots()->[..] u32
        where result from .buffer
    {
        #[Swag.Trusted("The two fields are private, and only 'realloc', 'release' and 'opPostCopy' write them, both each time")]
        {
            return Swag.makeSlice(.buffer, .capacityBytes / #sizeof(u32))
        }
    }

    #[Inline]
    mtd const slots()->[..] const u32
        where result from .buffer
    {
        #[Swag.Trusted("The two fields are private, and only 'realloc', 'release' and 'opPostCopy' write them, both each time")]
        {
            return Swag.makeSlice(cast(maybe [*] const u32, .buffer), .capacityBytes / #sizeof(u32))
        }
    }

    // Releases the storage and leaves the array empty; does nothing when nothing is allocated.
    mtd release()
        where ends .buffer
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
        where ends .buffer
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
        let usedBits = .count & BitIndexMask
        if not usedBits
        {
            return
        }

        let lastWord = .wordCount() - 1
        let mask     = (1_u32 << cast(u32, usedBits)) - 1
        .words()[lastWord] &= mask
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

        var result = 0_u64
        for word in .words()
        {
            result += Math.countOnes(word)
        }

        return result
    }

    // Releases the storage.
    mtd opDrop()
        where ends .buffer
        where never writes
    {
        if .buffer
        {
            Memory.free(.buffer, .capacityBytes, .allocator)
        }
    }

    // Gives a copied array its own storage holding the same bits.
    mtd opPostCopy()
        where ends .buffer
    {
        if .buffer
        {
            let source    = .slots()
            let bitCount  = .count
            let byteCount = .capacityBytes
            .buffer        = null
            .count         = 0
            .capacityBytes = 0

            #[Swag.Trusted("The words belong to the array that was copied, and this one has no storage yet that 'realloc' could end")]
            {
                .realloc(byteCount)
                Slice.copy(.slots(), source)
            }

            .count = bitCount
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
        where ends .buffer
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

        let left      = .words()
        let right     = other.words()
        let wordCount = left.count
        var offset    = 0_u64
        while wordCount - offset >= 4 * WordsPerVector
        {
            if not Simd.allTrue(vectorAt(left, offset) == vectorAt(right, offset)) or
               not Simd.allTrue(vectorAt(left, offset + WordsPerVector) == vectorAt(right, offset + WordsPerVector)) or
               not Simd.allTrue(vectorAt(left, offset + 2 * WordsPerVector) == vectorAt(right, offset + 2 * WordsPerVector)) or
               not Simd.allTrue(vectorAt(left, offset + 3 * WordsPerVector) == vectorAt(right, offset + 3 * WordsPerVector))
            {
                return false
            }

            offset += 4 * WordsPerVector
        }

        while wordCount - offset >= WordsPerVector
        {
            if not Simd.allTrue(vectorAt(left, offset) == vectorAt(right, offset))
            {
                return false
            }

            offset += WordsPerVector
        }

        while offset < wordCount
        {
            if left[offset] != right[offset]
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
    mtd const opVisit!{ptr: bool}(stmt: #code(item: bool, index: u64))
        where not ptr
    {
        if not .count
        {
            return
        }

        let totalWords = .wordCount()
        var countBits  = 0_u64
        let words      = .words()

        scope(Up)
        for idx in totalWords
        {
            let bitsInWord = Math.min(.count - countBits, BitsPerWord)
            for bitIndex in bitsInWord
            {
                scope(Down)
                {
                    #inject(stmt,
                            item = cast(bool, (words[idx] & (1_u32 << cast(u32, bitIndex)))),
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
        where ends .buffer
    {
        if not bitCount
        {
            .release()
            return
        }

        let byteCount = bitWordCount(bitCount) * #sizeof(u32)
        if byteCount != .capacityBytes
        {
            .realloc(byteCount)
        }

        .count = bitCount
        Slice.fill(.slots(), initialValue ? Swag.U32.Max : 0_u32)
        .clearUnusedBits()
    }

    // Sets every bit to `value`.
    mtd setAll(value: bool)
    {
        if not .count
        {
            return
        }

        Slice.fill(.slots(), value ? Swag.U32.Max : 0_u32)
        .clearUnusedBits()
    }

    // Sets the bit at `index` to `value`.
    mtd set(index: u64, value: bool)
    {
        Swag.assert(index < .count)
        let wordIndex = index >> BitWordShift
        let mask      = maskForBit(index)
        let words     = .words()
        if value
        {
            words[wordIndex] |= mask
        }
        else
        {
            words[wordIndex] &= ~mask
        }
    }

    // Returns the bit at `index`.
    mtd const get(index: u64)->bool
    {
        Swag.assert(index < .count)
        let wordIndex = index >> BitWordShift
        let mask      = maskForBit(index)
        return cast(bool, (.words()[wordIndex] & mask))
    }

    // Inverts the bit at `index`.
    mtd invert(index: u64)
    {
        Swag.assert(index < .count)
        let wordIndex = index >> BitWordShift
        let mask      = maskForBit(index)
        let words     = .words()
        words[wordIndex] ^= mask
    }

    // Inverts every bit.
    mtd invert()
    {
        if not .count
        {
            return
        }

        let words = .words()
        var index = 0_u64
        while words.count - index >= WordsPerVector
        {
            Slice.storeAt(words, index, ~vectorAt(words, index))
            index += WordsPerVector
        }

        while index < words.count
        {
            words[index] = ~words[index]
            index        += 1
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

        let words      = .words()
        let otherWords = other.words()
        var index      = 0_u64
        while words.count - index >= WordsPerVector
        {
            Slice.storeAt(words, index, vectorAt(words, index) & vectorAt(otherWords, index))
            index += WordsPerVector
        }

        while index < words.count
        {
            words[index] &= otherWords[index]
            index        += 1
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

        let words      = .words()
        let otherWords = other.words()
        var index      = 0_u64
        while words.count - index >= WordsPerVector
        {
            Slice.storeAt(words, index, vectorAt(words, index) | vectorAt(otherWords, index))
            index += WordsPerVector
        }

        while index < words.count
        {
            words[index] |= otherWords[index]
            index        += 1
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

        let words      = .words()
        let otherWords = other.words()
        var index      = 0_u64
        while words.count - index >= WordsPerVector
        {
            Slice.storeAt(words, index, vectorAt(words, index) ^ vectorAt(otherWords, index))
            index += WordsPerVector
        }

        while index < words.count
        {
            words[index] ^= otherWords[index]
            index        += 1
        }

        .clearUnusedBits()
    }
}
