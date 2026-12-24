#global internal

using Core, Core.Math

// Draws the input of an AV1 kernel and sums up its output, for a comparison with the sums an
// independent decoder gives for the same draws.
struct Av1Probe
{
    name:   string = ""
    index:  u32
    depth:  u32
    random: u64
    sum:    Hash.Crc32
    failed: u32
}

impl Av1Probe
{
    mtd begin(name: string, depth, index, seed: u32)
    {
        .name   = name
        .depth  = depth
        .index  = index
        .random = seed
        .sum.reset()
    }

    #[Swag.Safety(.Overflow, false)]
    mtd next()->u32
    {
        .random = .random * 6364136223846793005 + 1442695040888963407
        return cast(u32, .random >> 33)
    }

    #[Swag.Inline]
    mtd below(count: u32)->u32 => .next() % count

    mtd between(first, last: s32)->s32 => first + cast(s32, .below(cast(u32, last - first + 1)))

    #[Swag.Inline]
    mtd flag()->bool => .below(2) != 0

    // Fills samples with noise, extreme values, a slow walk or values around the middle.
    mtd fill!{T}(samples: [*] T, count, bitDepth: u32)
    {
        let maximum = (1_s32 << bitDepth) - 1
        let kind    = .below(4)
        var value   = cast(s32, .below(cast(u32, maximum + 1)))
        for index in count
        {
            let drawn = .next()
            switch kind
            {
            case 0:  value = cast(s32, drawn & cast(u32, maximum))
            case 1:  value = drawn & 1 ? maximum : 0
            case 2:  value = clamp(value + cast(s32, drawn % 7) - 3, 0, maximum)
            default: value = (maximum >> 1) + cast(s32, drawn % 9) - 4
            }

            samples[index] = cast(T, value)
        }
    }

    mtd add!{T}(values: [*] const T, count: u32)
    {
        .sum.update(Swag.makeSlice(cast([*] const u8, values), count * #sizeof(T)))
    }

    // Sums up samples as words whatever their type.
    mtd addSamples!{T}(samples: [*] const T, stride, width, height: u32)
    {
        var line: [1024] u16
        for row in height
        {
            for column in width
            {
                line[column] = samples[cast(u64, row) * stride + column]
            }

            .add!{u16}(line.buffer, width)
        }
    }

    mtd end(expected: u32)
    {
        let actual = .sum.value()
        if actual != expected
        {
            Console.println(.name, " ", .depth, " ", .index, " sum ", actual, " expected ", expected)
            .failed += 1
        }
    }
}

// The value of an enumeration of bytes with this number.
func av1Case!{E}(number: u32)->E
{
    var raw = cast(u8, number)
    return deref cast(*const E, ref raw)
}
