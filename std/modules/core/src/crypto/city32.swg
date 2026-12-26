#global #[Swag.StrictSafety, Swag.NeverLocks]

// @LICENCE: MIT
// @ORIGIN: CityHash by Geoff Pike and Jyrki Alakuijala, https://github.com/google/cityhash
// @MODIFIED: Ported and modified for Swag.
// @NOTICE: /THIRDPARTY.md#cityhash

#global namespace Hash

// Provides one-shot CityHash32 computation.
public struct City32
{
    internal currentValue: u32
}

impl City32
{
    const C1 = 0xCC9E2D51
    const C2 = 0x1B873593

    #[Swag.Inline]
    func fetch(buf: [*] const u8)->u32 => Math.readLittleEndian!{u32}(buf)

    // Reads and scrambles one input word.
    #[Swag.Inline, Swag.Safety(.Overflow, false)]
    func fetchMixed(buf: [*] const u8)->u32 => Math.ror(fetch(buf) * C1, 17) * C2

    #[Swag.Inline, Swag.Safety(.Overflow, false)]
    func rotateAdd(h: u32, count: u8)->u32 => Math.ror(h, count) * 5 + 0xE6546B64

    #[Swag.Inline, Swag.Safety(.Overflow, false)]
    func len0to4(data: [..] const u8, seed: u32)->u32
    {
        var b = seed
        var c = 9_u32
        for v in data
        {
            b = b * C1 + v
            c ^= b
        }

        return murmur3(murmur3(b, murmur3(cast(u32, data.count), c)))
    }

    #[Swag.Inline, Swag.Safety(.Overflow, false)]
    func len5to12(data: [..] const u8, seed: u32)->u32
    {
        let s   = data.buffer
        let len = data.count
        var a   = cast(u32, len) + seed
        var b   = cast(u32, len) * 5
        var c   = 9_u32
        let d   = b
        a += fetch(s)
        b += fetch(s + len - 4)
        c += fetch(s + ((len >> 1) & 4))
        return murmur3(murmur3(c, murmur3(b, murmur3(a, d))))
    }

    #[Swag.Inline, Swag.Safety(.Overflow, false)]
    func len13to24(data: [..] const u8, seed: u32)->u32
    {
        let s   = data.buffer
        let len = data.count
        let a   = fetch(s - 4 + (len >> 1))
        let b   = fetch(s + 4)
        let c   = fetch(s + len - 8)
        let d   = fetch(s + (len >> 1))
        let e   = fetch(s)
        let f   = fetch(s + len - 4)
        let h   = seed + cast(u32, len)
        return murmur3(murmur3(f, murmur3(e, murmur3(d, murmur3(c, murmur3(b, murmur3(a, h)))))))
    }

    // Computes CityHash32 for `buffer`, optionally mixed with `seed`.
    #[Swag.ConstExpr, Swag.Safety(.Overflow, false)]
    public func compute(buffer: [..] const u8, seed: u32 = 0)->u32
    {
        let len = buffer.count

        switch
        {
        case len <= 4:  return len0to4(buffer, seed)
        case len <= 12: return len5to12(buffer, seed)
        case len <= 24: return len13to24(buffer, seed)
        }

        var s = buffer.buffer
        var h = cast(u32, len) + seed
        var g = C1 * cast(u32, len)

        // len > 24
        var f = g
        h = rotateAdd(h ^ fetchMixed(s + len - 4), 19)
        h = rotateAdd(h ^ fetchMixed(s + len - 16), 19)
        g = rotateAdd(g ^ fetchMixed(s + len - 8), 19)
        g = rotateAdd(g ^ fetchMixed(s + len - 12), 19)
        f = rotateAdd(f + fetchMixed(s + len - 20), 19)

        for (len - 1) / 20
        {
            let a0 = fetchMixed(s)
            let a1 = fetch(s + 4)
            let a2 = fetchMixed(s + 8)
            let a3 = fetchMixed(s + 12)
            let a4 = fetch(s + 16)
            h = rotateAdd(h ^ a0, 18)
            f = Math.ror(f + a1, 19) * C1
            g = rotateAdd(g + a2, 18)
            h = rotateAdd(h ^ (a3 + a1), 19)
            g = Math.byteSwap(g ^ a4) * 5
            h = Math.byteSwap(h + a4 * 5)
            f += a0

            let previousF = f
            f = g
            g = h
            h = previousF
            s += 20
        }

        g = Math.ror(g, 11) * C1
        g = Math.ror(g, 17) * C1
        f = Math.ror(f, 11) * C1
        f = Math.ror(f, 17) * C1
        h = rotateAdd(h + g, 19)
        h = Math.ror(h, 17) * C1
        h = rotateAdd(h + f, 19)
        return Math.ror(h, 17) * C1
    }
}
