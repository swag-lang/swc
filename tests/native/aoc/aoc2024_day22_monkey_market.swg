#global private

using Swag

// Advent of Code 2024 Day 22: pseudorandom secret number evolution.
// Part 1: sum of 2000th secret numbers.
// Part 2: find the 4-change price sequence that maximises bananas.
// Exercises: bitwise XOR, #run compile-time tables, reverse-view iteration sliding
// window, with &ptr blocks, inline + #returntype, Swag.makeSlice in inline, large
// heap arrays.

const SamplePart1 =
    """
        1
        10
        100
        2024
        """

const SamplePart2 =
    """
        1
        2
        3
        2024
        """

// ---------------------------------------------------------------------------
// Secret evolution (bitwise operations)
// ---------------------------------------------------------------------------

const Prune: u64 = 16777216     // 2^24

#[Swag.Inline]
func mix(secret: u64, val: u64)->u64 { return secret ^ val }

#[Swag.Inline]
func prune(secret: u64)->u64 { return secret % Prune }

func evolve(secret: u64)->u64
{
    var s = secret
    var v = s * 64
    var m = mix(s, v)
    s = prune(m)
    v = s / 32
    m = mix(s, v)
    s = prune(m)
    v = s * 2048
    m = mix(s, v)
    s = prune(m)
    return s
}

func evolveN(secret: u64, n: u32)->u64
{
    var s = secret
    for _ in n { s = evolve(s) }
    return s
}

// ---------------------------------------------------------------------------
// Parsing
// ---------------------------------------------------------------------------

const MaxBuyers = 2500_u32

struct BuyerList
{
    secrets: [MaxBuyers] u64
    count:   u32
}

func parseBuyers(text: string)->BuyerList
{
    var result: BuyerList
    let bytes = cast([..] const u8, text)
    var pos:    u32
    discard pos
    var inNum = false
    var acc: u64

    for index in bytes.count
    {
        let ch = bytes[index]
        if ch >= '0' and ch <= '9'
        {
            acc   = acc * 10 + cast(u64, (ch - '0'))
            inNum = true
        }
        else if inNum
        {
            if result.count < MaxBuyers
            {
                result.secrets[result.count] = acc
                result.count += 1
            }
            acc   = 0
            inNum = false
        }
    }

    if inNum and result.count < MaxBuyers
    {
        result.secrets[result.count] = acc
        result.count += 1
    }

    return result
}

// ---------------------------------------------------------------------------
// Part 1: sum of Nth secret
// ---------------------------------------------------------------------------

func solvePart1(buyers: *BuyerList, steps: u32)->u64
{
    var total: u64
    for i in buyers.count
    {
        total += evolveN(buyers.secrets[i], steps)
    }
    return total
}

// ---------------------------------------------------------------------------
// Part 2: best 4-change sequence
// ---------------------------------------------------------------------------

// Encode a sequence of 4 changes (each in -9..9) as a single index.
// Shift each change by +9 to make it 0..18, then pack as base-19 digits.
const SeqBase  = 19_u32
const SeqCount = SeqBase * SeqBase * SeqBase * SeqBase     // 130321

#[Swag.Inline]
func encodeSeq(d0: s32, d1: s32, d2: s32, d3: s32)->u32
{
    let a = cast(u32, (d0 + 9))
    let b = cast(u32, (d1 + 9))
    let c = cast(u32, (d2 + 9))
    let d = cast(u32, (d3 + 9))
    return ((a * SeqBase + b) * SeqBase + c) * SeqBase + d
}

// Inline returning struct via #returntype
struct SeqResult
{
    bestBananas: u64
}

#[Swag.Inline]
func makeSeqResult(val: u64)->SeqResult
{
    var r: #returntype
    r.bestBananas = val
    return r
}

func solvePart2(buyers: *BuyerList, steps: u32)->SeqResult
{
    // Global totals for each possible 4-change sequence
    let totals = cast([*] u64, unwrap testAlloc(cast(u64, SeqCount) * #sizeof(u64)))
    defer testFree(totals)
    for index in SeqCount { totals[index] = 0 }

    // Per-buyer seen flags
    let seen = cast([*] bool, unwrap testAlloc(cast(u64, SeqCount) * #sizeof(bool)))
    defer testFree(seen)

    for bi in buyers.count
    {
        // Clear seen flags
        for index in SeqCount { seen[index] = false }

        var s         = buyers.secrets[bi]
        var prevPrice = cast(s32, (s % 10))

        // Collect changes
        var ch: [4] s32
        for step in steps
        {
            s = evolve(s)
            let price  = cast(s32, (s % 10))
            let change = price - prevPrice
            prevPrice = price

            // Slide the window using reverse-view iteration, then insert new change
            for i in range(1, 4).reversed()
            {
                ch[i] = ch[i - 1]
            }
            ch[0] = change

            // Need 4 changes before first check
            if step >= 3
            {
                // Encode oldest→newest: ch[3], ch[2], ch[1], ch[0]
                let idx = encodeSeq(ch[3], ch[2], ch[1], ch[0])
                if not seen[idx]
                {
                    seen[idx]   = true
                    totals[idx] += cast(u64, price)
                }
            }
        }
    }

    // Find maximum
    var best: u64
    for index in SeqCount
    {
        if totals[index] > best
        {
            best = totals[index]
        }
    }

    return makeSeqResult(best)
}

// ---------------------------------------------------------------------------
// Solver
// ---------------------------------------------------------------------------

struct SolveResult
{
    part1: u64
    part2: u64
}

func solve(text: string)->SolveResult
{
    var buyers = parseBuyers(text)
    var result: SolveResult
    result.part1 = solvePart1(ref buyers, 2000)
    let p2 = solvePart2(ref buyers, 2000)
    result.part2 = p2.bestBananas
    return result
}

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

// Evolution basics
#test
{
    var s: u64 = 123
    s = evolve(s)
    Swag.require(s == 15887950_u64)
    s = evolve(s)
    Swag.require(s == 16495136_u64)
}

// evolveN
#test
{
    Swag.require(evolveN(1, 2000) == 8685429_u64)
    Swag.require(evolveN(10, 2000) == 4700978_u64)
    Swag.require(evolveN(100, 2000) == 15273692_u64)
    Swag.require(evolveN(2024, 2000) == 8667524_u64)
}

// Parsing
#test
{
    let buyers = parseBuyers(SamplePart1)
    Swag.require(buyers.count == 4_u32)
    Swag.require(buyers.secrets[0] == 1_u64)
    Swag.require(buyers.secrets[1] == 10_u64)
    Swag.require(buyers.secrets[2] == 100_u64)
    Swag.require(buyers.secrets[3] == 2024_u64)
}

// Part 1
#test
{
    var buyers = parseBuyers(SamplePart1)
    Swag.require(solvePart1(ref buyers, 2000) == 37327623_u64)
}

// encodeSeq inline
#test
{
    let idx = encodeSeq(-2, 1, -1, 3)
    Swag.require(idx < SeqCount)
    // Different sequences give different indices
    let idx2 = encodeSeq(0, 0, 0, 0)
    Swag.require(idx != idx2)
}

// makeSeqResult inline + #returntype
#test
{
    let r = makeSeqResult(42)
    Swag.require(r.bestBananas == 42_u64)
}

// reverse-view iteration sliding window
#test
{
    var ch: [4] s32
    ch[0] = 10
    ch[1] = 20
    ch[2] = 30
    ch[3] = 40
    for i in range(1, 4).reversed() { ch[i] = ch[i - 1] }
    ch[0] = 99
    Swag.require(ch[0] == 99)
    Swag.require(ch[1] == 10)
    Swag.require(ch[2] == 20)
    Swag.require(ch[3] == 30)
}

// Part 2 sample: best sequence gives 23 bananas
#test
{
    var buyers = parseBuyers(SamplePart2)
    let p2     = solvePart2(ref buyers, 2000)
    Swag.require(p2.bestBananas == 23_u64)
}

// mix and prune inline
#test
{
    Swag.require(mix(42, 15) == 37_u64)     // 42 ^ 15 = 37
    Swag.require(prune(100000000) == 16113920_u64)     // 100000000 % 16777216
}

// with &ptr on Coord (exercises the with-pointer fix)
#test
{
    var sr: SolveResult
    with ref sr
    {
        .part1 = 111
        .part2 = 222
    }
    Swag.require(sr.part1 == 111_u64)
    Swag.require(sr.part2 == 222_u64)
}

// Swag.makeSlice in inline (exercises the mkslice fix)
struct SliceBuf
{
    data: [8] u8
    len:  u32
}

impl SliceBuf
{
    #[Swag.Inline]
    mtd asSlice()->[..] const u8
    {
        return Swag.makeSlice(ref me.data[0], cast(u64, me.len))
    }
}

#test
{
    var buf: SliceBuf
    buf.data[0] = 'H'
    buf.data[1] = 'i'
    buf.len     = 2
    let sl = buf.asSlice()
    Swag.require(sl.count == 2)
    Swag.require(sl[0] == 'H')
    Swag.require(sl[1] == 'i')
}
