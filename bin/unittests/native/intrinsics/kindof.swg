#global private     //

#[Swag.Strict]
alias StrictKindOfAny = any

// ============================================================
// Swag.kindOf result type with a plain any
// ============================================================

#test
{
    var a: any = 0_s32
    var b      = Swag.kindOf(a)
    #assert(#typeof(b) == typeinfo)
    Swag.require(#typeof(b) == typeinfo)
}

// ============================================================
// Swag.kindOf with Swag.makeAny — primitive types
// ============================================================

#test
{
    var x: s32
    var a: any = Swag.makeAny(ref x, s32)
    var b      = Swag.kindOf(a)
    Swag.require(b == s32)
}

#test
{
    var x: f32
    var a: any = Swag.makeAny(cast(*void, ref x), f32)
    var b      = Swag.kindOf(a)
    Swag.require(b == f32)
}

#test
{
    var x: u8
    var a: any = Swag.makeAny(ref x, u8)
    Swag.require(Swag.kindOf(a) == u8)
}

#test
{
    var x: u16
    var a: any = Swag.makeAny(ref x, u16)
    Swag.require(Swag.kindOf(a) == u16)
}

#test
{
    var x: u32
    var a: any = Swag.makeAny(ref x, u32)
    Swag.require(Swag.kindOf(a) == u32)
}

#test
{
    var x: u64
    var a: any = Swag.makeAny(ref x, u64)
    Swag.require(Swag.kindOf(a) == u64)
}

#test
{
    var x: s8
    var a: any = Swag.makeAny(ref x, s8)
    Swag.require(Swag.kindOf(a) == s8)
}

#test
{
    var x: s16
    var a: any = Swag.makeAny(ref x, s16)
    Swag.require(Swag.kindOf(a) == s16)
}

#test
{
    var x: s64
    var a: any = Swag.makeAny(ref x, s64)
    Swag.require(Swag.kindOf(a) == s64)
}

#test
{
    var x: f64
    var a: any = Swag.makeAny(ref x, f64)
    Swag.require(Swag.kindOf(a) == f64)
}

#test
{
    var x: bool
    var a: any = Swag.makeAny(ref x, bool)
    Swag.require(Swag.kindOf(a) == bool)
}

#test
{
    var x: rune
    var a: any = Swag.makeAny(ref x, rune)
    Swag.require(Swag.kindOf(a) == rune)
}

// ============================================================
// Swag.kindOf with struct types
// ============================================================

struct Point { x: s32, y: s32 }

#test
{
    var p      = Point{1, 2}
    var a: any = Swag.makeAny(ref p, Point)
    Swag.require(Swag.kindOf(a) == Point)
}

// ============================================================
// Swag.kindOf with enum types
// ============================================================

enum Kind: u8 { A = 1, B = 2 }

alias KindAlias       = Kind

#[Swag.Strict]
alias StrictKindAlias = Kind

#assert(#kindof(KindAlias) == u8)
#assert(#kindof(StrictKindAlias) == u8)

#test
{
    var k      = Kind.A
    var a: any = Swag.makeAny(ref k, Kind)
    Swag.require(Swag.kindOf(a) == Kind)
}

#test
{
    var k      = cast(StrictKindAlias, Kind.B)
    var a: any = Swag.makeAny(ref k, StrictKindAlias)
    Swag.require(Swag.kindOf(a) == StrictKindAlias)
    Swag.require(assume cast(StrictKindAlias, a) == cast(StrictKindAlias, Kind.B))
}

// ============================================================
// Swag.kindOf — reassigning the any changes the kind
// ============================================================

#test
{
    var x: s32 = 1
    var y: f64 = 2.0
    var a: any = Swag.makeAny(ref x, s32)
    Swag.require(Swag.kindOf(a) == s32)
    a = Swag.makeAny(ref y, f64)
    Swag.require(Swag.kindOf(a) == f64)
}

// ============================================================
// Swag.kindOf with string
// ============================================================

#test
{
    var s: string = "hello"
    var a: any    = Swag.makeAny(ref s, string)
    Swag.require(Swag.kindOf(a) == string)
}

#test
{
    var x:   s32 = 42
    var raw: any = Swag.makeAny(ref x, s32)
    let boxed    = deref cast(*const StrictKindOfAny, (ref raw))
    var b        = Swag.kindOf(boxed)
    #assert(#typeof(b) == typeinfo)
    Swag.require(b == s32)
}

#test
{
    var text: string = "alias-kind"
    var raw:  any    = Swag.makeAny(ref text, string)
    let boxed        = deref cast(*const StrictKindOfAny, (ref raw))
    Swag.require(Swag.kindOf(boxed) == string)
}
