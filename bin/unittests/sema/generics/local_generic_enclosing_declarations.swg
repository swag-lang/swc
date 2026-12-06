#global private

// A generic declared in a function body sees what the body declared before it, as a
// non-generic local function or struct does, even though each instance is analyzed later.

struct LocalGenericShadowed
{
    moduleValue: s32 = 1
}

func genericLocalFunctionSeesTypes()->s32
{
    struct Plain { x: s32 }
    struct Box!{T} { value: T }
    enum Kind { A, B }
    alias Int = s32

    func fromPlain!{U}(v: Plain, u: U)->Int => v.x + cast(Int, u)
    func fromBox!{U}(v: Box!{U})->U         => v.value
    func fromBody!{U}(u: U)->s32
    {
        var box: Box!{s32} = {cast(s32, u)}
        return box.value + cast(s32, Kind.B)
    }

    var box: Box!{s32} = {5}
    return fromPlain(Plain{1}, 2_s32) + fromBox(box) + fromBody(10_s32)
}

func genericLocalFunctionSeesValues()->s32
{
    const K = 4
    func helper()->s32 => 6
    func scaled!{N: s32}()->s32 => N * K + helper()
    func countDown!{U}(u: U)->s32     => u <= 0 ? 0 : 1 + countDown(u - 1)

    return scaled!{2}() + countDown(3_s32)
}

func genericLocalStructSeesDeclarations()->s32
{
    const K = 4
    struct Plain { y: s32 = 2 }
    struct Local!{T}
    {
        x: T = K
        p: Plain
    }

    var v: Local!{s32}
    return v.x + v.p.y
}

func genericLocalShadowsGlobal()->s32
{
    struct LocalGenericShadowed { localValue: s32 = 7 }
    func read!{U}(u: U)->s32
    {
        var v: LocalGenericShadowed
        return v.localValue + cast(s32, u)
    }

    return read(1_s32)
}

func genericLocalInNestedScopes()->s32
{
    struct Outer { x: s32 = 3 }
    scope
    {
        struct Inner { y: s32 = 4 }
        func sum!{U}(u: U)->s32
        {
            var a: Outer
            var b: Inner
            return a.x + b.y + cast(s32, u)
        }

        return sum(1_s32)
    }
}

func genericLocalInGenericFunction!{V}()->V
{
    struct Plain { x: s32 = 9 }
    func read!{U}(u: U)->V
    {
        var p: Plain
        return cast(V, p.x) + cast(V, u)
    }

    return read(1_s32)
}

#test
{
    Swag.require(genericLocalFunctionSeesTypes() == 1 + 2 + 5 + 10 + 1)
    Swag.require(genericLocalFunctionSeesValues() == 2 * 4 + 6 + 3)
    Swag.require(genericLocalStructSeesDeclarations() == 6)
    Swag.require(genericLocalShadowsGlobal() == 8)
    Swag.require(genericLocalInNestedScopes() == 8)
    Swag.require(genericLocalInGenericFunction!{s64}() == 10)
}
