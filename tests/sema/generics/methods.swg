#global private

struct Sample!{T, Count: s32}
{
    values: [Count] T
}

struct Pair!{A, B}
{
    first:  A
    second: B
}

struct Triple!{A, B, C}
{
    first:  A
    second: B
    third:  C
}

struct IndexedPair!{A, B, Left: s32, Right: s32}
{
    first:  A
    second: B
    total:  s32
}

struct IndexedTriple!{A, B, C, Left: s32, Right: s32}
{
    first:  A
    second: B
    third:  C
    total:  s32
}

struct LocalWrap!{T}
{
    value: T
}

impl Sample
{
    func pairWith!{U}(const me, other: U)->Pair!{T, U}
    {
        return {first: me.values[0], second: other}
    }

    func makeTriple!{U, V}(const me, other: U, tail: V)->Triple!{T, U, V}
    {
        return {first: me.values[0], second: other, third: tail}
    }

    func pickPair!{Left: s32, Right: s32}(const me)->IndexedPair!{T, T, Left, Right}
    {
        return {first: me.values[Left], second: me.values[Right], total: Left + Right}
    }

    func makeIndexedTriple!{U, V, Left: s32, Right: s32}(const me, other: U, tail: V)->IndexedTriple!{T, U, V, Left, Right}
    {
        return {first: me.values[Left], second: other, third: tail, total: Left + Right}
    }
}

impl LocalWrap
{
    mtd const cloneThroughHelper()->LocalWrap
    {
        func make!{U}(value: U)->LocalWrap
        {
            return {value: cast(T, value)}
        }

        return make(.value)
    }
}

func semaTest001()
{
    let sample: Sample!{s32, 4}

    let pair   = sample.pairWith!{string}("ten")
    let triple = sample.makeTriple!{u8, bool}(9_u8, true)
    let picked = sample.pickPair!{1, 3}()
    let mixed  = sample.makeIndexedTriple!{u16, string, 0, 2}(7_u16, "done")

    #assert(#typeof(pair.first) == s32)
    #assert(#typeof(pair.second) == string)
    #assert(#typeof(triple.first) == s32)
    #assert(#typeof(triple.second) == u8)
    #assert(#typeof(triple.third) == bool)
    #assert(#typeof(picked) == IndexedPair!{s32, s32, 1, 3})
    #assert(#typeof(picked.first) == s32)
    #assert(#typeof(picked.second) == s32)
    #assert(#typeof(mixed) == IndexedTriple!{s32, u16, string, 0, 2})
    #assert(#typeof(mixed.first) == s32)
    #assert(#typeof(mixed.second) == u16)
    #assert(#typeof(mixed.third) == string)
}

func semaTest002()
{
    let wrapped: LocalWrap!{s32} = {value: 7}
    let clone = wrapped.cloneThroughHelper()

    #assert(#typeof(clone) == LocalWrap!{s32})
    #assert(#typeof(clone.value) == s32)
}
