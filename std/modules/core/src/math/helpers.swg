#global #[Swag.StrictSafety, Swag.NeverLocks]
#global public
#global namespace Math

using Swag

// Returns `x` clamped to the range [`low`, `up`].
//
// `low` wins when it is greater than `up`.
#[ConstExpr, Inline]
func clamp!{T}(x, low, up: T)->T => Swag.max(Swag.min(x, up), low)

// Returns the middle one of `x`, `y`, and `z`.
#[ConstExpr, Inline]
func median!{T}(x, y, z: T)->T => Swag.max(Swag.min(x, y), Swag.min(Swag.max(x, y), z))

#[ConstExpr, Inline]
{
    // Returns the smaller of `x` and `y`.
    func min!{T}(x, y: T)->T => Swag.min(x, y)

    // Returns the larger of `x` and `y`.
    func max!{T}(x, y: T)->T => Swag.max(x, y)

    // Returns the smallest of `x`, `y`, and `z`.
    func min!{T}(x, y, z: T)->T => Swag.min(Swag.min(x, y), z)

    // Returns the largest of `x`, `y`, and `z`.
    func max!{T}(x, y, z: T)->T => Swag.max(Swag.max(x, y), z)

    // Returns the smallest of `x`, `y`, `z`, and `w`.
    func min!{T}(x, y, z, w: T)->T => Swag.min(Swag.min(Swag.min(x, y), z), w)

    // Returns the largest of `x`, `y`, `z`, and `w`.
    func max!{T}(x, y, z, w: T)->T => Swag.max(Swag.max(Swag.max(x, y), z), w)
}

// Returns the big-endian integer `x` in the byte order of the target.
//
// The value is returned unchanged on a big-endian target and byte-swapped otherwise.
#[ConstExpr, Inline]
func bigEndianToNative!{T}(x: T)->T
{
    #static if BIG_ENDIAN
    {
        return x
    }
    else
    {
        return Math.byteSwap(x)
    }
}

// Returns the integer `x`, in the byte order of the target, as big-endian.
//
// The value is returned unchanged on a big-endian target and byte-swapped otherwise.
#[ConstExpr, Inline]
func nativeToBigEndian!{T}(x: T)->T
{
    #static if BIG_ENDIAN
    {
        return x
    }
    else
    {
        return Math.byteSwap(x)
    }
}

// Returns the little-endian integer `x` in the byte order of the target.
//
// The value is returned unchanged on a little-endian target and byte-swapped otherwise.
#[ConstExpr, Inline]
func littleEndianToNative!{T}(x: T)->T
    where never writes
{
    #static if BIG_ENDIAN
    {
        return Math.byteSwap(x)
    }
    else
    {
        return x
    }
}

// Returns the integer `x`, in the byte order of the target, as little-endian.
//
// The value is returned unchanged on a little-endian target and byte-swapped otherwise.
#[ConstExpr, Inline]
func nativeToLittleEndian!{T}(x: T)->T
{
    #static if BIG_ENDIAN
    {
        return Math.byteSwap(x)
    }
    else
    {
        return x
    }
}

// Reads the big-endian integer of type `T` stored at `source`, which needs no alignment.
#[ConstExpr, Inline, Trusted("The caller has the bytes of the value at this address, which is what the parameter asks")]
func readBigEndian!{T}(source: [*] const u8)->T => bigEndianToNative(cast([*] const T, source)[0])

// Reads the big-endian integer of type `T` at byte `offset` of `bytes`, which must hold all of it.
#[ConstExpr, Inline]
func readBigEndian!{T}(bytes: [..] const u8, offset: u64)->T
    => readBigEndian!{T}(bytes[offset until offset + #sizeof(T)].buffer)

// Reads the little-endian integer of type `T` stored at `source`, which needs no alignment.
#[ConstExpr, Inline, Trusted("The caller has the bytes of the value at this address, which is what the parameter asks")]
func readLittleEndian!{T}(source: [*] const u8)->T
    where never writes => littleEndianToNative(cast([*] const T, source)[0])

// Reads the little-endian integer of type `T` at byte `offset` of `bytes`, which must hold all of it.
#[ConstExpr, Inline]
func readLittleEndian!{T}(bytes: [..] const u8, offset: u64)->T
    => readLittleEndian!{T}(bytes[offset until offset + #sizeof(T)].buffer)

// Stores `value` at byte `offset` of `bytes` as a big-endian integer. `bytes` must have room for all of it.
#[ConstExpr, Inline]
func writeBigEndian!{T}(bytes: [..] u8, offset: u64, value: T)
{
    writeBigEndian!{T}(bytes[offset until offset + #sizeof(T)].buffer, value)
}

// Stores `value` at `target` as a big-endian integer. `target` needs no alignment.
#[ConstExpr, Inline, Trusted("The caller has the bytes of the value at this address, which is what the parameter asks")]
func writeBigEndian!{T}(target: [*] u8, value: T)
{
    cast([*] T, target)[0] = nativeToBigEndian(value)
}

// Stores `value` at byte `offset` of `bytes` as a little-endian integer. `bytes` must have room for all of it.
#[ConstExpr, Inline]
func writeLittleEndian!{T}(bytes: [..] u8, offset: u64, value: T)
{
    writeLittleEndian!{T}(bytes[offset until offset + #sizeof(T)].buffer, value)
}

// Stores `value` at `target` as a little-endian integer. `target` needs no alignment.
#[ConstExpr, Inline, Trusted("The caller has the bytes of the value at this address, which is what the parameter asks")]
func writeLittleEndian!{T}(target: [*] u8, value: T)
{
    cast([*] T, target)[0] = nativeToLittleEndian(value)
}
