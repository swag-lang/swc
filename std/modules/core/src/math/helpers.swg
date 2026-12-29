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
    where never writes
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

// Reads the big-endian integer of type `T` at byte `offset` of `bytes`, which must hold all of it.
#[ConstExpr, Inline]
func readBigEndian!{T}(bytes: [..] const u8, offset: u64)->T
{
    let source = bytes[offset until offset + #sizeof(T)].buffer
    #[Swag.Trusted("The slice above has the bytes of the value, and any bytes make a valid number")]
    {
        return bigEndianToNative(cast([*] const T, source)[0])
    }
}

// Reads the little-endian integer of type `T` at byte `offset` of `bytes`, which must hold all of it.
#[ConstExpr, Inline]
func readLittleEndian!{T}(bytes: [..] const u8, offset: u64)->T
{
    let source = bytes[offset until offset + #sizeof(T)].buffer
    #[Swag.Trusted("The slice above has the bytes of the value, and any bytes make a valid number")]
    {
        return littleEndianToNative(cast([*] const T, source)[0])
    }
}

// Stores `value` at byte `offset` of `bytes` as a big-endian integer. `bytes` must have room for all of it.
#[ConstExpr, Inline]
func writeBigEndian!{T}(bytes: [..] u8, offset: u64, value: T)
{
    let target = bytes[offset until offset + #sizeof(T)].buffer
    #[Swag.Trusted("The slice above has room for the bytes of the value")]
    {
        cast([*] T, target)[0] = nativeToBigEndian(value)
    }
}

// Stores `value` at byte `offset` of `bytes` as a little-endian integer. `bytes` must have room for all of it.
#[ConstExpr, Inline]
func writeLittleEndian!{T}(bytes: [..] u8, offset: u64, value: T)
{
    let target = bytes[offset until offset + #sizeof(T)].buffer
    #[Swag.Trusted("The slice above has room for the bytes of the value")]
    {
        cast([*] T, target)[0] = nativeToLittleEndian(value)
    }
}
