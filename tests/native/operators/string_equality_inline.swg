#global private

var g_BufferA: [96] u8
var g_BufferB: [96] u8

// A string over `count` bytes of `buffer`, each holding a letter derived from its position.
func fill(buffer: *[96] u8, count: u64)->string
{
    for i in count
    {
        (deref buffer)[i] = cast(u8, 97 + i % 26)
    }

    return Swag.makeString(ref (deref buffer)[0], count)
}

// Keeps the operands out of constant folding so both sides are runtime strings.
#[Swag.NoInline]
func equal(left, right: string)->bool => left == right

#[Swag.NoInline]
func different(left, right: string)->bool => left != right

#[Swag.NoInline]
func runtimeEqual(left, right: maybe string)->bool
{
    // Taking its address requires the embedded declaration even if direct calls have an intrinsic fallback.
    let compare = ref Swag.stringCmp
    return compare(left, right)
}

// Equal and unequal lengths, a shared buffer, separate buffers, and the empty string, across
// every size class the byte comparison handles (1 to 3, 4 to 7, 8 to 15, 16 to 32, over 32).
#test
{
    for count in 70
    {
        let left  = fill(ref g_BufferA, count)
        let right = fill(ref g_BufferB, count)

        // Separate buffers with the same bytes.
        Swag.require(equal(left, right))
        Swag.require(runtimeEqual(left, right))
        Swag.require(not different(left, right))
        Swag.require(left == right)
        Swag.require(not (left != right))

        // One buffer seen twice.
        Swag.require(equal(left, left))
        Swag.require(not different(left, left))

        // A shorter view of the same buffer has a different length.
        if count > 0
        {
            let shorter = Swag.makeString(ref g_BufferB[0], count - 1)
            Swag.require(not equal(left, shorter))
            Swag.require(different(shorter, left))
            Swag.require(not runtimeEqual(shorter, left))
            Swag.require(shorter != left)
            Swag.require(not (shorter == left))
        }

        // One byte flipped at each position, so the head and the tail of an overlapping read both matter.
        for at in count
        {
            g_BufferB[at] ^= 0x20
            Swag.require(not equal(left, right))
            Swag.require(different(left, right))
            Swag.require(not runtimeEqual(left, right))
            Swag.require(left != right)
            Swag.require(not (left == right))
            g_BufferB[at] ^= 0x20
        }

        Swag.require(equal(left, right))
    }
}

// Empty strings compare equal whatever their pointers, and never equal a non-empty string.
#test
{
    let empty = Swag.makeString(ref g_BufferA[0], 0)
    let other = Swag.makeString(ref g_BufferB[16], 0)
    let nothing: string = ""
    let word  = fill(ref g_BufferA, 5)

    Swag.require(equal(empty, other))
    Swag.require(equal(empty, nothing))
    Swag.require(equal(nothing, other))
    Swag.require(runtimeEqual(null, other))
    Swag.require(not different(empty, other))
    Swag.require(not equal(empty, word))
    Swag.require(different(word, nothing))
}

// A result used as a condition must still branch correctly through the inline fast paths.
#test
{
    let a    = fill(ref g_BufferA, 12)
    let b    = fill(ref g_BufferB, 12)
    var hits = 0
    for i in 4
    {
        if equal(a, b)
        {
            hits += 1
        }

        if different(a, b)
        {
            hits += 100
        }

        g_BufferB[i * 3] ^= 1
        if equal(a, b)
        {
            hits += 10000
        }

        g_BufferB[i * 3] ^= 1
    }

    Swag.require(hits == 4)
}
