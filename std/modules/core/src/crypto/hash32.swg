#global namespace Hash
#global #[Swag.StrictSafety, Swag.NeverLocks]

using Swag

// Lets a type supply its own 32-bit hash to [[Core.Hash.hash32]].
public interface IHash32
{
    // Returns the 32-bit hash of this value.
    mtd const compute()->u32
}

// Returns a 32-bit hash of the bytes in `buffer`.
//
// Tuned for the short keys a hash table actually stores: it reads the buffer in 8-byte chunks,
// overlaps the tail instead of stepping through it, and never reads outside the range.
#[ConstExpr, Safety(.Overflow, false)]
public func hashBytes32(buffer: maybe [..] const u8)->u32
{
    const Mix1  = 0x9E3779B97F4A7C15_u64
    const Mix2  = 0xC2B2AE3D27D4EB4F_u64
    const Final = 0xD6E8FEB86659FD93_u64

    let length = buffer.count
    var result = Mix1 ^ (length * Mix2)

    if length
    {
        let data = unwrap buffer
        if length >= 8
        {
            let end    = length & ~7_u64
            var cursor = 0_u64
            while true
            {
                result ^= Math.readLittleEndian!{u64}(data, cursor)
                result *= Mix2
                result ^= result >> 29
                cursor += 8
                if cursor == end
                {
                    break
                }
            }

            // Re-reading the last 8 bytes is cheaper than a byte loop and stays in bounds
            if length & 7
            {
                result ^= Math.readLittleEndian!{u64}(data, length - 8)
                result *= Mix2
            }
        }
        else if length >= 4
        {
            let head = Math.readLittleEndian!{u32}(data, 0)
            let tail = Math.readLittleEndian!{u32}(data, length - 4)
            result ^= cast(u64, head) | (cast(u64, tail) << 32)
            result *= Mix2
        }
        else
        {
            var packed = cast(u64, data[0])
            packed |= cast(u64, data[length >> 1]) << 8
            packed |= cast(u64, data[length - 1]) << 16
            result ^= packed
            result *= Mix2
        }
    }

    result ^= result >> 32
    result *= Final
    result ^= result >> 29
    return cast(u32, result)
}

#[ConstExpr, Inline, Safety(.Overflow, false)]
internal func hashInteger32!{T}(value: T)->u32
    where Reflection.isInteger(T)
{
    #static if #sizeof(T) == 8
    {
        let hashed = cast #bit (u64, value)
        let folded = cast(u32, hashed) ^ cast(u32, (hashed >> 32))
        return folded * 0x9E3779B1_u32
    }
    else if #sizeof(T) == 4
    {
        return cast #bit (u32, value) * 0x9E3779B1_u32
    }
    else
    {
        return cast(u32, value) * 0x9E3779B1_u32
    }
}

// Returns a 32-bit hash of `value`.
//
// A string hashes its bytes with [[Core.Hash.hashBytes32]]. A struct that implements
// [[Core.Hash.IHash32]] or [[Core.Hash.IHash64]] supplies its own hash; another struct hashes
// its bytes and string fields by content, skipping dynamic identity slots. Integers use a
// multiplicative hash, and other values hash their bits.
#[ConstExpr, Inline, Safety(.Overflow, false)]
public func hash32!{T}(value: T)->u32
{
    #static if Reflection.isString(T)
    {
        // A null string has no bytes to read, so it hashes as the empty string without a test.
        return hashBytes32(value)
    }
    else if Reflection.isStruct(T) and #defined(T.IHash32)
    {
        return T.IHash32.compute(value)
    }
    else if Reflection.isStruct(T) and #defined(T.IHash64)
    {
        return cast(u32, T.IHash64.compute(value))
    }
    else if Reflection.hasDynamicStorage(T) or containsContentString(T)
    {
        return cast(u32, hashDynamicStorage(T, valueBytes(ref value)))
    }
    else if Reflection.isStruct(T) and #sizeof(T) == 8
    {
        return cast(u32, murmur3(Slice.loadAt!{u64}(valueBytes(ref value))))
    }
    else if Reflection.isStruct(T) and #sizeof(T) == 4
    {
        return murmur3(Slice.loadAt!{u32}(valueBytes(ref value)))
    }
    else if Reflection.isStruct(T)
    {
        return hashBytes32(valueBytes(ref value))
    }
    else if Reflection.isFloat(T)
    {
        // IEEE-754 positive and negative zero compare equal, so they must share a hash.
        if value == 0
        {
            return murmur3(0_u32)
        }

        #static if #sizeof(T) == 8
        {
            return cast(u32, murmur3(cast #bit (u64, value)))
        }
        else
        {
            return murmur3(cast #bit (u32, value))
        }
    }
    else if Reflection.isInteger(T)
    {
        return hashInteger32(value)
    }
    else if Reflection.isPointer(T)
    {
        return cast(u32, murmur3(cast(u64, value)))
    }
    else if #sizeof(T) == 8
    {
        return cast(u32, murmur3(cast #bit (u64, value)))
    }
    else if #sizeof(T) == 4
    {
        return murmur3(cast #bit (u32, value))
    }
    else
    {
        return hashBytes32(valueBytes(ref value))
    }
}
