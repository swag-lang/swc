#global private

using Swag

// Advent of Code 2024 Day 25: Code Chronicle
// Part 1: count lock/key pairs that fit without overlapping.
// Part 2: (traditional Day 25 — collect all other stars).
// Exercises: struct methods, nested inline struct methods, array of
// fixed-size arrays, for loops with until, struct equality, with &ptr
// blocks, heap allocation for dynamic collections, multi-line string
// parsing, cast chains, compile-time constants, .count on slices,
// reverse-view iteration, inline #returntype struct return.

const SampleInput =
    """
        #####
        .####
        .####
        .####
        .#.#.
        .#...
        .....

        #####
        ##.##
        .#.##
        ...##
        ...#.
        ...#.
        .....

        .....
        #....
        #....
        #...#
        #.#.#
        #.###
        #####

        .....
        .....
        #.#..
        ###..
        ###.#
        ###.#
        #####

        .....
        .....
        .....
        #....
        #.#..
        #.#.#
        #####
        """

// ---------------------------------------------------------------------------
// Pin heights: 5 columns, each 0-5
// ---------------------------------------------------------------------------

const NumCols   = 5_u32
const MaxHeight = 5_u32
const GridRows  = 7_u32     // each schematic is 7 rows

struct Heights
{
    col: [NumCols] u8
}

impl Heights
{
    mtd const fits(other: Heights)->bool
    {
        for i in NumCols
        {
            if cast(u32, me.col[i]) + cast(u32, other.col[i]) > MaxHeight
            {
                return false
            }
        }
        return true
    }

    mtd eq(other: Heights)->bool
    {
        for i in NumCols
        {
            if me.col[i] != other.col[i]
            {
                return false
            }
        }
        return true
    }
}

// ---------------------------------------------------------------------------
// Parsing
// ---------------------------------------------------------------------------

const MaxSchematics = 512_u32

struct ParseResult
{
    locks:     maybe [*] Heights
    keys:      maybe [*] Heights
    lockCount: u32
    keyCount:  u32
}

func parseInit()->ParseResult
{
    var r: ParseResult
    r.locks = cast(maybe [*] Heights, testAlloc(cast(u64, MaxSchematics) * #sizeof(Heights)))
    r.keys  = cast(maybe [*] Heights, testAlloc(cast(u64, MaxSchematics) * #sizeof(Heights)))
    return r
}

func parseFree(r: *ParseResult)
{
    if r.locks
    {
        testFree(r.locks)
    }
    if r.keys
    {
        testFree(r.keys)
    }
}

// Parse a single 7-row schematic starting at `startPos`.
// Returns the position after the schematic (past trailing blank line).
func parseOneSchematic(bytes: [..] const u8, startPos: u32, result: *ParseResult)->u32
{
    var pos = startPos

    // Skip leading whitespace/blank lines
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
        return pos
    }

    // Read 7 rows × 5 cols
    var grid: [GridRows] [NumCols] u8
    for row in GridRows
    {
        for col in NumCols
        {
            if pos < bytes.count
            {
                grid[row][col] = bytes[pos]
                pos += 1
            }
        }
        // Skip line ending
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
    }

    // Determine if lock (top row all '#') or key (top row all '.')
    let isLock = grid[0][0] == '#'

    var h: Heights
    if isLock
    {
        // Count '#' from top down per column (excluding row 0)
        for col in NumCols
        {
            var count: u8
            for row in 1 until GridRows
            {
                if grid[row][col] == '#'
                {
                    count += 1
                }
                else
                {
                    break
                }
            }
            h.col[col] = count
        }
        let locks = unwrap result.locks
        locks[result.lockCount] = h
        result.lockCount        += 1
    }
    else
    {
        // Count '#' from bottom up per column (excluding last row)
        for col in NumCols
        {
            var count: u8
            for row in range(1, GridRows).reversed()
            {
                if grid[row - 1][col] == '#'
                {
                    count += 1
                }
                else
                {
                    break
                }
            }
            h.col[col] = count
        }
        let keys = unwrap result.keys
        keys[result.keyCount] = h
        result.keyCount       += 1
    }

    return pos
}

func parse(text: string)->ParseResult
{
    var result = parseInit()
    let bytes  = cast([..] const u8, text)
    var pos: u32

    for
    {
        if pos >= bytes.count
        {
            break
        }
        let newPos = parseOneSchematic(bytes, pos, ref result)
        if newPos == pos
        {
            break
        }     // no progress
        pos = newPos
    }

    return result
}

// ---------------------------------------------------------------------------
// Part 1: count fitting pairs
// ---------------------------------------------------------------------------

func countFittingPairs(r: *ParseResult)->u64
{
    var count: u64
    let locks = unwrap r.locks
    let keys  = unwrap r.keys
    for li in r.lockCount
    {
        for ki in r.keyCount
        {
            if locks[li].fits(keys[ki])
            {
                count += 1
            }
        }
    }
    return count
}

// ---------------------------------------------------------------------------
// Solver
// ---------------------------------------------------------------------------

struct SolveResult
{
    part1: u64
}

func solve(text: string)->SolveResult
{
    var pr = parse(text)
    defer parseFree(ref pr)

    var result: SolveResult
    result.part1 = countFittingPairs(ref pr)
    return result
}

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

// Heights.fits inline method
#test
{
    var lock: Heights
    lock.col[0] = 0
    lock.col[1] = 5
    lock.col[2] = 3
    lock.col[3] = 4
    lock.col[4] = 3

    var key: Heights
    key.col[0] = 3
    key.col[1] = 0
    key.col[2] = 2
    key.col[3] = 0
    key.col[4] = 1

    // 0+3=3, 5+0=5, 3+2=5, 4+0=4, 3+1=4 → all ≤ 5 → fits
    Swag.require(lock.fits(key))
}

// Heights.fits overlap
#test
{
    var lock: Heights
    lock.col[0] = 0
    lock.col[1] = 5
    lock.col[2] = 3
    lock.col[3] = 4
    lock.col[4] = 3

    var key: Heights
    key.col[0] = 5
    key.col[1] = 0
    key.col[2] = 2
    key.col[3] = 1
    key.col[4] = 3

    // col 4: 3+3=6 > 5 → overlap
    Swag.require(not lock.fits(key))
}

// Heights.eq inline method
#test
{
    var a: Heights
    a.col[0] = 1
    a.col[1] = 2
    a.col[2] = 3
    a.col[3] = 4
    a.col[4] = 5

    var b: Heights
    b.col[0] = 1
    b.col[1] = 2
    b.col[2] = 3
    b.col[3] = 4
    b.col[4] = 5

    Swag.require(a.eq(b))
    b.col[3] = 0
    Swag.require(not a.eq(b))
}

// Parse lock from sample
#test
{
    var pr = parse(SampleInput)
    defer parseFree(ref pr)

    Swag.require(pr.lockCount == 2_u32)
    Swag.require(pr.keyCount == 3_u32)

    let locks = unwrap pr.locks

    // Lock 1: 0,5,3,4,3
    Swag.require(locks[0].col[0] == 0)
    Swag.require(locks[0].col[1] == 5)
    Swag.require(locks[0].col[2] == 3)
    Swag.require(locks[0].col[3] == 4)
    Swag.require(locks[0].col[4] == 3)

    // Lock 2: 1,2,0,5,3
    Swag.require(locks[1].col[0] == 1)
    Swag.require(locks[1].col[1] == 2)
    Swag.require(locks[1].col[2] == 0)
    Swag.require(locks[1].col[3] == 5)
    Swag.require(locks[1].col[4] == 3)
}

// Parse keys from sample
#test
{
    var pr = parse(SampleInput)
    defer parseFree(ref pr)

    let keys = unwrap pr.keys

    // Key 1: 5,0,2,1,3
    Swag.require(keys[0].col[0] == 5)
    Swag.require(keys[0].col[1] == 0)
    Swag.require(keys[0].col[2] == 2)
    Swag.require(keys[0].col[3] == 1)
    Swag.require(keys[0].col[4] == 3)

    // Key 2: 4,3,4,0,2
    Swag.require(keys[1].col[0] == 4)
    Swag.require(keys[1].col[1] == 3)
    Swag.require(keys[1].col[2] == 4)
    Swag.require(keys[1].col[3] == 0)
    Swag.require(keys[1].col[4] == 2)

    // Key 3: 3,0,2,0,1
    Swag.require(keys[2].col[0] == 3)
    Swag.require(keys[2].col[1] == 0)
    Swag.require(keys[2].col[2] == 2)
    Swag.require(keys[2].col[3] == 0)
    Swag.require(keys[2].col[4] == 1)
}

// countFittingPairs on parsed data
#test
{
    var pr = parse(SampleInput)
    defer parseFree(ref pr)
    let count = countFittingPairs(ref pr)
    Swag.require(count == 3_u64)
}

// Part 1: sample answer = 3
#test
{
    let result = solve(SampleInput)
    Swag.require(result.part1 == 3_u64)
}

// with &ptr (exercises with-pointer codegen)
#test
{
    var sr: SolveResult
    with ref sr
    {
        .part1 = 42
    }
    Swag.require(sr.part1 == 42_u64)
}

// Inline #returntype struct return
struct HeightPair
{
    lock: Heights
    key:  Heights
    fit:  bool
}

#[Swag.Inline]
func makeHeightPair(lock: Heights, key: Heights)->HeightPair
{
    var r: #returntype
    r.lock = lock
    r.key  = key
    r.fit  = lock.fits(key)
    return r
}

#test
{
    var lock: Heights
    lock.col[0] = 0
    lock.col[1] = 0
    lock.col[2] = 0
    lock.col[3] = 0
    lock.col[4] = 0
    var key: Heights
    key.col[0] = 5
    key.col[1] = 5
    key.col[2] = 5
    key.col[3] = 5
    key.col[4] = 5

    let pair = makeHeightPair(lock, key)
    Swag.require(pair.fit)
    Swag.require(pair.lock.eq(lock))
    Swag.require(pair.key.eq(key))
}

// Nested inline: makeHeightPair calls fits which is inline, which loops
#test
{
    var lock: Heights
    lock.col[0] = 5
    lock.col[1] = 5
    lock.col[2] = 5
    lock.col[3] = 5
    lock.col[4] = 5
    var key: Heights
    key.col[0] = 1
    key.col[1] = 0
    key.col[2] = 0
    key.col[3] = 0
    key.col[4] = 0

    let pair = makeHeightPair(lock, key)
    Swag.require(not pair.fit)
}

// parseInit/parseFree (exercises dynamic memory)
#test
{
    var pr = parseInit()
    Swag.require(pr.lockCount == 0_u32)
    Swag.require(pr.keyCount == 0_u32)
    parseFree(ref pr)
}

// Single lock schematic
#test
{
    let single =
        """
            #####
            .####
            .####
            .####
            .#.#.
            .#...
            .....
            """
    var pr = parse(single)
    defer parseFree(ref pr)
    Swag.require(pr.lockCount == 1_u32)
    Swag.require(pr.keyCount == 0_u32)
    let locks = unwrap pr.locks
    Swag.require(locks[0].col[0] == 0)
    Swag.require(locks[0].col[1] == 5)
    Swag.require(locks[0].col[2] == 3)
    Swag.require(locks[0].col[3] == 4)
    Swag.require(locks[0].col[4] == 3)
}

// Single key schematic
#test
{
    let single =
        """
            .....
            #....
            #....
            #...#
            #.#.#
            #.###
            #####
            """
    var pr = parse(single)
    defer parseFree(ref pr)
    Swag.require(pr.lockCount == 0_u32)
    Swag.require(pr.keyCount == 1_u32)
    let keys = unwrap pr.keys
    Swag.require(keys[0].col[0] == 5)
    Swag.require(keys[0].col[1] == 0)
    Swag.require(keys[0].col[2] == 2)
    Swag.require(keys[0].col[3] == 1)
    Swag.require(keys[0].col[4] == 3)
}

// All zeros lock vs all zeros key: should fit
#test
{
    var lock: Heights
    var key:  Heights
    Swag.require(lock.fits(key))
}

// Max height lock vs any key: overlap
#test
{
    var lock: Heights
    lock.col[0] = 5
    lock.col[1] = 5
    lock.col[2] = 5
    lock.col[3] = 5
    lock.col[4] = 5
    var key: Heights
    key.col[0] = 1
    key.col[1] = 0
    key.col[2] = 0
    key.col[3] = 0
    key.col[4] = 0
    Swag.require(not lock.fits(key))
}

// Boundary: exactly MaxHeight in each column → fits
#test
{
    var lock: Heights
    lock.col[0] = 3
    lock.col[1] = 2
    lock.col[2] = 1
    lock.col[3] = 0
    lock.col[4] = 5
    var key: Heights
    key.col[0] = 2
    key.col[1] = 3
    key.col[2] = 4
    key.col[3] = 5
    key.col[4] = 0
    // 3+2=5, 2+3=5, 1+4=5, 0+5=5, 5+0=5 → all exactly 5 → fits
    Swag.require(lock.fits(key))
}

// Boundary: one column at MaxHeight+1 → no fit
#test
{
    var lock: Heights
    lock.col[0] = 3
    lock.col[1] = 2
    lock.col[2] = 1
    lock.col[3] = 1
    lock.col[4] = 5
    var key: Heights
    key.col[0] = 2
    key.col[1] = 3
    key.col[2] = 4
    key.col[3] = 5
    key.col[4] = 0
    // col 3: 1+5=6 > 5 → overlap
    Swag.require(not lock.fits(key))
}

// Full solve
#test
{
    let result = solve(SampleInput)
    Swag.require(result.part1 == 3_u64)
}

// Pair-by-pair verification from puzzle description
#test
{
    var pr = parse(SampleInput)
    defer parseFree(ref pr)

    let locks = unwrap pr.locks
    let keys  = unwrap pr.keys

    // Lock 0 (0,5,3,4,3) vs Key 0 (5,0,2,1,3): overlap col4: 3+3=6
    Swag.require(not locks[0].fits(keys[0]))
    // Lock 0 vs Key 1 (4,3,4,0,2): overlap col1: 5+3=8
    Swag.require(not locks[0].fits(keys[1]))
    // Lock 0 vs Key 2 (3,0,2,0,1): fit
    Swag.require(locks[0].fits(keys[2]))
    // Lock 1 (1,2,0,5,3) vs Key 0: overlap col0: 1+5=6
    Swag.require(not locks[1].fits(keys[0]))
    // Lock 1 vs Key 1: fit
    Swag.require(locks[1].fits(keys[1]))
    // Lock 1 vs Key 2: fit
    Swag.require(locks[1].fits(keys[2]))
}

// reverse-view iteration in key parsing (exercises reverse loop)
#test
{
    // Verify key parsing uses .reversed() correctly
    let keyStr =
        """
            .....
            .....
            .....
            .....
            .....
            #.#.#
            #####
            """
    var pr = parse(keyStr)
    defer parseFree(ref pr)
    Swag.require(pr.keyCount == 1_u32)
    let keys = unwrap pr.keys
    // Only bottom 2 rows have '#' → heights should be 1 for cols 0,2,4
    Swag.require(keys[0].col[0] == 1)
    Swag.require(keys[0].col[1] == 0)
    Swag.require(keys[0].col[2] == 1)
    Swag.require(keys[0].col[3] == 0)
    Swag.require(keys[0].col[4] == 1)
}

// Cast chain: u8 → u32 comparison in fits (exercises cast codegen)
#test
{
    var lock: Heights
    lock.col[0] = 4
    var key: Heights
    key.col[0] = 2
    // cast(u32, 4) + cast(u32, 2) = 6 > 5 → overlap
    Swag.require(not lock.fits(key))
    key.col[0] = 1
    // cast(u32, 4) + cast(u32, 1) = 5 ≤ 5 → fits
    Swag.require(lock.fits(key))
}
