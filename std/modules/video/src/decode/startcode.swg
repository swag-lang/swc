//! Format: Start codes of the MPEG family, `00 00 01` and the byte that tells what follows.
//! Supported: Bytes in memory.
//! Not supported: The zeros that may come before a start code, which belong to nothing.
//! Role: This file finds where start codes are, for every codec and stream that uses them.
//
#global #[Swag.StrictSafety]
#global internal

using Core

// Returns the offset of the first `00 00 01` at or after `at`, or the size of `bytes`.
func findStartCodePrefix(bytes: [..] const u8, at: u64)->u64
{
    const PrefixSize = 3_u64
    if at >= bytes.count or bytes.count - at < PrefixSize
    {
        return bytes.count
    }

    // Most callers stand on a code already.
    if bytes[at] == 0 and bytes[at + 1] == 0 and bytes[at + 2] == 1
    {
        return at
    }

    const Lanes = #sizeof(Math.Simd.U8x16)
    let zero  = Math.Simd.splat(0_u8)
    let one   = Math.Simd.splat(1_u8)
    var index = at + 1
    while bytes.count - index >= Lanes + PrefixSize - 1
    {
        let first  = Slice.loadAt!{Math.Simd.U8x16}(bytes, index) == zero
        let second = Slice.loadAt!{Math.Simd.U8x16}(bytes, index + 1) == zero
        let third  = Slice.loadAt!{Math.Simd.U8x16}(bytes, index + 2) == one
        let mask   = Math.Simd.bitmask(first & second & third)
        if mask
        {
            return index + Math.trailingZeros(mask)
        }

        index += Lanes
    }

    while bytes.count - index >= PrefixSize
    {
        if bytes[index] == 0 and bytes[index + 1] == 0 and bytes[index + 2] == 1
        {
            return index
        }

        index += 1
    }

    return bytes.count
}

// Returns the offset of the first start code at or after `at`, with the byte that tells what it is, or the size
// of `bytes`.
func nextStartCode(bytes: [..] const u8, at: u64)->u64
{
    // A prefix without its last byte can only be the end of `bytes`.
    let found = findStartCodePrefix(bytes, at)
    return bytes.count - found > 3 ? found : bytes.count
}
