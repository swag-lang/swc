#global private

// Advent of Code 2024 Day 19: match towel designs against available patterns.
// Part 1: count how many designs can be formed by concatenating patterns.
// Part 2: sum the total number of distinct ways to form each design.
// Exercises: nested #[Swag.Inline] mtd on slice-based struct, implicit
// bool cast from nested inline return, DP with fixed arrays, string slicing.

const SampleInput =
    """
        r, wr, b, g, bwu, rb, gb, br

        brwrr
        bggr
        gbbr
        rrbgbr
        ubwu
        bwurrg
        brgr
        bbrgwb
        """

// ---------------------------------------------------------------------------
// Pattern storage
// ---------------------------------------------------------------------------

const MaxPatterns  = 512_u32
const MaxPatLen    = 16_u32
const MaxDesignLen = 128_u32
const MaxDesigns   = 512_u32

struct Pattern
{
    bytes: [MaxPatLen] u8
    len:   u32
}

struct PatternList
{
    items: [MaxPatterns] Pattern
    count: u32
}

impl Pattern
{
    #[Swag.Inline]
    mtd byteAt(i: u32)->u8 { return me.bytes[i] }

    // Nested inline: matchAt calls byteAt
    #[Swag.Inline]
    mtd matchAt(design: [..] const u8, pos: u32)->bool
    {
        if pos + me.len > design.count
        {
            return false
        }
        for i in me.len
        {
            if me.byteAt(i) != design[pos + i]
            {
                return false
            }
        }
        return true
    }
}

// ---------------------------------------------------------------------------
// Design storage
// ---------------------------------------------------------------------------

struct Design
{
    bytes: [MaxDesignLen] u8
    len:   u32
}

struct DesignList
{
    items: [MaxDesigns] Design
    count: u32
}

impl Design
{
    #[Swag.Inline]
    mtd asSlice()->[..] const u8
    {
        return Swag.makeSlice(ref me.bytes[0], cast(u64, me.len))
    }
}

// ---------------------------------------------------------------------------
// Parsing
// ---------------------------------------------------------------------------

func parseInput(text: string)->struct { patterns: PatternList, designs: DesignList }
{
    var result: #returntype
    let bytes = cast([..] const u8, text)
    var pos:    u32

    // Parse patterns (comma-separated first line)
    for
    {
        if pos >= bytes.count
        {
            break
        }

        // skip whitespace
        for
        {
            if pos >= bytes.count
            {
                break
            }
            let ch = bytes[pos]
            if ch != ' ' and ch != ',' and ch != '\r'
            {
                break
            }
            pos += 1
        }
        if pos >= bytes.count or bytes[pos] == '\n' or bytes[pos] == '\r'
        {
            break
        }

        // read pattern
        var pat: Pattern
        for
        {
            if pos >= bytes.count
            {
                break
            }
            let ch = bytes[pos]
            if ch == ',' or ch == '\n' or ch == '\r' or ch == ' '
            {
                break
            }
            if pat.len < MaxPatLen
            {
                pat.bytes[pat.len] = ch
                pat.len += 1
            }
            pos += 1
        }

        if pat.len > 0 and result.patterns.count < MaxPatterns
        {
            result.patterns.items[result.patterns.count] = pat
            result.patterns.count += 1
        }
    }

    // Skip past blank line(s)
    for
    {
        if pos >= bytes.count
        {
            break
        }
        let ch = bytes[pos]
        if ch != '\n' and ch != '\r'
        {
            break
        }
        pos += 1
    }

    // Parse designs (one per line)
    for
    {
        if pos >= bytes.count
        {
            break
        }

        // skip newlines
        for
        {
            if pos >= bytes.count
            {
                break
            }
            if bytes[pos] != '\n' and bytes[pos] != '\r'
            {
                break
            }
            pos += 1
        }
        if pos >= bytes.count
        {
            break
        }

        var des: Design
        for
        {
            if pos >= bytes.count
            {
                break
            }
            let ch = bytes[pos]
            if ch == '\n' or ch == '\r'
            {
                break
            }
            if des.len < MaxDesignLen
            {
                des.bytes[des.len] = ch
                des.len += 1
            }
            pos += 1
        }

        if des.len > 0 and result.designs.count < MaxDesigns
        {
            result.designs.items[result.designs.count] = des
            result.designs.count += 1
        }
    }

    return result
}

// ---------------------------------------------------------------------------
// DP: count ways to form a design from patterns
// ---------------------------------------------------------------------------

func countWays(design: [..] const u8, designLen: u32, pats: *PatternList)->u64
{
    // dp[i] = number of ways to form design[0..i]
    var dp: [MaxDesignLen + 1] u64
    dp[0] = 1

    for i in 1 until designLen + 1
    {
        for p in pats.count
        {
            let pat = ref pats.items[p]
            if pat.len > i
            {
                continue
            }
            let start = i - pat.len
            if pat.matchAt(design, start)
            {
                dp[i] += dp[start]
            }
        }
    }

    return dp[designLen]
}

// ---------------------------------------------------------------------------
// Solver
// ---------------------------------------------------------------------------

struct SolveResult
{
    possible:  u32
    totalWays: u64
}

func solve(text: string)->SolveResult
{
    var input = parseInput(text)
    var result: SolveResult

    for d in input.designs.count
    {
        let des  = ref input.designs.items[d]
        let sl   = des.asSlice()
        let ways = countWays(sl, des.len, ref input.patterns)
        if ways > 0
        {
            result.possible  += 1
            result.totalWays += ways
        }
    }

    return result
}

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

// Parse patterns
#test
{
    let input = parseInput(SampleInput)
    Swag.require(input.patterns.count == 8_u32)
    Swag.require(input.patterns.items[0].len == 1_u32)
    Swag.require(input.patterns.items[0].bytes[0] == 'r')
    Swag.require(input.patterns.items[1].len == 2_u32)
    Swag.require(input.patterns.items[1].bytes[0] == 'w')
    Swag.require(input.patterns.items[1].bytes[1] == 'r')
}

// Parse designs
#test
{
    let input = parseInput(SampleInput)
    Swag.require(input.designs.count == 8_u32)
    Swag.require(input.designs.items[0].len == 5_u32)
    Swag.require(input.designs.items[0].bytes[0] == 'b')
}

// Pattern inline method: byteAt
#test
{
    var pat: Pattern
    pat.bytes[0] = 'a'
    pat.bytes[1] = 'b'
    pat.len      = 2
    Swag.require(pat.byteAt(0) == 'a')
    Swag.require(pat.byteAt(1) == 'b')
}

// Pattern nested inline: matchAt
#test
{
    var pat: Pattern
    pat.bytes[0] = 'b'
    pat.bytes[1] = 'r'
    pat.len      = 2

    var buf: [5] u8
    buf[0] = 'b'
    buf[1] = 'r'
    buf[2] = 'w'
    buf[3] = 'r'
    buf[4] = 'r'
    let sl = Swag.makeSlice(ref buf[0], 5_u64)

    Swag.require(pat.matchAt(sl, 0))
    Swag.require(not pat.matchAt(sl, 1))
    Swag.require(not pat.matchAt(sl, 4))
}

// Pointer-backed receiver: hidden 'me' reference and narrow return value
#test
{
    var pats: PatternList
    pats.items[0].bytes[0] = 'a'
    pats.items[0].len      = 1
    pats.count             = 1

    let pat = ref pats.items[0]

    var buf: [1] u8
    buf[0] = 'a'
    let sl = Swag.makeSlice(ref buf[0], 1_u64)

    Swag.require(pat.len == 1_u32)
    Swag.require(pat.byteAt(0) == 'a')
    Swag.require(pat.matchAt(sl, 0))
}

// Design asSlice inline method — exercises inline returning a slice
#test
{
    var des: Design
    des.bytes[0] = 'x'
    des.bytes[1] = 'y'
    des.len      = 2
    let sl = des.asSlice()
    Swag.require(sl.count == 2)
    Swag.require(sl[0] == 'x')
    Swag.require(sl[1] == 'y')
}

// DP: simple single-pattern match
#test
{
    var pats: PatternList
    pats.items[0].bytes[0] = 'a'
    pats.items[0].len      = 1
    pats.count             = 1

    var buf: [3] u8
    buf[0] = 'a'
    buf[1] = 'a'
    buf[2] = 'a'
    let sl = Swag.makeSlice(ref buf[0], 3_u64)
    Swag.require(countWays(sl, 3, ref pats) == 1_u64)
}

// DP: two patterns, multiple ways
#test
{
    var pats: PatternList
    pats.items[0].bytes[0] = 'a'
    pats.items[0].len      = 1
    pats.items[1].bytes[0] = 'a'
    pats.items[1].bytes[1] = 'a'
    pats.items[1].len      = 2
    pats.count             = 2

    var buf: [3] u8
    buf[0] = 'a'
    buf[1] = 'a'
    buf[2] = 'a'
    let sl = Swag.makeSlice(ref buf[0], 3_u64)
    // "aaa" = a+a+a, a+aa, aa+a → 3 ways
    Swag.require(countWays(sl, 3, ref pats) == 3_u64)
}

// DP: impossible design
#test
{
    var pats: PatternList
    pats.items[0].bytes[0] = 'a'
    pats.items[0].len      = 1
    pats.count             = 1

    var buf: [2] u8
    buf[0] = 'a'
    buf[1] = 'b'
    let sl = Swag.makeSlice(ref buf[0], 2_u64)
    Swag.require(countWays(sl, 2, ref pats) == 0_u64)
}

// Full sample: Part 1 = 6 possible designs
#test
{
    let result = solve(SampleInput)
    Swag.require(result.possible == 6_u32)
}

// Full sample: Part 2 = 16 total ways
#test
{
    let result = solve(SampleInput)
    Swag.require(result.totalWays == 16_u64)
}

// CRLF input should parse the last pattern correctly.
#test
{
    let result = solve("r, wr, b, g, bwu, rb, gb, br\r\n\r\nbrwrr\r\n")
    Swag.require(result.possible == 1_u32)
    Swag.require(result.totalWays == 2_u64)
}

// Edge: empty design list
#test
{
    let result = solve("r, b\n\n")
    Swag.require(result.possible == 0_u32)
    Swag.require(result.totalWays == 0_u64)
}

// matchAt boundary: pattern longer than remaining design
#test
{
    var pat: Pattern
    pat.bytes[0] = 'a'
    pat.bytes[1] = 'b'
    pat.bytes[2] = 'c'
    pat.len      = 3

    var buf: [2] u8
    buf[0] = 'a'
    buf[1] = 'b'
    let sl = Swag.makeSlice(ref buf[0], 2_u64)
    Swag.require(not pat.matchAt(sl, 0))
}
