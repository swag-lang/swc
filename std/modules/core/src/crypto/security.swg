#global public
#global namespace Crypto
#global #[Swag.StrictSafety, Swag.NeverLocks]

#[Swag.Inline]
private func compareEdges!{T}(left, right: [..] const u8, offset: u64)->bool
{
    let head = Slice.loadAt!{T}(left) ^ Slice.loadAt!{T}(right)
    let tail = Slice.loadAt!{T}(left, offset) ^ Slice.loadAt!{T}(right, offset)
    return (head | tail) == 0
}

// Compares two byte sequences without data-dependent early exit.
//
// Length remains observable: sequences with different lengths return immediately.
func constantTimeEqual(left, right: [..] const u8)->bool
{
    if left.count != right.count
    {
        return false
    }

    const VectorSize = #sizeof(Math.Simd.U8x16)
    let count = left.count
    if count < VectorSize
    {
        if count <= 2
        {
            if count == 2
            {
                return compareEdges!{u16}(left, right, 0)
            }

            if count
            {
                return left[0] == right[0]
            }

            return true
        }

        if count >= #sizeof(u64)
        {
            return compareEdges!{u64}(left, right, count - #sizeof(u64))
        }

        if count >= #sizeof(u32)
        {
            return compareEdges!{u32}(left, right, count - #sizeof(u32))
        }

        return compareEdges!{u16}(left, right, count - #sizeof(u16))
    }

    if count <= 4 * VectorSize
    {
        var matches = Slice.loadAt!{Math.Simd.U8x16}(left) == Slice.loadAt!{Math.Simd.U8x16}(right)
        if count == VectorSize
        {
            return Math.Simd.allTrue(matches)
        }

        let tail = count - VectorSize
        matches &= Slice.loadAt!{Math.Simd.U8x16}(left, tail) == Slice.loadAt!{Math.Simd.U8x16}(right, tail)
        if count > 2 * VectorSize
        {
            matches &= Slice.loadAt!{Math.Simd.U8x16}(left, VectorSize) == Slice.loadAt!{Math.Simd.U8x16}(right, VectorSize)
        }

        if count > 3 * VectorSize
        {
            matches &= Slice.loadAt!{Math.Simd.U8x16}(left, 2 * VectorSize) == Slice.loadAt!{Math.Simd.U8x16}(right, 2 * VectorSize)
        }

        return Math.Simd.allTrue(matches)
    }

    let zero       = Math.Simd.splat(0_u8)
    var difference = zero
    var offset     = 0_u64
    while count - offset >= 4 * VectorSize
    {
        difference |= Slice.loadAt!{Math.Simd.U8x16}(left, offset) ^ Slice.loadAt!{Math.Simd.U8x16}(right, offset)
        difference |= Slice.loadAt!{Math.Simd.U8x16}(left, offset + VectorSize) ^ Slice.loadAt!{Math.Simd.U8x16}(right, offset + VectorSize)
        difference |= Slice.loadAt!{Math.Simd.U8x16}(left, offset + 2 * VectorSize) ^ Slice.loadAt!{Math.Simd.U8x16}(right, offset + 2 * VectorSize)
        difference |= Slice.loadAt!{Math.Simd.U8x16}(left, offset + 3 * VectorSize) ^ Slice.loadAt!{Math.Simd.U8x16}(right, offset + 3 * VectorSize)
        offset     += 4 * VectorSize
    }

    while count - offset >= VectorSize
    {
        difference |= Slice.loadAt!{Math.Simd.U8x16}(left, offset) ^ Slice.loadAt!{Math.Simd.U8x16}(right, offset)
        offset     += VectorSize
    }

    // Comparing an overlapping full vector covers the final partial vector.
    if offset < count
    {
        let tail = count - VectorSize
        difference |= Slice.loadAt!{Math.Simd.U8x16}(left, tail) ^ Slice.loadAt!{Math.Simd.U8x16}(right, tail)
    }

    return Math.Simd.allTrue(difference == zero)
}

// Overwrites every byte of `value` with zero.
//
// The type holds only numbers, booleans, runes, enumerations, and structs, arrays or vectors of them, and has a zero value. A type that holds
// a pointer, a string, a slice, an `any`, an interface or a function is refused, because the zeros would lose what it owns or refers to: clear
// the buffer that it refers to instead.
//
// Unlike a plain assignment, the write is kept even when `value` is never read again.
#[Swag.Inline]
func secureClear!{T}(value: *T)
    where Slice.holdsOnlyNumbers(T) and Slice.canBeZero(T)
{
    #[Swag.Trusted("The address is the one of a value, so of a slice of one value")]
    {
        secureClear(Swag.makeSlice(value, 1))
    }
}

internal func buffersOverlap(input: [..] const u8, output: [..] u8)->bool
{
    if not input.count or not output.count
    {
        return false
    }

    let source      = cast(u64, input.buffer)
    let destination = cast(u64, output.buffer)
    return source <= destination ? destination - source < input.count : source - destination < output.count
}

internal func partiallyOverlap(input: [..] const u8, output: [..] u8)->bool
{
    return buffersOverlap(input, output) and input.buffer != output.buffer
}

// Fills `buffer` completely from the operating system cryptographic random-number source.
func randomBytes(buffer: [..] u8) fail
{
    var done = 0_u64
    while done < buffer.count
    {
        let chunk = Math.min(buffer.count - done, cast(u64, Swag.U32.Max))
        if not randomFillNative(buffer[done until done + chunk])
        {
            fail Swag.SystemError{"the operating system cryptographic random-number generator failed"}
        }

        done += chunk
    }
}
