#global #[Swag.StrictSafety, Swag.NeverLocks]
#global export
#global namespace Slice

using Math

private func findByte(values: [..] const u8, value: u8)->u64
{
    const VectorSize = #sizeof(Simd.U8x16)
    let count  = values.count
    let needle = Simd.splat(value)
    var offset = 0_u64
    while count - offset >= 4 * VectorSize
    {
        let matches0 = Simd.bitmask(loadAt!{Simd.U8x16}(values, offset) == needle)
        let matches1 = Simd.bitmask(loadAt!{Simd.U8x16}(values, offset + VectorSize) == needle)
        let matches2 = Simd.bitmask(loadAt!{Simd.U8x16}(values, offset + 2 * VectorSize) == needle)
        let matches3 = Simd.bitmask(loadAt!{Simd.U8x16}(values, offset + 3 * VectorSize) == needle)

        if matches0
        {
            return offset + Math.trailingZeros(matches0)
        }

        if matches1
        {
            return offset + VectorSize + Math.trailingZeros(matches1)
        }

        if matches2
        {
            return offset + 2 * VectorSize + Math.trailingZeros(matches2)
        }

        if matches3
        {
            return offset + 3 * VectorSize + Math.trailingZeros(matches3)
        }

        offset += 4 * VectorSize
    }

    // Finish with whole vectors, then individual bytes.
    while count - offset >= VectorSize
    {
        let matches = Simd.bitmask(loadAt!{Simd.U8x16}(values, offset) == needle)
        if matches
        {
            return offset + Math.trailingZeros(matches)
        }

        offset += VectorSize
    }

    while offset < count
    {
        if values[offset] == value
        {
            return offset
        }

        offset += 1
    }

    return Swag.U64.Max
}

#[Swag.Inline]
private func verifyByteCandidates(values, subslice: [..] const u8, baseOffset: u64, candidateMask: u32)->u64
{
    var mask = candidateMask
    while mask
    {
        let offset = baseOffset + Math.trailingZeros(mask)
        if equals(values[offset until offset + subslice.count], subslice)
        {
            return offset
        }

        mask &= mask - 1
    }

    return Swag.U64.Max
}

// Returns the index of an element equal to `value` in a slice sorted in ascending order.
//
// The search is binary, so it takes logarithmic time. When several elements equal `value`, the
// index of any one of them is returned. Returns `Swag.U64.Max` when `value` is absent.
func findSorted!{T, V}(values: maybe [..] const T, value: V)->u64
{
    var lower = 0_u64
    var upper = values.count
    if not upper
    {
        return Swag.U64.Max
    }

    let vals = unwrap values

    while lower < upper
    {
        let mid = lower + (upper - lower) / 2

        let res = vals[mid] <=> value
        if res == 0
        {
            return mid
        }

        if res < 0
        {
            lower = mid + 1
        }
        else
        {
            upper = mid
        }
    }

    return Swag.U64.Max
}

// Returns the index of the first element equal to `value`.
//
// The search is linear, so the slice does not have to be sorted. Returns `Swag.U64.Max` when
// `value` is absent.
func findLinear(values: maybe [..] const u8, value: u8)->u64
{
    let count = values.count
    if not count
    {
        return Swag.U64.Max
    }

    return findByte(unwrap values, value)
}

// Returns the first index whose element equals `value` using its `==` operator.
func findLinear!{T, V}(values: maybe [..] const T, value: V)->u64
{
    for ref v, i in values where deref v == value
    {
        return i
    }

    return Swag.U64.Max
}

// Returns the index where `subslice` first occurs in `values`, or `Swag.U64.Max` when it is absent.
//
// An empty `subslice` occurs at index 0.
func findSubslice(values, subslice: [..] const u8)->u64
{
    let valueCount = values.count
    let subCount   = subslice.count
    if not subCount
    {
        return 0
    }

    if subCount > valueCount
    {
        return Swag.U64.Max
    }

    if subCount == 1
    {
        return findByte(values, subslice[0])
    }

    // A start is a candidate only when both its first and its last byte match. Testing the
    // pair rejects most starts that share the first byte alone, which in text is frequent.
    const VectorSize = #sizeof(Simd.U8x16)
    let lastByte       = subCount - 1
    let candidateCount = valueCount - lastByte
    let firstNeedle    = Simd.splat(subslice[0])
    let lastNeedle     = Simd.splat(subslice[lastByte])
    var offset         = 0_u64
    while candidateCount - offset >= VectorSize
    {
        let firstMatches = loadAt!{Simd.U8x16}(values, offset) == firstNeedle
        let lastMatches  = loadAt!{Simd.U8x16}(values, offset + lastByte) == lastNeedle
        let mask         = Simd.bitmask(firstMatches & lastMatches)
        if mask
        {
            let result = verifyByteCandidates(values, subslice, offset, mask)
            if result != Swag.U64.Max
            {
                return result
            }
        }

        offset += VectorSize
    }

    while offset < candidateCount
    {
        if values[offset] == subslice[0] and
           values[offset + lastByte] == subslice[lastByte] and
           equals(values[offset until offset + subCount], subslice)
        {
            return offset
        }

        offset += 1
    }

    return Swag.U64.Max
}

// Returns the first index where the element sequence occurs, or [[Swag.U64.Max]] when absent.
//
// An empty `subslice` occurs at index 0.
func findSubslice!{T}(values: [..] const T, subslice: [..] const T)->u64
{
    if not subslice.count
    {
        return 0
    }

    if subslice.count > values.count
    {
        return Swag.U64.Max
    }

    for start in 0 to values.count - subslice.count
        where equals(values[start until start + subslice.count], subslice)
    {
        return start
    }

    return Swag.U64.Max
}

// Returns whether a slice sorted in ascending order contains `value`.
//
// The search is binary, so it takes logarithmic time.
#[Swag.ConstExpr]
func containsSorted!{T, V}(values: maybe [..] const T, value: V)->bool => findSorted(values, value) != Swag.U64.Max

// Returns whether the slice contains `value`.
#[Swag.ConstExpr]
func contains(values: maybe [..] const u8, value: u8)->bool => findLinear(values, value) != Swag.U64.Max

#[Swag.ConstExpr]
func contains!{T, V}(values: maybe [..] const T, value: V)->bool
{
    for v in values where v == value
    {
        return true
    }

    return false
}

// Returns whether two values are equal, the way '==' compares a member of their type.
//
// '==' between two SIMD vectors answers one mask per lane, so whole vectors compare their bytes, as
// they do inside a struct.
#[Swag.ConstExpr]
internal func equalValues!{T}(left, right: T)->bool
{
    #static if #typeof(#type T).kind == .Simd
    {
        return Memory.compare(ref left, ref right, #sizeof(T)) == 0
    }
    else
    {
        return left == right
    }
}

// Returns whether two slices have the same length and equal elements.
#[Swag.ConstExpr]
func equals(dst, src: maybe [..] const u8)->bool
{
    if dst.count != src.count
    {
        return false
    }

    if not dst.count
    {
        return true
    }

    #[Swag.Trusted("The two slices have the same count of bytes")]
    {
        return Memory.compare(dst!.buffer, src!.buffer, dst.count) == 0
    }
}

#[Swag.ConstExpr]
func equals!{T}(dst, src: maybe [..] const T)->bool
{
    if dst.count != src.count
    {
        return false
    }

    if not dst.count
    {
        return true
    }

    let dstn = unwrap dst
    let srcn = unwrap src
    for i in dstn.count where not equalValues(dstn[i], srcn[i])
    {
        return false
    }

    return true
}
