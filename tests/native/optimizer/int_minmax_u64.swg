#global private
using Swag

const SignBoundary = 0x8000_0000_0000_0000_u64

#[Swag.NoInline]
func minU64(values: [*] const u64, count: u64, seed: u64)->u64
{
    var result = seed
    for i in count
    {
        let value = values[i]
        if value < result
        {
            result = value
        }
    }

    return result
}

#[Swag.NoInline]
func maxU64(values: [*] const u64, count: u64, seed: u64)->u64
{
    var result = seed
    for i in count
    {
        let value = values[i]
        if result <= value
        {
            result = value
        }
    }

    return result
}

#[Swag.NoInline]
func minMaxU64(values: [*] const u64, count: u64, low, high: u64)->struct {minimum, maximum: u64}
{
    var minimum = low
    var maximum = high
    for i in count
    {
        let value = values[i]
        if minimum > value
        {
            minimum = value
        }
        if value >= maximum
        {
            maximum = value
        }
    }

    return {minimum: minimum, maximum: maximum}
}

#[Swag.NoInline]
func minU64MaxS64(values: [*] const u64, count: u64, low: u64, high: s64)->struct {minimum: u64, maximum: s64}
{
    var minimum = low
    var maximum = high
    for i in count
    {
        let value = values[i]
        if value < minimum
        {
            minimum = value
        }
        let signedValue = cast #wrap (s64, value)
        if signedValue > maximum
        {
            maximum = signedValue
        }
    }

    return {minimum: minimum, maximum: maximum}
}

#[Swag.NoInline]
func smallerU64(a, b: u64)->u64 => a < b ? a : b

#[Swag.NoInline]
func largerU64(a, b: u64)->u64 => a > b ? a : b

#[Swag.NoInline]
func largerS64(a, b: s64)->s64 => a > b ? a : b

#test
{
    let seeds  = [0_u64, SignBoundary - 1, SignBoundary, SignBoundary + 1, U64.Max]
    let spread = [2_u64, SignBoundary + 1, SignBoundary - 1, SignBoundary, 2_u64, U64.Max - 1, 1_u64, SignBoundary - 2]
    for count in 90_u64
    {
        for offset in 5_u64
        {
            var values: [94] u64
            for i in values.count
            {
                values[i] = spread[i % spread.count]
            }
            values[offset + count] = U64.Max
            if offset != 0
            {
                values[offset - 1] = 0
            }

            for insertExtrema in 2
            {
                if insertExtrema != 0 and count > 0
                {
                    values[offset] = 0
                    values[offset + count - 1] = U64.Max
                }

                for i in seeds.count
                {
                    let low           = seeds[i]
                    let high          = seeds[seeds.count - i - 1]
                    var minimum       = low
                    var maximum       = high
                    var signedMaximum = cast #wrap (s64, high)
                    for j in count
                    {
                        let value = values[offset + j]
                        minimum       = smallerU64(minimum, value)
                        maximum       = largerU64(maximum, value)
                        signedMaximum = largerS64(signedMaximum, cast #wrap (s64, value))
                    }

                    Swag.require(minU64(values.buffer + offset, count, low) == minimum)
                    Swag.require(maxU64(values.buffer + offset, count, high) == maximum)
                    let pair = minMaxU64(values.buffer + offset, count, low, high)
                    Swag.require(pair.minimum == minimum)
                    Swag.require(pair.maximum == maximum)

                    let mixed = minU64MaxS64(values.buffer + offset, count, low, cast #wrap (s64, high))
                    Swag.require(mixed.minimum == minimum)
                    Swag.require(mixed.maximum == signedMaximum)
                }
            }
        }
    }
}
