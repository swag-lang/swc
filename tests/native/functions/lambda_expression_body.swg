#global private

// The expression body of a function literal is a returned value: it converts to the return type
// the literal declares, or to the one its binding gives it, like the operand of a 'return'.

struct Wide
{
    a, b: u32
    c:    [3] u64
}

struct Tiny
{
    a, b: u8
}

struct Register
{
    a: u32
    b: u64
}

struct Mixed
{
    a: f32
    b: s64
}

struct OverLimit
{
    a: u64
    b: u64
    c: u8
}

struct Outer
{
    head:  u8
    inner: Wide
    tail:  [2] Tiny
}

struct Generic!{T}
{
    first:  T
    second: u64
}

alias WideMaker    = func(u32)->Wide
alias WideClosure  = func||(u32)->Wide
alias WideFallible = func(u32)->Wide fail

struct ExprBodyError
{
    code: u32
}

// An owning text built through an implicit 'opSet', the way 'String' is.
struct Text
{
    bytes:  [32] u8
    length: u64
}

impl Text
{
    #[Swag.Implicit]
    mtd opSet(value: string)
    {
        .length = value.count
        Swag.memcpy(cast([*] u8, ref .bytes[0]), value.buffer, value.count)
    }

    mtd const view()->string => Swag.makeString(cast([*] const u8, ref .bytes[0]), .length)
}

var OwnedCopies: s32
var OwnedDrops:  s32

struct Owned
{
    value: u64
    pad:   [4] u64
}

impl Owned
{
    mtd opPostCopy() { OwnedCopies += 1 }

    mtd opDrop()
    {
        if .value != 0
        {
            OwnedDrops += 1
        }
    }
}

var SharedValues: [4] s32 = [1, 2, 3, 4]
var SharedText:   string  = "shared"

func namedWide(enc: u32)->Wide => {a: 7, b: enc}

func requireWide(value: Wide, b: u32)
{
    Swag.require(value.a == 7)
    Swag.require(value.b == b)
    Swag.require(value.c[0] == 0 and value.c[1] == 0 and value.c[2] == 0)
}

func callWide(make: WideMaker, value: u32)->Wide      => make(value)
func callClosure(make: WideClosure, value: u32)->Wide => make(value)
func makeWide()->WideMaker => func(enc) => {a: 7, b: enc}

func checkedWide(enc: u32)->Wide fail
{
    if enc == 0
    {
        fail ExprBodyError{11}
    }
    return {a: 7, b: enc}
}

func applyGeneric!{T}(value: T, make: func(T)->Generic!{T})->Generic!{T} => make(value)

func genericLocal!{T}(value: T)->Generic!{T}
{
    let make = func(first: T)->Generic!{T} => {first: first, second: 21}
    return make(value)
}

// The three forms of one function agree.
#test
{
    let expression = func(enc: u32)->Wide => {a: 7, b: enc}
    let block      = func(enc: u32)->Wide { return {a: 7, b: enc} }

    requireWide(expression(9), 9)
    requireWide(block(9), 9)
    requireWide(namedWide(9), 9)
}

// The fields come in the order of the struct, whatever the order of the literal, and a positional
// literal converts too.
#test
{
    let reordered  = func(enc: u32)->Wide => {c: [1, 2, 3], b: enc, a: 5}
    let positional = func(enc: u32)->Wide => {enc, 6}
    let explicit   = func(enc: u32)->Wide => Wide{a: 7, b: enc}

    let first = reordered(4)
    Swag.require(first.a == 5 and first.b == 4)
    Swag.require(first.c[0] == 1 and first.c[1] == 2 and first.c[2] == 3)

    let second = positional(8)
    Swag.require(second.a == 8 and second.b == 6 and second.c[2] == 0)

    requireWide(explicit(3), 3)
}

// Both sides of the size a result keeps in registers, with integer and float lanes.
#test
{
    let tiny     = func(b: u8)->Tiny => {a: 3, b: b}
    let register = func(b: u64)->Register => {a: 5, b: b}
    let mixed    = func(b: s64)->Mixed => {a: 1.5, b: b}
    let over     = func(b: u64)->OverLimit => {b: b, c: 9}
    let outer    = func(b: u32)->Outer => {head: 1, inner: {a: 7, b: b}, tail: [{1, 2}, {3, 4}]}

    let tinyValue = tiny(4)
    Swag.require(tinyValue.a == 3 and tinyValue.b == 4)
    let registerValue = register(1 << 40)
    Swag.require(registerValue.a == 5 and registerValue.b == 1 << 40)
    let mixedValue = mixed(-6)
    Swag.require(mixedValue.a == 1.5 and mixedValue.b == -6)
    let overValue = over(1 << 41)
    Swag.require(overValue.a == 0 and overValue.b == 1 << 41 and overValue.c == 9)
    let outerValue = outer(12)
    Swag.require(outerValue.head == 1)
    requireWide(outerValue.inner, 12)
    Swag.require(outerValue.tail[0].b == 2 and outerValue.tail[1].a == 3)
}

// Scalars widen, change representation and take the type of the result.
#test
{
    let widened  = func(value: u8)->u64 => value
    let signed   = func(value: s8)->s64 => value
    let real     = func(value: s32)->f64 => value
    let double   = func(value: f32)->f64 => value
    let constant = func()->f32 => 3
    let nullable = func(flag: bool)->maybe string => flag ? "yes" : null

    Swag.require(widened(200) == 200)
    Swag.require(signed(-5) == -5)
    Swag.require(real(-12) == -12.0)
    Swag.require(double(0.25) == 0.25)
    Swag.require(constant() == 3.0)
    Swag.require(nullable(true) == "yes")
    Swag.require(nullable(false) == null)
}

#test
{
    let array  = func(x: u64)->[4] u64 => [x, 2, 3, x + 1]
    let small  = func(x: u8)->[2] u8 => [x, 2]
    let nested = func(x: u32)->[2] Wide => [{a: 7, b: x}, {a: 7, b: x + 1}]

    let values = array(10)
    Swag.require(values[0] == 10 and values[1] == 2 and values[2] == 3 and values[3] == 11)
    let bytes = small(10)
    Swag.require(bytes[0] == 10 and bytes[1] == 2)
    let wides = nested(20)
    requireWide(wides[0], 20)
    requireWide(wides[1], 21)
}

#test
{
    let whole = func()->[..] const s32 => SharedValues
    let text  = func(value: string)->string => value
    let owned = func(value: string)->Text => value
    let bytes = func(value: string)->[..] const u8 => value

    let slice = whole()
    Swag.require(slice.count == 4 and slice[0] == 1 and slice[3] == 4)
    Swag.require(text("plain") == "plain")
    let converted = owned("converted")
    Swag.require(converted.view() == "converted")
    let raw = bytes("abc")
    Swag.require(raw.count == 3 and raw[2] == 'c')
}

#test
{
    let constant = func()->any => 42_s32
    let boxed    = func()->any => SharedText
    Swag.require(assume cast(s32, constant()) == 42)
    Swag.require(assume cast(string, boxed()) == "shared")
}

#test
{
    let named   = func(x: u32)->struct {x: u64, y: f64} => {x: x, y: 2.5}
    let ordered = func(x: u32)->struct {x: u64, y: u8, z: u64} => {x, 3, 4}

    let pair = named(6)
    Swag.require(pair.x == 6 and pair.y == 2.5)
    let triple = ordered(9)
    Swag.require(triple.x == 9 and triple.y == 3 and triple.z == 4)
}

// The return type comes from the binding.
#test
{
    let bound: WideMaker = func(enc) => {a: 7, b: enc}
    requireWide(bound(9), 9)

    var assigned: maybe WideMaker
    assigned = func(enc) => {b: enc, a: 7}
    requireWide(assigned(10), 10)

    requireWide(callWide(func(enc) => {a: 7, b: enc}, 11), 11)
    requireWide(callWide(func(enc: u32)->Wide => {a: 7, b: enc}, 12), 12)
    requireWide(callClosure(func||(enc) => {a: 7, b: enc}, 13), 13)
    requireWide(callClosure(func(enc) => {a: 7, b: enc}, 14), 14)
    let returned = makeWide()
    requireWide(returned(15), 15)
}

// The signature a literal is bound to is not the one of a literal in its body.
#test
{
    let direct: func(u32)->u64   = func(e) => (func(a, b: u32)->u64 => a + b)(e, 1)
    let block:  func||(u32)->u64 = func(e)
    {
        let sum = func(a, b: u32)->u64 => a + b
        return sum(e, 2)
    }
    let maker = func()->WideMaker { return func(enc) => {a: 7, b: enc} }

    Swag.require(direct(3) == 4)
    Swag.require(block(3) == 5)
    let made = maker()
    requireWide(made(5), 5)
}

// The return type comes from the body.
#test
{
    let inferred  = func(enc: u32) => Wide{a: 7, b: enc}
    let anonymous = func(enc: u32) => {a: 7_s32, b: enc}
    let forwarded = func(enc: u32) => namedWide(enc)

    requireWide(inferred(9), 9)
    requireWide(forwarded(10), 10)
    let value = anonymous(11)
    Swag.require(value.a == 7 and value.b == 11)
}

#test
{
    let base:  u32 = 30
    let whole      = Wide{a: 7, b: 40}
    var count: u32

    let byValue = func|base|(enc: u32)->Wide => {a: 7, b: base + enc}
    let byRef   = func|ref count|(enc: u32)->Wide => {a: 7, b: count + enc}
    let copied  = func|whole|()->Wide => whole
    let part    = func|whole|()->u64 => whole.b
    let empty   = func||(enc: u32)->Wide => {a: 7, b: enc}
    let array   = func|base|(x: u64)->[4] u64 => [x, base, 3, 4]
    let text    = func|base|(value: string)->Text => base == 30 ? value : "other"

    requireWide(byValue(1), 31)
    count = 5
    requireWide(byRef(1), 6)
    requireWide(copied(), 40)
    Swag.require(part() == 40)
    requireWide(empty(8), 8)
    let values = array(2)
    Swag.require(values[0] == 2 and values[1] == 30 and values[3] == 4)
    let converted = text("captured")
    Swag.require(converted.view() == "captured")
}

#test
{
    let outer = func(enc: u32)->Wide => (func(inner: u32)->Wide => {a: 7, b: inner})(enc + 1)
    let maker = func()->WideMaker => func(enc) => {a: 7, b: enc}
    let block = func(enc: u32)->Wide
    {
        let inner = func(value: u32)->Wide => {a: 7, b: value}
        return inner(enc + 2)
    }
    let capturing = func(base: u32)->WideClosure => func|base|(enc) => {a: 7, b: base + enc}

    requireWide(outer(1), 2)
    let made = maker()
    requireWide(made(5), 5)
    requireWide(block(1), 3)
    let captured = capturing(20)
    requireWide(captured(3), 23)
}

#test
{
    let forwarded = func(enc: u32)->Wide fail => try checkedWide(enc)
    let literal: WideFallible = func(enc) fail => {a: 7, b: enc}
    let widened   = func(enc: u32)->u64 fail => (try checkedWide(enc)).b
    let recovered = func(enc: u32)->Wide => catch checkedWide(enc) orelse {a: 7, b: 99}

    requireWide(expect forwarded(9), 9)
    requireWide(expect literal(10), 10)
    Swag.require(expect widened(11) == 11)
    requireWide(recovered(12), 12)
    requireWide(recovered(0), 99)

    var code: u32
    discard catch forwarded(0) as e { code = assume cast(ExprBodyError, e).code }
    Swag.require(code == 11)
}

#test
{
    let first = applyGeneric(4_s32, func(value: s32)->Generic!{s32} => {first: value, second: 8})
    Swag.require(first.first == 4 and first.second == 8)
    let second = applyGeneric("text", func(value: string)->Generic!{string} => {first: value, second: 9})
    Swag.require(second.first == "text" and second.second == 9)

    let local = genericLocal(5_s8)
    Swag.require(local.first == 5 and local.second == 21)
    let localText = genericLocal("local")
    Swag.require(localText.first == "local" and localText.second == 21)
}

// The result is built once and has one owner.
#test
{
    OwnedCopies = 0
    OwnedDrops  = 0
    scope
    {
        var source   = Owned{value: 3}
        let literal  = func(value: u64)->Owned => {value: value}
        let explicit = func(value: u64)->Owned => Owned{value: value}
        let copied   = func|ref source|()->Owned => source
        let inferred = func|ref source|() => source

        let copies = OwnedCopies
        let built  = literal(4)
        let made   = explicit(5)
        Swag.require(built.value == 4 and made.value == 5)
        Swag.require(OwnedCopies == copies and OwnedDrops == 0)
        let copy  = copied()
        let other = inferred()
        Swag.require(copy.value == 3 and other.value == 3)
        Swag.require(OwnedCopies == copies + 2 and OwnedDrops == 0)
    }
    Swag.require(OwnedDrops == 5)
}

// Compile-time calls take the same conversion.
#test
{
    const VALUE = #run
    {
        let make = func(enc: u32)->Wide => {a: 7, b: enc}
        return make(9)
    }
    requireWide(VALUE, 9)
}
