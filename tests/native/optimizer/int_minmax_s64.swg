#global private
using Swag

#[Swag.NoInline]
func minS64(values: [*] const s64, count: u64, seed: s64)->s64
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
func maxS64(values: [*] const s64, count: u64, seed: s64)->s64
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
func minMaxS64(values: [*] const s64, count: u64, low, high: s64)->u64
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

    return cast #wrap (u64, minimum) ^ cast #wrap (u64, maximum)
}

#[Swag.NoInline]
func smallerS64(a, b: s64)->s64 => a < b ? a : b

#[Swag.NoInline]
func largerS64(a, b: s64)->s64 => a > b ? a : b

#test
{
    let seeds  = [S64.Min, -4_294_967_296_s64, 0_s64, 4_294_967_296_s64, S64.Max]
    let spread = [-4_294_967_297_s64, -4_294_967_296_s64, -1_s64, 0_s64, 0_s64, 1_s64, 4_294_967_296_s64, 4_294_967_297_s64]
    for count in 70_u64
    {
        for offset in 5_u64
        {
            var values: [74] s64
            for i in values.count
            {
                values[i] = spread[i % spread.count]
            }

            values[offset + count] = S64.Max
            if offset != 0
            {
                values[offset - 1] = S64.Min
            }

            for insertExtrema in 2
            {
                if insertExtrema != 0 and count > 0
                {
                    values[offset] = S64.Min
                    values[offset + count - 1] = S64.Max
                }

                for i in seeds.count
                {
                    let low     = seeds[i]
                    let high    = seeds[seeds.count - i - 1]
                    var minimum = low
                    var maximum = high
                    for j in count
                    {
                        minimum = smallerS64(minimum, values[offset + j])
                        maximum = largerS64(maximum, values[offset + j])
                    }

                    Swag.require(minS64(values.buffer + offset, count, low) == minimum)
                    Swag.require(maxS64(values.buffer + offset, count, high) == maximum)
                    Swag.require(minMaxS64(values.buffer + offset, count, low, high) == (cast #wrap (u64, minimum) ^ cast #wrap (u64, maximum)))
                }
            }
        }
    }
}
