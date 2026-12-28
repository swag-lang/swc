#global private

// Advent of Code 2024 Day 11: stones with numbers transform each "blink".
// If 0 → becomes 1. If even digits → splits into two halves. Otherwise × 2024.
// Part 1: count stones after 25 blinks. Part 2: after 75 blinks.
// Exercises: #returntype, #run compile-time, closures, orelse,
// heap allocation, explicit cleanup, typed variadic.

const SampleInput = "125 17"
const TinyInput   = "0 1 10 99 999"
const SingleInput = "0"

// ---------------------------------------------------------------------------
// Compile-time: precompute powers of 10 via #run
// ---------------------------------------------------------------------------

const MaxPow = 20_u32

func buildPow10()->[MaxPow] u64
{
    var result: #returntype
    result[0] = 1
    for i in 1 until MaxPow
    {
        result[i] = result[i - 1] * 10
    }
    return result
}

const Pow10 = #run buildPow10()
#assert(Pow10[0] == 1)
#assert(Pow10[3] == 1000)
#assert(Pow10[6] == 1000000)

// ---------------------------------------------------------------------------
// Digit helpers
// ---------------------------------------------------------------------------

func digitCount(n: u64)->u32
{
    for i in 1 until MaxPow
    {
        if n < Pow10[i]
        {
            return cast(u32, i)
        }
    }
    return 1
}

struct SplitResult
{
    left:  u64
    right: u64
}

func splitHalf(n: u64, digits: u32)->SplitResult
{
    let div = Pow10[digits / 2]
    return {left: n / div, right: n % div}
}

// ---------------------------------------------------------------------------
// StoneMap: open-addressing hash map (stone value → count)
// ---------------------------------------------------------------------------

const MapCap = 4096_u32

struct StoneMap
{
    keys:   maybe [*] u64
    counts: maybe [*] u64
    alive:  maybe [*] bool
    used:   u32
}

func mapInit()->StoneMap
{
    var result: #returntype
    result.keys   = cast(maybe [*] u64, testAlloc(cast(u64, MapCap) * #sizeof(u64)))
    result.counts = cast(maybe [*] u64, testAlloc(cast(u64, MapCap) * #sizeof(u64)))
    result.alive  = cast(maybe [*] bool, testAlloc(cast(u64, MapCap) * #sizeof(bool)))
    result.used   = 0
    let alive  = unwrap result.alive
    let counts = unwrap result.counts
    for i in MapCap
    {
        alive[i]  = false
        counts[i] = 0
    }
    return result
}

func mapFree(m: *StoneMap)
{
    if m.keys
    {
        testFree(m.keys)
    }
    if m.counts
    {
        testFree(m.counts)
    }
    if m.alive
    {
        testFree(m.alive)
    }
}

func mapIsEmpty(m: *StoneMap)->bool
{
    return m.used == 0
}

func mapProbe(m: *StoneMap, key: u64)->u32
{
    var h = key ^ (key >> 16)
    h *= 0x45D9F3B
    h ^= h >> 16
    var idx   = cast(u32, (h % cast(u64, MapCap)))
    let alive = unwrap m.alive
    let keys  = unwrap m.keys
    for _ in MapCap
    {
        if not alive[idx] or keys[idx] == key
        {
            return idx
        }
        idx = (idx + 1) % MapCap
    }
    Swag.assert(false)
    return 0
}

// Lookup returning a nullable pointer — enables orelse
func mapLookup(m: *StoneMap, key: u64)->maybe *u64
{
    let idx   = mapProbe(m, key)
    let alive = unwrap m.alive
    let keys  = unwrap m.keys
    if alive[idx] and keys[idx] == key
    {
        return ref m.counts![idx]
    }
    return null
}

func mapAdd(m: *StoneMap, key: u64, count: u64)
{
    let idx    = mapProbe(m, key)
    let alive  = unwrap m.alive
    let keys   = unwrap m.keys
    let counts = unwrap m.counts
    if alive[idx] and keys[idx] == key
    {
        counts[idx] += count
        return
    }
    keys[idx]   = key
    counts[idx] = count
    alive[idx]  = true
    m.used      += 1
}

func mapClear(m: *StoneMap)
{
    let alive  = unwrap m.alive
    let counts = unwrap m.counts
    for index in MapCap
    {
        alive[index]  = false
        counts[index] = 0
    }
    m.used = 0
}

func mapTotal(m: *StoneMap)->u64
{
    var total: u64
    let alive  = unwrap m.alive
    let counts = unwrap m.counts
    for i in MapCap
    {
        if alive[i]
        {
            total += counts[i]
        }
    }
    return total
}

// ---------------------------------------------------------------------------
// Closure-based iteration: visit each (key, count) pair
// ---------------------------------------------------------------------------

alias StoneVisitor = func||(u64, u64)

func forEachStone(m: *StoneMap, cb: StoneVisitor)
{
    let alive  = unwrap m.alive
    let keys   = unwrap m.keys
    let counts = unwrap m.counts
    for i in MapCap
    {
        if alive[i]
        {
            cb(keys[i], counts[i])
        }
    }
}

// ---------------------------------------------------------------------------
// Blink simulation
// ---------------------------------------------------------------------------

const Multiplier = 2024_u64

func blinkStone(stone: u64, count: u64, dst: *StoneMap)
{
    if stone == 0
    {
        mapAdd(dst, 1, count)
        return
    }

    let digs = digitCount(stone)
    if digs % 2 == 0
    {
        let half = splitHalf(stone, digs)
        mapAdd(dst, half.left, count)
        mapAdd(dst, half.right, count)
        return
    }

    mapAdd(dst, stone * Multiplier, count)
}

func blinkOnce(src: *StoneMap, dst: *StoneMap)
{
    mapClear(dst)
    let alive  = unwrap src.alive
    let keys   = unwrap src.keys
    let counts = unwrap src.counts
    for i in MapCap
    {
        if alive[i]
        {
            blinkStone(keys[i], counts[i], dst)
        }
    }
}

// ---------------------------------------------------------------------------
// Parsing: typed variadic for fixed-size initialisation
// ---------------------------------------------------------------------------

func mapFromValues(values: u64...)->StoneMap
{
    var result: #returntype = mapInit()
    for v in values
    {
        mapAdd(ref result, v, 1)
    }
    return result
}

func parseInput(text: string)->StoneMap
{
    var result: #returntype = mapInit()
    let bytes = cast([..] const u8, text)
    var acc:    u64
    var inNum = false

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
            mapAdd(ref result, acc, 1)
            acc   = 0
            inNum = false
        }
    }

    if inNum
    {
        mapAdd(ref result, acc, 1)
    }
    return result
}

// ---------------------------------------------------------------------------
// Solver
// ---------------------------------------------------------------------------

struct BlinkResult
{
    after6:  u64
    after25: u64
    after75: u64
}

func currentMap(a: *StoneMap, b: *StoneMap, step: u32)->*StoneMap
{
    if step % 2 == 0
    {
        return a
    }
    return b
}

func solve(text: string)->BlinkResult
{
    var a = parseInput(text)
    var b = mapInit()
    var result: #returntype

    for i in 75
    {
        let cur = currentMap(ref a, ref b, cast(u32, i))
        if i == 6
        {
            result.after6 = mapTotal(cur)
        }
        if i == 25
        {
            result.after25 = mapTotal(cur)
        }

        if i % 2 == 0
        {
            blinkOnce(ref a, ref b)
        }
        else
        {
            blinkOnce(ref b, ref a)
        }
    }

    let final = currentMap(ref a, ref b, 75)
    result.after75 = mapTotal(final)
    mapFree(ref a)
    mapFree(ref b)
    return result
}

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

// Test compile-time power table
#test
{
    Swag.require(Pow10[0] == 1_u64)
    Swag.require(Pow10[1] == 10_u64)
    Swag.require(Pow10[9] == 1000000000_u64)
}

// Test digit counting
#test
{
    Swag.require(digitCount(0) == 1_u32)
    Swag.require(digitCount(1) == 1_u32)
    Swag.require(digitCount(9) == 1_u32)
    Swag.require(digitCount(10) == 2_u32)
    Swag.require(digitCount(99) == 2_u32)
    Swag.require(digitCount(100) == 3_u32)
    Swag.require(digitCount(1000) == 4_u32)
    Swag.require(digitCount(123456) == 6_u32)
}

// Test split
#test
{
    let s = splitHalf(1234, 4)
    Swag.require(s.left == 12_u64)
    Swag.require(s.right == 34_u64)
    let s2 = splitHalf(1000, 4)
    Swag.require(s2.left == 10_u64)
    Swag.require(s2.right == 0_u64)
}

// Test StoneMap basics and orelse
#test
{
    var m = mapInit()
    Swag.require(mapIsEmpty(ref m))

    mapAdd(ref m, 42, 5)
    Swag.require(not mapIsEmpty(ref m))

    var zero: u64 = 0
    let p         = mapLookup(ref m, 42) orelse ref zero
    Swag.require(deref p == 5_u64)

    let q = mapLookup(ref m, 999) orelse ref zero
    Swag.require(deref q == 0_u64)

    mapAdd(ref m, 42, 3)
    let r = mapLookup(ref m, 42) orelse ref zero
    Swag.require(deref r == 8_u64)

    Swag.require(mapTotal(ref m) == 8_u64)
    mapFree(ref m)
}

// Test typed variadic constructor
#test
{
    var m = mapFromValues(0_u64, 1, 10, 99, 999)
    Swag.require(mapTotal(ref m) == 5_u64)
    var zero: u64 = 0
    Swag.require(deref (mapLookup(ref m, 0) orelse ref zero) == 1_u64)
    Swag.require(deref (mapLookup(ref m, 10) orelse ref zero) == 1_u64)
    mapFree(ref m)
}

// Test closure-based iteration
#test
{
    var m = mapInit()
    mapAdd(ref m, 10, 2)
    mapAdd(ref m, 20, 3)

    var sum: u64 = 0
    let pSum     = ref sum
    let cb:  StoneVisitor = func|pSum|(key: u64, count: u64)
    {
        deref pSum += key * count
    }
    forEachStone(ref m, cb)
    Swag.require(sum == 80_u64)
    mapFree(ref m)
}

// Test single blink: 0 → 1
#test
{
    var a = mapInit()
    mapAdd(ref a, 0, 1)
    var b = mapInit()
    blinkOnce(ref a, ref b)
    var zero: u64 = 0
    Swag.require(deref (mapLookup(ref b, 1) orelse ref zero) == 1_u64)
    Swag.require(mapTotal(ref b) == 1_u64)
    mapFree(ref a)
    mapFree(ref b)
}

// Test single blink: even digits → split
#test
{
    var a = mapInit()
    mapAdd(ref a, 1234, 1)
    Swag.require(mapTotal(ref a) == 1_u64)

    var b = mapInit()
    blinkOnce(ref a, ref b)
    Swag.require(mapTotal(ref b) == 2_u64)

    var zero: u64 = 0
    let p12       = mapLookup(ref b, 12)
    let p34       = mapLookup(ref b, 34)
    Swag.require(p12 != null)
    Swag.require(p34 != null)
    Swag.require(deref (p12 orelse ref zero) == 1_u64)
    Swag.require(deref (p34 orelse ref zero) == 1_u64)
    mapFree(ref a)
    mapFree(ref b)
}

// Test single blink: odd digits → multiply by 2024
#test
{
    var a = mapInit()
    mapAdd(ref a, 125, 1)
    var b = mapInit()
    blinkOnce(ref a, ref b)
    var zero: u64 = 0
    Swag.require(deref (mapLookup(ref b, 253000) orelse ref zero) == 1_u64)
    mapFree(ref a)
    mapFree(ref b)
}

// Test sample input after 6 and 25 blinks
#test
{
    let result = solve(SampleInput)
    Swag.require(result.after6 == 22_u64)
    Swag.require(result.after25 == 55312_u64)
}

// Test single zero stone
#test
{
    let result = solve(SingleInput)
    Swag.require(result.after6 > 0_u64)
}

// Test map clear
#test
{
    var m = mapInit()
    mapAdd(ref m, 1, 10)
    mapAdd(ref m, 2, 20)
    Swag.require(mapTotal(ref m) == 30_u64)
    mapClear(ref m)
    Swag.require(mapIsEmpty(ref m))
    Swag.require(mapTotal(ref m) == 0_u64)
    mapFree(ref m)
}
