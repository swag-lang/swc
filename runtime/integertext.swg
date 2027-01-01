#global #[Swag.StrictSafety, Swag.NeverLocks]

// Space for twenty unsigned digits, or a sign and nineteen signed digits, and the terminator.
internal const IntegerTextCapacity = 21

// Writes the decimal text and returns the index of the null terminator.
internal func __writeUnsignedText(buffer: *[IntegerTextCapacity] u8, value: u64)->u64
{
    return writeDecimalDigits((deref buffer)[0 to], 0, value)
}

// Writes the decimal text with a minus sign when needed and returns the terminator index.
internal func __writeSignedText(buffer: *[IntegerTextCapacity] u8, value: s64)->u64
{
    return writeSignedDecimalDigits((deref buffer)[0 to], 0, value)
}

// Writes a signed integer at `start` and returns the index of its null terminator.
//
// The slice must have room from `start` for the sign, digits, and terminator.
internal func writeSignedDecimalDigits(bytes: [..] u8, start: u64, value: s64)->u64
{
    if value >= 0
    {
        return writeDecimalDigits(bytes, start, cast(u64, value))
    }

    // Negating the bits keeps the magnitude of the smallest s64 representable.
    bytes[start] = '-'
    return writeDecimalDigits(bytes, start + 1, 0_u64 - #wrap cast #bit (u64, value))
}

// Writes unsigned digits and a null terminator; the returned index points to the terminator.
// The slice must have room from `start` for every digit and the terminator.
private func writeDecimalDigits(bytes: [..] u8, start, value: u64)->u64
{
    var cursor    = start
    var remaining = value
    for
    {
        let quotient = remaining / 10
        bytes[cursor] = cast(u8, '0') + cast(u8, remaining - quotient * 10)
        cursor        += 1
        remaining     = quotient
        if not remaining
        {
            break
        }
    }

    bytes[cursor] = 0

    // The digits came out lowest first.
    var first = start
    var last  = cursor - 1
    while first < last
    {
        let digit = bytes[first]
        bytes[first] = bytes[last]
        bytes[last]  = digit
        first        += 1
        last         -= 1
    }

    return cursor
}
