#global private

// 'maybe' and 'const' are prefixes that apply to the type that follows them.

struct Point { x, y: s32 }

// Nullable types.
var Maybe0: maybe *s32
var Maybe1: *maybe *s32
var Maybe2: maybe string
var Maybe3: maybe [..] s32
var Maybe4: [..] maybe *s32
var Maybe5: [4] maybe *s32
var Maybe6: maybe [*] s32
var Maybe7: maybe func(s32)->s32
var Maybe8: maybe cstring
var Maybe9: maybe const any

// 'const' sits directly before the type it makes read-only.
var Const0: *const Point
var Const1: [..] const s32
var Const2: [4] const s32
var Const3: [*] const u8
var Const4: **const Point
var Const5: *const (*const Point)
var Const6: *const ([4] s32)
var Const7: [..] const (*Point)
var Const8: const any
var Const9: const cstring

// Both together.
var Both0: maybe *const Point
var Both1: *const maybe *Point
var Both2: maybe [..] const maybe *Point
var Both3: [3, 2] const s32
var Both4: [?] const s32 = [1, 2, 3]

// 'maybe' is reserved and only names the nullable type prefix.
func identifierMaybe()
{
    let value  = 1
    let other  = value + 1
    var maybe2: maybe string
    Swag.require(other == 2)
}

// An alias and a function signature use the same grammar.
alias MaybePoint = maybe *const Point
alias PointSlice = [..] const Point
func takeMaybe(x: maybe *const Point, y: [..] const maybe *Point)->maybe string => null
