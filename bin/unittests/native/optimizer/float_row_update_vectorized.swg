#global private

// Elementwise row updates `c[j] = c[j] op (s op b[j])` may run in vector groups. Rows shorter
// than a group, remainders, and a written row that starts just above the row it reads must
// still produce the results of the scalar order. The values stay small integers, so every
// operation is exact whether or not the product and the addition are fused.

#[Swag.NoInline]
func floatRowAdd(b: const [*] f64, c: [*] f64, n: u64, s: f64)
{
    for j in n
    {
        c[j] += s * b[j]
    }
}

#[Swag.NoInline]
func floatRowSub(b: const [*] f32, c: [*] f32, n: u64, s: f32)
{
    for j in n
    {
        c[j] -= s * b[j]
    }
}

#[Swag.NoInline]
func floatRowScale(b: const [*] f64, c: [*] f64, n: u64, s: f64)
{
    for j in n
    {
        c[j] *= s - b[j]
    }
}

// The same updates in integers, in the scalar order, over one shared buffer.
func floatRowReference(buffer: [*] s64, bOffset, cOffset, n: u64, s: s64, kind: u32)
{
    for j in n
    {
        let x = buffer[bOffset + j]
        let y = buffer[cOffset + j]
        switch kind
        {
        case 0:
            buffer[cOffset + j] = y + s * x
        case 1:
            buffer[cOffset + j] = y - s * x
        default:
            buffer[cOffset + j] = y * (s - x)
        }
    }
}

#test
{
    const BufferSize = 40
    const bOffsets   = [0_u64, 0, 0, 0, 0, 0, 1, 2, 4, 0]
    const cOffsets   = [0_u64, 1, 2, 3, 4, 5, 0, 0, 0, 20]

    for kind in 3_u32
    {
        for n in 14_u64
        {
            for pair in bOffsets.count
            {
                let bOffset = bOffsets[pair]
                let cOffset = cOffsets[pair]

                var expected: [BufferSize] s64
                var rows64:   [BufferSize] f64
                var rows32:   [BufferSize] f32
                for i in BufferSize
                {
                    expected[i] = cast(s64, i % 7) + 1
                    rows64[i]   = cast(f64, expected[i])
                    rows32[i]   = cast(f32, expected[i])
                }

                floatRowReference(expected.buffer, bOffset, cOffset, n, 3, kind)
                switch kind
                {
                case 0:
                    floatRowAdd(rows64.buffer + bOffset, rows64.buffer + cOffset, n, 3)
                case 1:
                    floatRowSub(rows32.buffer + bOffset, rows32.buffer + cOffset, n, 3)
                default:
                    floatRowScale(rows64.buffer + bOffset, rows64.buffer + cOffset, n, 3)
                }

                for i in BufferSize
                {
                    let actual = kind == 1 ? cast(s64, rows32[i]) : cast(s64, rows64[i])
                    Swag.require(actual == expected[i])
                }
            }
        }
    }
}
