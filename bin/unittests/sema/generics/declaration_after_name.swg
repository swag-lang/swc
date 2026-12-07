#global private

// A generic declaration lists its parameters after the name, with the delimiter an
// instantiation uses: 'name!{T, Count: s32 = 4}'.

// Function: type parameter, 'where' after the list.
func classify!{T}(value: T)->u8
    where T == s32 or T == s64
{
    return 1
}

func classify!{T}(value: T)->u8
    where T == f32 or T == f64
{
    return 2
}

// Struct: type and value parameters, defaults, 'where' after the list.
struct Buffer!{T, Count: s32 = 4}
    where Count > 0
{
    values: [Count] T
}

struct Counter!{T = s32}
{
    value: T
}

// Method with its own parameters inside the impl of a generic struct; the impl sees 'T'.
struct Box!{T}
{
    value: T
}

impl Box
{
    mtd const get()->T => .value

    func pair!{U}(const me, other: U)->{first: T, second: U}
    {
        return {first: me.value, second: other}
    }

    func at!{Index: s32}(const me)->T
        where Index >= 0
        where Index < 1
    {
        return me.value
    }
}

// Value parameter ahead of a type parameter, with a default on the type.
func repeat!{Count: s32, T = u8}(value: T)->[Count] T
{
    var result: [Count] T
    for index in Count
    {
        result[index] = value
    }

    return result
}

// A method modifier stays before the name, the list after it.
struct Holder
{
    value: s32
}

impl Holder
{
    mtd const sum!{Offset: s32}()->s32 => .value + Offset
}

// Erased parameter: 'T is Bound' keeps its meaning.
struct Base { visible: bool }
struct Derived { using base: Base; extra: s32 }

func show!{T is Base}(target: *T)->bool
{
    target.visible = true
    return target.visible
}

// Union takes the same list.
union Choice!{T}
{
    asValue: T
    asBits:  u64
}

// An anonymous lambda stays unaffected next to generic declarations.
func applyTwice!{T}(value: T, step: func(T)->T)->T
{
    return step(step(value))
}

func semaTest001()
{
    #assert(#typeof(classify(1_s32)) == u8)
    #assert(#typeof(classify(1.5_f32)) == u8)

    let buffer:    Buffer!{bool, 3}
    let defaulted: Buffer!{s32}
    let counter:   Counter
    let wide:      Counter!{u64}
    #assert(#typeof(buffer.values) == #type [3] bool)
    #assert(#typeof(defaulted.values) == #type [4] s32)
    #assert(#typeof(counter.value) == s32)
    #assert(#typeof(wide.value) == u64)
}

func semaTest002()
{
    let box  = Box!{u16}{value: 12}
    let pair = box.pair("items")
    #assert(#typeof(pair.first) == u16)
    #assert(#typeof(pair.second) == string)
    #assert(#typeof(box.at!{0}()) == u16)

    let bytes = repeat!{3}(7_u8)
    #assert(#typeof(bytes) == #type [3] u8)
    let words = repeat!{2, u16}(9)
    #assert(#typeof(words) == #type [2] u16)

    var choice: Choice!{f32}
    #assert(#typeof(choice.asValue) == f32)

    let holder: Holder = {value: 1}
    #assert(#typeof(holder.sum!{2}()) == s32)
}

func semaTest003()
{
    var derived: Derived
    #assert(#typeof(show(ref derived)) == bool)

    let doubled = applyTwice(3_s32, func(x) => x * 2)
    #assert(#typeof(doubled) == s32)
    let tripled = applyTwice!{f32}(1.5, func(x: f32)->f32 { return x * 3 })
    #assert(#typeof(tripled) == f32)
}
