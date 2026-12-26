//! Format: JPEG XL embedded ICC profile compression.
//! Role: Writes byte-exact ICC profiles using a shared prefix code and header prediction.

#global #[Swag.StrictSafety]
#global namespace Jxl
#global private

using Swag, Core, Core.Errors

struct ProfileCodebook
{
    lengths:  [256] u8
    prefixes: [256] u16
    alphabet: u32
}

#[Swag.Inline]
func takeProfileNode(weights: [..] const u32, leaves: [..] const u16, leaf, merged: *u32, leafCount, next: u32)->u32
{
    if deref leaf < leafCount and (deref merged == next or weights[leaves[deref leaf]] <= weights[deref merged])
    {
        let node = leaves[deref leaf]
        deref leaf += 1
        return node
    }

    let node = deref merged
    deref merged += 1
    return node
}

func profileCodebook(source: [..] const u8)->ProfileCodebook
{
    const Symbols = 256_u32
    const Nodes   = 2 * Symbols - 1
    var weights: [Nodes] u32
    var parents: [Nodes] u16
    var leaves:  [Symbols] u16
    weights[0] = 1
    weights[1] = 1
    for value in source
    {
        weights[value] += 1
    }

    var result:    ProfileCodebook
    var leafCount: u32

    // Sort only the symbols present in this profile. Merged weights form a second sorted queue.
    for i in Symbols where weights[i]
    {
        var index = leafCount
        while index and weights[leaves[index - 1]] > weights[i]
        {
            leaves[index] = leaves[index - 1]
            index         -= 1
        }

        leaves[index]   = cast(u16, i)
        leafCount       += 1
        result.alphabet = i + 1
    }

    let root       = Symbols + leafCount - 2
    var readLeaf: u32
    var readMerged = Symbols
    for next in Symbols to root
    {
        let a = takeProfileNode(weights[0 to], leaves[0 to], ref readLeaf, ref readMerged, leafCount, next)
        let b = takeProfileNode(weights[0 to], leaves[0 to], ref readLeaf, ref readMerged, leafCount, next)
        weights[next] = weights[a] + weights[b]
        parents[a]    = cast(u16, next)
        parents[b]    = cast(u16, next)
    }

    var maximum: u32
    for symbol in leaves[until leafCount]
    {
        var at = cast(u32, symbol)
        var length: u8
        while at != root
        {
            at     = parents[at]
            length += 1
        }

        result.lengths[symbol] = length
        maximum = Math.max(maximum, length)
    }

    if maximum > MaximumPrefixBits
    {
        result.alphabet = Symbols
        for i in Symbols
        {
            result.lengths[i] = 8
        }
    }

    var counts: [MaximumPrefixBits + 1] u32
    for length in result.lengths where length
    {
        counts[length] += 1
    }

    var codes: [MaximumPrefixBits + 1] u32
    for i in 1 until codes.count
    {
        codes[i] = (codes[i - 1] + counts[i - 1]) << 1
    }

    for length, symbol in result.lengths where length
    {
        result.prefixes[symbol] = Math.reverse(cast(u16, codes[length])) >> (16 - length)
        codes[length] += 1
    }

    return result
}

func appendByteInteger(output: *Array!{u8}, value: u32)
{
    var remaining = value
    while remaining >= 128
    {
        output.add(cast(u8, remaining & 0x7F) | 128)
        remaining >>= 7
    }

    output.add(cast(u8, remaining))
}

func predictProfile(profile: [..] const u8)->Array!{u8}
{
    var bytes: Array!{u8}
    bytes.reserve(profile.count + 16)
    appendByteInteger(ref bytes, cast(u32, profile.count))
    let payload   = cast(u32, profile.count - 128)
    let sizeBytes = (32 - Math.leadingZeros(payload) + 6) / 7
    appendByteInteger(ref bytes, 2 + sizeBytes)
    bytes.add(0)     // Literal tag directory.
    bytes.add(1)     // Insert the complete body following the fixed header.
    appendByteInteger(ref bytes, payload)
    var prediction = prepareIccHeader(cast(u32, profile.count))
    for i in IccHeaderPrediction.count
    {
        updateIccHeader(ref prediction, profile, i)
        bytes.add(cast(u8, cast(s32, profile[i]) - prediction[i]))
    }

    bytes.add(profile[128 to])
    return #move bytes
}

func writeProfileLength(output: *BitOutput, value: u32)
{
    if value <= 16
    {
        output.put(2, 1)
        output.put(4, value - 1)
    }
    else if value <= 272
    {
        output.put(2, 2)
        output.put(8, value - 17)
    }
    else
    {
        output.put(2, 3)
        output.put(12, value & 4095)
        var rest = value >> 12
        while rest
        {
            output.put(1, 1)
            output.put(8, rest & 255)
            rest >>= 8
        }

        output.put(1, 0)
    }
}

internal func writeIcc(output: *BitOutput, profile: [..] const u8) fail
    where ends output.bytes
{
    if profile.count < 132 or
       profile.count > MaxProfileBytes - 16 or
       boxWord(profile[36 to ]) != 0x61637370
    {
        fail UnsupportedFormatError{"JPEG XL output requires a bounded ICC profile header"}
    }

    let encoded = predictProfile(profile)
    let code    = profileCodebook(encoded.toSlice())
    writeProfileLength(output, cast(u32, encoded.count))
    output.put(1, 0)     // No LZ77 for profile bytes.
    output.put(1, 1)     // All byte contexts use this histogram.
    output.put(2, 0)
    output.put(1, 1)     // Prefix coding with one token for each byte.
    output.put(4, 8)
    output.put(8, 0)     // Zero high and low bits in the hybrid configuration.
    output.variable(code.alphabet - 1)
    output.put(2, 0)
    for symbol in LengthOrder
    {
        output.put(2, cast(u32, symbol < 16))
    }

    for length in code.lengths[until code.alphabet]
    {
        output.put(4, cast(u32, Math.reverse(cast(u16, length))) >> 12)
    }

    for value in encoded
    {
        output.put(code.lengths[value], code.prefixes[value])
    }
}
