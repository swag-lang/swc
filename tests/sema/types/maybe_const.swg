#global private

// 'maybe' and 'const' are type prefixes: each applies to the type that follows it.

struct Point { x, y: s32 }

// 'maybe *T' is a nullable pointer; '*maybe *T' is a pointer to a nullable slot.
alias A0 = maybe *s32
alias A1 = *maybe *s32
alias A2 = maybe string
alias A3 = [..] maybe *s32
alias A4 = maybe [..] s32
alias A5 = [2] maybe *s32

#assert(#nameof(A0) == "maybe *s32")
#assert(#nameof(A1) == "*maybe *s32")
#assert(#nameof(A2) == "maybe string")
#assert(#nameof(A3) == "[..] maybe *s32")
#assert(#nameof(A4) == "maybe [..] s32")
#assert(#nameof(A5) == "[2] maybe *s32")

#assert(A0 == maybe *s32)
#assert(A1 == *maybe *s32)
#assert(A1 != maybe *s32)
#assert(A2 == maybe string)
#assert(A3 == #type [..] maybe *s32)
#assert(A4 == maybe [..] s32)
#assert(A5 == #type [2] maybe *s32)

// 'const' sits directly before the type it makes read-only.
alias B0 = *const Point
alias B1 = [..] const s32
alias B2 = [4] const s32
alias B3 = [*] const u8
alias B4 = **const Point
alias B5 = *const (*Point)
alias B6 = *const ([4] s32)
alias B7 = maybe *const Point
alias B8 = maybe [..] const s32

#assert(#nameof(B0) == "*const Point")
#assert(#nameof(B1) == "[..] const s32")
#assert(#nameof(B2) == "[4] const s32")
#assert(#nameof(B3) == "[*] const u8")
#assert(#nameof(B4) == "**const Point")
#assert(#nameof(B5) == "*const (*Point)")
#assert(#nameof(B6) == "*const ([4] s32)")
#assert(#nameof(B7) == "maybe *const Point")
#assert(#nameof(B8) == "maybe [..] const s32")

#assert(B0 == *const Point)
#assert(B0 != *Point)
#assert(B1 == #type [..] const s32)
#assert(B1 != #type [..] s32)
#assert(B2 == #type [4] const s32)
#assert(B4 == **const Point)
#assert(B4 != *const (*Point))
#assert(B7 == maybe *const Point)

// The pointee is read-only, not the pointer: it can be reassigned, and the element it reads
// keeps the value of the element it points to.
func readOnlyPointee(point: *const Point)->s32
{
    var local        = point
    var other: Point = {7, 8}
    local = ref other
    return local.x + point.y
}

func readOnlySlice(values: [..] const s32)->s32
{
    var total = 0
    for v in values
    {
        total += v
    }
    return total
}

func readOnlyArray(values: [3] const s32)->s32 => values[0] + values[2]

func semaTest001()
{
    var p: Point = {1, 2}
    Swag.require(readOnlyPointee(ref p) == 9)

    var values = [1, 2, 3]
    Swag.require(readOnlySlice(values) == 6)

    var array: [3] const s32 = [4, 5, 6]
    Swag.require(readOnlyArray(array) == 10)
}

// Nullable conversions: a value converts to the 'maybe' type, and 'orelse' unwraps it.
func widenPointer(value: *s32)->maybe *s32               => value
func widenString(value: string)->maybe string            => value
func widenSlice(value: [..] s32)->maybe [..] s32         => value
func widenConst(value: *const Point)->maybe *const Point => value
func widenSlot(value: *maybe *s32)->*maybe *s32          => value

func semaTest002()
{
    var storage = 7
    let ptr     = ref storage
    let widened = widenPointer(ptr)
    Swag.require(widened != null)
    Swag.require(deref widened == 7)

    let none: maybe *s32 = null
    Swag.require(none == null)
    Swag.require(deref (none orelse ptr) == 7)

    let text: maybe string = widenString("abc")
    Swag.require((text orelse "") == "abc")

    var values = [1, 2, 3]
    let slice: maybe [..] s32 = widenSlice(values)
    Swag.require(slice != null)

    var point: Point = {3, 4}
    let cp = widenConst(ref point)
    Swag.require(cp != null)

    var holder: maybe *s32 = ptr
    let slot = widenSlot(ref holder)
    Swag.require(deref slot != null)
    deref slot = null
    Swag.require(holder == null)
}

// Nullable type expressions also work in ordinary value expressions.
func semaTest003()
{
    let factor = 4
    var other  = factor * 2
    other += factor
    Swag.require(other == 12)

    let maybeName: maybe string = "x"
    Swag.require(maybeName != null)
}
