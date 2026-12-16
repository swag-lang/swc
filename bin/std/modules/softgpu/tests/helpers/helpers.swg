#global internal

using Swag, Core

// Returns the number of representable binary32 values between `a` and `b`.
//
// Two NaNs are at distance 0, and so are equal infinities. A NaN or an infinity against a
// different kind of value is infinitely far away, so a known answer that is non-finite must be
// matched exactly.
func ulpDistance(a, b: f32)->u64
{
    func ordered(bits: u32)->s64
    {
        let magnitude = cast(s64, bits & Det.AbsMask)
        return (bits & Det.SignBit) != 0 ? -magnitude : magnitude
    }

    let ab   = Det.bitsOf(a)
    let bb   = Det.bitsOf(b)
    let aNan = Det.isNanBits(ab)
    let bNan = Det.isNanBits(bb)
    if aNan or bNan
    {
        return aNan and bNan ? 0 : Swag.U64.Max
    }

    if Det.isInfBits(ab) != Det.isInfBits(bb)
    {
        return Swag.U64.Max
    }

    let delta = ordered(ab) - ordered(bb)
    return cast(u64, delta < 0 ? -delta : delta)
}

// Stops the test with the offending arguments when `got` is more than `maxUlp` away from `expected`.
func requireNear(name: string, got, expected: f32, maxUlp: u64, args: ...)
{
    let distance = ulpDistance(got, expected)
    if distance > maxUlp
    {
        Console.print(name, " args=", args, " got=", got, " (", Format.toString("%", Det.bitsOf(got)), ") expected=", expected, " ulp=", distance, "\n")
        Swag.require(false)
    }
}

// Checks `[input, expected]` pairs of bit patterns against a unary function.
func checkUnary(name: string, vectors: [..] const u32, f: func(f32)->f32, maxUlp: u64)
{
    var i = 0_u64
    while i + 1 < vectors.count
    {
        let x = Det.f32FromBits(vectors[i])
        requireNear(name, f(x), Det.f32FromBits(vectors[i + 1]), maxUlp, x)
        i += 2
    }
}

// Checks `[a, b, expected]` triples of bit patterns against a binary function.
func checkBinary(name: string, vectors: [..] const u32, f: func(f32, f32)->f32, maxUlp: u64)
{
    var i = 0_u64
    while i + 2 < vectors.count
    {
        let a = Det.f32FromBits(vectors[i])
        let b = Det.f32FromBits(vectors[i + 1])
        requireNear(name, f(a, b), Det.f32FromBits(vectors[i + 2]), maxUlp, a, b)
        i += 3
    }
}

// Checks `[a, b, c, expected]` quadruples of bit patterns against a ternary function.
func checkTernary(name: string, vectors: [..] const u32, f: func(f32, f32, f32)->f32, maxUlp: u64)
{
    var i = 0_u64
    while i + 3 < vectors.count
    {
        let a = Det.f32FromBits(vectors[i])
        let b = Det.f32FromBits(vectors[i + 1])
        let c = Det.f32FromBits(vectors[i + 2])
        requireNear(name, f(a, b, c), Det.f32FromBits(vectors[i + 3]), maxUlp, a, b, c)
        i += 4
    }
}

// Deterministic generator of bit patterns, identical on every host.
struct Lcg
{
    state: u32
}

impl Lcg
{
    // Returns the next 32 bits of the sequence.
    #[Swag.Safety(.Overflow, false)]
    mtd next()->u32
    {
        .state = .state * 1664525 + 1013904223
        return .state
    }

    // Returns a binary32 whose bits are uniformly random, NaN and infinity included.
    mtd nextAny()->f32 => Det.f32FromBits(.next())

    // Returns a finite binary32 between `-limit` and `limit`, uniformly spaced.
    mtd nextRange(limit: f32)->f32
    {
        let unit = cast(f32, .next() >> 8) * (1.0 / 16777216.0)
        return (unit * 2.0 - 1.0) * limit
    }
}

// Folds bit patterns into a 64-bit FNV-1a hash, mapping every NaN to the canonical one.
struct Hash
{
    state: u64 = 0xCBF29CE484222325
}

impl Hash
{
    // Mixes a 32-bit value into the hash, least significant byte first.
    #[Swag.Safety(.Overflow, false)]
    mtd mix(value: u32)
    {
        for i in 0 until 4
        {
            .state ^= cast(u64, (value >> cast(u32, i * 8)) & 0xFF)
            .state *= 0x100000001B3
        }
    }

    // Mixes the bits of a binary32, canonicalizing NaN.
    mtd mixFloat(value: f32)
    {
        let bits = Det.bitsOf(value)
        .mix(Det.isNanBits(bits) ? Det.NanBits : bits)
    }
}

// Returns the hash of `f` over `count` arguments drawn from every interesting range in turn.
func hashUnary(f: func(f32)->f32, count: u32, seed: u32)->u64
{
    var lcg = Lcg{seed}
    var hash: Hash
    for i in 0 until count
    {
        var x: f32
        switch i % 6
        {
        case 0:  x = lcg.nextAny()
        case 1:  x = lcg.nextRange(1.0)
        case 2:  x = lcg.nextRange(8.0)
        case 3:  x = lcg.nextRange(100.0)
        case 4:  x = Det.f32FromBits(lcg.next() & 0x7FFFFFFF)
        default: x = Det.ldexp(lcg.nextRange(1.0), cast(s32, lcg.next() % 90) - 45)
        }

        hash.mixFloat(x)
        hash.mixFloat(f(x))
    }

    return hash.state
}

// Returns the hash of `f` over `count` pairs of arguments.
func hashBinary(f: func(f32, f32)->f32, count: u32, seed: u32)->u64
{
    var lcg = Lcg{seed}
    var hash: Hash
    for i in 0 until count
    {
        var a: f32
        var b: f32
        switch i % 4
        {
        case 0:
            a = lcg.nextAny()
            b = lcg.nextAny()

        case 1:
            a = lcg.nextRange(8.0)
            b = lcg.nextRange(8.0)

        case 2:
            a = Det.f32FromBits(lcg.next() & 0x7FFFFFFF)
            b = lcg.nextRange(20.0)

        default:
            a = Det.ldexp(lcg.nextRange(1.0), cast(s32, lcg.next() % 60) - 30)
            b = Det.ldexp(lcg.nextRange(1.0), cast(s32, lcg.next() % 20) - 10)
        }

        hash.mixFloat(a)
        hash.mixFloat(b)
        hash.mixFloat(f(a, b))
    }

    return hash.state
}

// Returns `value` as 16 hexadecimal digits, the way the recorded hashes are written.
func hex64(value: u64)->String
{
    let digits = "0123456789ABCDEF"
    var text: String
    var shift  = 60
    while shift >= 0
    {
        text.append(digits[cast(u64, (value >> cast(u64, shift)) & 15)])
        shift -= 4
    }

    return text
}
