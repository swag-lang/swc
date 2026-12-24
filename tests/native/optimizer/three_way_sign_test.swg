#global private

// A three-way compare whose sign is only tested against zero branches on the compare itself.
// The sign reaches the backend once an `opCompare` or a comparison function is inlined, where
// the source rule on `(x <=> y) op 0` cannot see it. Each relation, signed and unsigned keys,
// and a compare whose operands the backend exchanges must answer as the relation written
// directly. A float sign and a sign that is also returned keep their own code.

struct Key
{
    value: u32
}

impl Key
{
    mtd const opEquals(other: Key)->bool => .value == other.value
    mtd const opCompare(other: Key)->s32 => .value <=> other.value
}

struct SignedKey
{
    value: s64
}

impl SignedKey
{
    mtd const opEquals(other: SignedKey)->bool => .value == other.value
    mtd const opCompare(other: SignedKey)->s32 => .value <=> other.value
}

#[Swag.Optimize(true), Swag.NoInline]
func keyLess(a, b: Key)->bool => (a <=> b) < 0
#[Swag.Optimize(true), Swag.NoInline]
func keyLessEqual(a, b: Key)->bool => (a <=> b) <= 0
#[Swag.Optimize(true), Swag.NoInline]
func keyGreater(a, b: Key)->bool => (a <=> b) > 0
#[Swag.Optimize(true), Swag.NoInline]
func keyGreaterEqual(a, b: Key)->bool => (a <=> b) >= 0
#[Swag.Optimize(true), Swag.NoInline]
func keyEqual(a, b: Key)->bool => (a <=> b) == 0
#[Swag.Optimize(true), Swag.NoInline]
func keyNotEqual(a, b: Key)->bool => (a <=> b) != 0

#[Swag.Optimize(true), Swag.NoInline]
func signedLess(a, b: SignedKey)->bool => (a <=> b) < 0
#[Swag.Optimize(true), Swag.NoInline]
func signedGreaterEqual(a, b: SignedKey)->bool => (a <=> b) >= 0
#[Swag.Optimize(true), Swag.NoInline]
func signedGreater(a, b: SignedKey)->bool => (a <=> b) > 0

// The sign of a comparison function tested in a loop: the shift loop of an insertion
// sort, whose compare reads the element from memory.
#[Swag.Optimize(true), Swag.NoInline]
func countBefore(values: [..] const Key, limit: Key)->u64
{
    var count = 0_u64
    for i in values.count
    {
        let compare = func(x, y: Key)->s32 => x <=> y
        if compare(values[i], limit) < 0
        {
            count += 1
        }
    }

    return count
}

#[Swag.Optimize(true), Swag.NoInline]
func countAfter(values: [..] const Key, limit: Key)->u64
{
    var count = 0_u64
    for i in values.count
    {
        if (limit <=> values[i]) < 0
        {
            count += 1
        }
    }

    return count
}

// Counterexamples: the sign is also returned, and an unordered float pair gives -1.
#[Swag.Optimize(true), Swag.NoInline]
func signAndLess(a, b: Key, less: *bool)->s32
{
    let sign = a <=> b
    deref less = sign < 0
    return sign
}

#[Swag.Optimize(true), Swag.NoInline]
func floatOrderZero(a, b: f32)->bool
{
    let compare = func(x, y: f32)->s32 => x <=> y
    return compare(a, b) == 0
}

#test
{
    let values: [8] u32 = [0, 1, 2, 0x7FFFFFFF, 0x80000000, 0xFFFFFFFE, 0xFFFFFFFF, 5]
    for x in values
    {
        for y in values
        {
            let a = Key{x}
            let b = Key{y}
            Swag.require(keyLess(a, b) == (x < y))
            Swag.require(keyLessEqual(a, b) == (x <= y))
            Swag.require(keyGreater(a, b) == (x > y))
            Swag.require(keyGreaterEqual(a, b) == (x >= y))
            Swag.require(keyEqual(a, b) == (x == y))
            Swag.require(keyNotEqual(a, b) == (x != y))

            var less = false
            let sign = signAndLess(a, b, ref less)
            Swag.require(less == (x < y))
            Swag.require(sign == (x < y ? -1 : (x > y ? 1 : 0)))
        }
    }

    let signed: [7] s64 = [Swag.S64.Min, -2, -1, 0, 1, 2, Swag.S64.Max]
    for x in signed
    {
        for y in signed
        {
            Swag.require(signedLess(SignedKey{x}, SignedKey{y}) == (x < y))
            Swag.require(signedGreaterEqual(SignedKey{x}, SignedKey{y}) == (x >= y))
            Swag.require(signedGreater(SignedKey{x}, SignedKey{y}) == (x > y))
        }
    }

    var keys: [8] Key
    for i in 8
    {
        keys[i] = Key{values[i]}
    }

    Swag.require(countBefore(keys[0 until 8], Key{2}) == 2)
    Swag.require(countBefore(keys[0 until 8], Key{0}) == 0)
    Swag.require(countAfter(keys[0 until 8], Key{2}) == 5)
    Swag.require(countAfter(keys[0 until 8], Key{0}) == 7)

    let nan = cast #bit (f32, 0x7FC00000_u32)
    Swag.require(floatOrderZero(1.0, 1.0))
    Swag.require(not floatOrderZero(1.0, 2.0))
    Swag.require(floatOrderZero(nan, 1.0) == ((nan <=> 1.0_f32) == 0))
}
