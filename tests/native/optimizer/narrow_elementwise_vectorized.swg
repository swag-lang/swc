#global private
#global #[Swag.Safety(.Overflow, false)]
using Swag

// Elementwise loops over bytes and words run in packed lanes of the element width: sums, differences,
// bitwise operations and 16-bit products wrap exactly like the scalar code, and a widening load
// that only feeds narrow operations keeps its lane. Short rows, every remainder, unaligned rows and
// stores that overlap an input must keep the scalar order. The expected values come from a loop
// that calls a function per element, which stays scalar.

#[Swag.NoInline]
func addByte(x, y: u8)->u8
{
    return x + y
}

#[Swag.NoInline]
func subByte(x, y: u8)->u8
{
    return x - y
}

#[Swag.NoInline]
func mixByte(x, k: u8)->u8
{
    return ((x ^ k) + 3) & 0xF7 | 0x08
}

#[Swag.NoInline]
func mulWord(x, y: u16)->u16
{
    return x * y + 7
}

func fill(values: [*] u8, count: u64, seed: s64)
{
    for i in count
    {
        values[i] = cast(u8, (cast(s64, i) * 7919 + seed * 104729) % 251)
    }
}

func fill(values: [*] u16, count: u64, seed: s64)
{
    for i in count
    {
        values[i] = cast(u16, (cast(s64, i) * 7919 + seed * 104729) % 65521)
    }
}

func fill(values: [*] s8, count: u64, seed: s64)
{
    for i in count
    {
        values[i] = cast(s8, (cast(s64, i) * 7919 + seed * 104729) % 251)
    }
}

#[Swag.NoInline]
func addBytes(c, a, b: [*] u8, n: u64)
{
    for i in n
    {
        c[i] = a[i] + b[i]
    }
}

#[Swag.NoInline]
func subBytes(c, a, b: [*] u8, n: u64)
{
    for i in n
    {
        c[i] = a[i] - b[i]
    }
}

#[Swag.NoInline]
func mixBytes(c: [*] u8, a: [*] const u8, k: u8, n: u64)
{
    for i in n
    {
        c[i] = ((a[i] ^ k) + 3) & 0xF7 | 0x08
    }
}

#[Swag.NoInline]
func invertBytes(c: [*] u8, a: [*] const u8, n: u64)
{
    for i in n
    {
        c[i] = 255 - a[i]
    }
}

#[Swag.NoInline]
func mulWords(c: [*] u16, a, b: [*] const u16, n: u64)
{
    for i in n
    {
        c[i] = a[i] * b[i] + 7
    }
}

#[Swag.NoInline]
func addSigned(c, a, b: [*] s8, n: u64)
{
    for i in n
    {
        c[i] = a[i] + b[i]
    }
}

// A widening use is not a byte operation and must keep its scalar result.
#[Swag.NoInline]
func widen(c: [*] s32, a: [*] const u8, n: u64)
{
    for i in n
    {
        c[i] = cast(s32, a[i]) * 3
    }
}

// A right shift of a byte reads the zero bits above it: scalar.
#[Swag.NoInline]
func halve(c: [*] u8, a: [*] const u8, n: u64)
{
    for i in n
    {
        c[i] = a[i] >> 1
    }
}

#test
{
    for n in 140_u64
    {
        for offset in 0_u64 until 3
        {
            var a: [160] u8
            var b: [160] u8
            fill(a.buffer, 160, cast(s64, n) + 2)
            fill(b.buffer, 160, cast(s64, n) + 3)

            var c: [160] u8
            var d: [160] u8
            var e: [160] u8
            var f: [160] u8
            addBytes(c.buffer + offset, a.buffer + offset, b.buffer + offset, n)
            subBytes(d.buffer + offset, a.buffer + offset, b.buffer + offset, n)
            mixBytes(e.buffer + offset, a.buffer + offset, cast(u8, n + 9), n)
            invertBytes(f.buffer + offset, a.buffer + offset, n)
            for i in 160_u32
            {
                if i < offset or i >= offset + n
                {
                    Swag.require(c[i] == 0 and d[i] == 0 and e[i] == 0 and f[i] == 0)
                    continue
                }

                Swag.require(c[i] == addByte(a[i], b[i]))
                Swag.require(d[i] == subByte(a[i], b[i]))
                Swag.require(e[i] == mixByte(a[i], cast(u8, n + 9)))
                Swag.require(f[i] == 255 - a[i])
            }

            var h: [160] u8
            halve(h.buffer + offset, a.buffer + offset, n)
            var w: [160] s32
            widen(w.buffer + offset, a.buffer + offset, n)
            for i in n
            {
                Swag.require(h[offset + i] == a[offset + i] >> 1)
                Swag.require(w[offset + i] == cast(s32, a[offset + i]) * 3)
            }

            var sa: [160] s8
            var sb: [160] s8
            var sc: [160] s8
            fill(sa.buffer, 160, cast(s64, n) + 4)
            fill(sb.buffer, 160, cast(s64, n) + 5)
            addSigned(sc.buffer + offset, sa.buffer + offset, sb.buffer + offset, n)
            for i in n
            {
                Swag.require(sc[offset + i] == cast(s8, sa[offset + i] + sb[offset + i]))
            }

            var wa: [160] u16
            var wb: [160] u16
            var wc: [160] u16
            fill(wa.buffer, 160, cast(s64, n) + 6)
            fill(wb.buffer, 160, cast(s64, n) + 7)
            mulWords(wc.buffer + offset, wa.buffer + offset, wb.buffer + offset, n)
            for i in n
            {
                Swag.require(wc[offset + i] == mulWord(wa[offset + i], wb[offset + i]))
            }
        }
    }
}

// The output overlaps the input one byte above, and one byte below: the scalar order decides.
#test
{
    for n in 100_u64
    {
        for shift in 3_u64
        {
            var buffer:   [320] u8
            var expected: [320] u8
            fill(buffer.buffer, 320, cast(s64, n) + 11)
            fill(expected.buffer, 320, cast(s64, n) + 11)
            let first = shift == 0 ? 100_u64 : (shift == 1 ? 101 : 99)
            for i in n
            {
                expected[first + i] = addByte(expected[100 + i], expected[150 + i])
            }

            addBytes(buffer.buffer + first, buffer.buffer + 100, buffer.buffer + 150, n)
            for i in 320
            {
                Swag.require(buffer[i] == expected[i])
            }
        }
    }
}
