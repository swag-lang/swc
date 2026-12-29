#global private

// Real-life example: a heap-backed dynamic string that drives every
// lifecycle hook — opSet to build from a string literal, opPostCopy to
// deep-copy the owned buffer on assignment, opPostMove to fix up the
// destination after a move, opDrop to release the heap buffer, plus
// opIndex / opIndexSet / opAssign("+=") / opEquals for day-to-day use.

const MinCapacity = 8_u64

struct DynString
{
    data:     maybe [*] u8
    count:    u64
    capacity: u64
}

// ---------------------------------------------------------------------------
// Internal helpers. These operate on raw storage and deliberately do NOT
// call any operator overload hook: they are used from inside the methods below.
// ---------------------------------------------------------------------------

func reserve(s: *DynString, want: u64)
{
    if want <= s.capacity
    {
        return
    }

    var newCap = s.capacity
    if newCap < MinCapacity
    {
        newCap = MinCapacity
    }
    while newCap < want
    {
        newCap *= 2
    }

    if s.data
    {
        s.data = cast(maybe [*] u8, testRealloc(s.data, newCap))
    }
    else
    {
        s.data = cast(maybe [*] u8, testAlloc(newCap))
    }
    s.capacity = newCap
}

func storeBytes(s: *DynString, src: [*] const u8, len: u64)
{
    reserve(s, len)
    let data = unwrap s.data
    for i in len
    {
        data[i] = src[i]
    }
    s.count = len
}

func appendBytes(s: *DynString, src: maybe [*] const u8, len: u64)
{
    if len == 0
    {
        return
    }
    reserve(s, s.count + len)
    let data = unwrap s.data
    let from = unwrap src
    for i in len
    {
        data[s.count + i] = from[i]
    }
    s.count += len
}

// ---------------------------------------------------------------------------
// Struct operator overloads
// ---------------------------------------------------------------------------

impl DynString
{
    // Release the owned buffer. Called at end-of-scope and before copy-assign.
    mtd opDrop()
    {
        if .data
        {
            testFree(.data)
            .data = null
        }
        .count    = 0
        .capacity = 0
    }

    // Called on the destination right after a bytewise copy of the source.
    // The raw copy left both objects sharing the same buffer, so we clone it
    // here to restore the invariant that each DynString owns its data.
    mtd opPostCopy()
    {
        if .count == 0
        {
            .data     = null
            .capacity = 0
            return
        }

        let oldData = unwrap .data
        .data     = null
        .capacity = 0
        reserve(me, .count)
        let data = unwrap .data
        for i in .count
        {
            data[i] = oldData[i]
        }
    }

    // Called on the destination right after a bytewise move. The raw bytes
    // already describe a valid owning string, so nothing to fix up here.
    // The moved-from source is skipped by the drop machinery.
    mtd opPostMove() {}

    // Build from a string literal: `s = "hello"` when s is a DynString.
    mtd opSet(text: string)
    {
        .data     = null
        .count    = 0
        .capacity = 0

        let len = cast(u64, text.count)
        if len == 0
        {
            return
        }
        storeBytes(me, cast([*] const u8, text.buffer), len)
    }

    // Read a byte: `let c = s[i]`
    mtd opIndex(index: u64)->u8
    {
        Swag.assert(index < .count)
        return .data![index]
    }

    // Write a byte: `s[i] = c`
    mtd opIndexSet(index: u64, value: u8)
    {
        Swag.assert(index < .count)
        let data = unwrap .data
        data[index] = value
    }

    // Append: `s += "world"`
    mtd opAssign!{op: Swag.Operator}(text: string)
        when op == .AddAssign
    {
        let len = cast(u64, text.count)
        if len > 0
        {
            appendBytes(me, cast([*] const u8, text.buffer), len)
        }
    }

    // Append: `s += other`
    mtd opAssign!{op: Swag.Operator}(other: DynString)
        when op == .AddAssign
    {
        if other.count > 0
        {
            appendBytes(me, other.data, other.count)
        }
    }

    // Byte-exact equality: `s == other`
    mtd opEquals(other: DynString)->bool
    {
        if .count != other.count
        {
            return false
        }
        if .count == 0
        {
            return true
        }
        let data      = unwrap .data
        let otherData = unwrap other.data
        for i in .count
        {
            if data[i] != otherData[i]
            {
                return false
            }
        }
        return true
    }
}

// ---------------------------------------------------------------------------
// Test: opSet builds, opDrop frees, content is reachable via .count / []
// ---------------------------------------------------------------------------

#test
{
    var s: DynString
    s = "hello"

    Swag.require(s.count == 5)
    Swag.require(s.capacity >= 5)
    Swag.require(s[0] == 'h'_u8)
    Swag.require(s[4] == 'o'_u8)
}

#test
{
    var s: DynString = "hello"

    Swag.require(s.count == 5)
    Swag.require(s.capacity >= 5)
    Swag.require(s[0] == 'h'_u8)
    Swag.require(s[4] == 'o'_u8)
}

// ---------------------------------------------------------------------------
// Test: opPostCopy clones the buffer, so mutating one side leaves the
// other untouched. Both ends must free independently at scope exit.
// ---------------------------------------------------------------------------

#test
{
    var src: DynString
    src = "alpha"
    var dst: DynString
    dst = src     // copy-assign: triggers opPostCopy on dst

    Swag.require(src.count == 5)
    Swag.require(dst.count == 5)
    Swag.require(src.data != dst.data)     // distinct heap buffers

    dst[0] = 'A'_u8
    Swag.require(dst[0] == 'A'_u8)
    Swag.require(src[0] == 'a'_u8)     // original untouched
}

// ---------------------------------------------------------------------------
// Test: opPostMove transfers ownership; no double-free.
// ---------------------------------------------------------------------------

#test
{
    var src: DynString
    src = "transfer"
    var dst: DynString
    dst = #move src

    Swag.require(dst.count == 8)
    Swag.require(dst[0] == 't'_u8)
    Swag.require(dst[7] == 'r'_u8)

    // src was moved-from; it won't be opDrop'd at scope exit, so dst owns the
    // sole buffer. Rebind src to prove it is still a usable DynString.
    src = "reused"
    Swag.require(src.count == 6)
    Swag.require(src[0] == 'r'_u8)
}

// ---------------------------------------------------------------------------
// Test: opIndex / opIndexSet — mutate bytes through indexing.
// ---------------------------------------------------------------------------

#test
{
    var s: DynString
    s = "abcdef"

    // Uppercase each byte via opIndex + opIndexSet
    for i in s.count
    {
        let c = s[i]
        s[i] = c - ('a'_u8 - 'A'_u8)
    }

    Swag.require(s.count == 6)
    Swag.require(s[0] == 'A'_u8)
    Swag.require(s[1] == 'B'_u8)
    Swag.require(s[5] == 'F'_u8)
}

// ---------------------------------------------------------------------------
// Test: opAssign("+=") appending literals and other DynStrings, including
// growth past the initial capacity.
// ---------------------------------------------------------------------------

#test
{
    var s: DynString
    s = "foo"
    let startCap = s.capacity

    s += "-"
    s += "bar"
    Swag.require(s.count == 7)
    Swag.require(s[0] == 'f'_u8)
    Swag.require(s[3] == '-'_u8)
    Swag.require(s[6] == 'r'_u8)

    // Append another DynString by const reference.
    var tail: DynString
    tail = "-baz"
    s    += tail
    Swag.require(s.count == 11)
    Swag.require(s[7] == '-'_u8)
    Swag.require(s[10] == 'z'_u8)

    // Force at least one grow past the initial capacity.
    var wide: DynString
    wide = "x"
    for _ in 40
    {
        wide += "y"
    }
    Swag.require(wide.count == 41)
    Swag.require(wide.capacity > startCap)
    Swag.require(wide[0] == 'x'_u8)
    Swag.require(wide[40] == 'y'_u8)
}

// ---------------------------------------------------------------------------
// Test: opEquals compares by content, independent of capacity / allocation.
// ---------------------------------------------------------------------------

#test
{
    var a: DynString
    a = "match"
    var b: DynString
    b += "ma"
    b += "tch"

    Swag.require(a == b)     // same content, different allocations
    Swag.require(a.data != b.data)

    var c: DynString
    c = "MATCH"
    Swag.require(not (a == c))

    var d: DynString
    d = "matchx"
    Swag.require(not (a == d))
}

// ---------------------------------------------------------------------------
// Test: empty-string edge cases exercise the opSet / opPostCopy / opDrop
// paths with a zero-length buffer.
// ---------------------------------------------------------------------------

#test
{
    var empty: DynString
    empty = ""
    Swag.require(empty.count == 0)
    Swag.require(empty.data == null)

    var copy: DynString
    copy = empty     // opPostCopy on empty payload
    Swag.require(copy.count == 0)
    Swag.require(copy.data == null)

    copy += "kick"
    Swag.require(copy.count == 4)
    Swag.require(empty.count == 0)
    Swag.require(copy[0] == 'k'_u8)
}
