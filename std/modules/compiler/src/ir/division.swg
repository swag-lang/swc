#global #[Swag.StrictSafety]
#global internal

// Tells how to divide by a constant: multiply by `factor`, keep the high half and shift it right.
struct DivisionMagic
{
    factor:   u64
    shift:    u8
    needsAdd: bool     // The factor has one more bit than a register
}

// Finds the scaled inverse of the unsigned `divisor`, over integers of `bits` bits.
//
// See Hacker's Delight, chapter 10.
func unsignedMagic(divisor: u64, bits: u32)->DivisionMagic
{
    let mask     = Swag.U64.Max >> (64 - bits)
    let half     = 1_u64 << (bits - 1)
    let limit    = mask - ((mask - #wrap divisor + #wrap 1) & mask) % divisor
    var needsAdd = false
    var p        = bits - 1
    var q1       = half / limit
    var r1       = half - q1 * limit
    var q2       = (half - 1) / divisor
    var r2       = (half - 1) - q2 * divisor
    for
    {
        p += 1
        if r1 >= limit - r1
        {
            q1 = (q1 * #wrap 2 + #wrap 1) & mask
            r1 = (r1 * #wrap 2 - #wrap limit) & mask
        }
        else
        {
            q1 = (q1 * #wrap 2) & mask
            r1 = r1 * 2
        }

        if r2 + 1 >= divisor - r2
        {
            needsAdd = needsAdd or q2 >= half - 1
            q2       = (q2 * #wrap 2 + #wrap 1) & mask
            r2       = (r2 * #wrap 2 + #wrap 1 - #wrap divisor) & mask
        }
        else
        {
            needsAdd = needsAdd or q2 >= half
            q2       = (q2 * #wrap 2) & mask
            r2       = r2 * 2 + 1
        }

        let delta = divisor - 1 - r2
        if p >= 2 * bits or not (q1 < delta or (q1 == delta and not r1))
        {
            break
        }
    }

    return {(q2 + #wrap 1) & mask, cast(u8, p - bits), needsAdd}
}

// Finds the scaled inverse of the signed `divisor`, given sign-extended to 64 bits.
func signedMagic(divisor: u64, bits: u32)->DivisionMagic
{
    let mask       = Swag.U64.Max >> (64 - bits)
    let half       = 1_u64 << (bits - 1)
    let isNegative = cast #bit(s64, divisor) < 0
    let size       = isNegative ? 0 - #wrap divisor : divisor
    let t          = half + (isNegative ? 1_u64 : 0)
    let limit      = t - 1 - t % size
    var p          = bits - 1
    var q1         = half / limit
    var r1         = half - q1 * limit
    var q2         = half / size
    var r2         = half - q2 * size
    for
    {
        p  += 1
        q1 = (q1 * #wrap 2) & mask
        r1 = (r1 * #wrap 2) & mask
        if r1 >= limit
        {
            q1 += 1
            r1 -= limit
        }

        q2 = (q2 * #wrap 2) & mask
        r2 = (r2 * #wrap 2) & mask
        if r2 >= size
        {
            q2 += 1
            r2 -= size
        }

        let delta = size - r2
        if not (q1 < delta or (q1 == delta and not r1))
        {
            break
        }
    }

    let factor = (q2 + #wrap 1) & mask
    return {(isNegative ? 0 - #wrap factor : factor) & mask, cast(u8, p - bits), false}
}
