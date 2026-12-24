#global private

struct MiddleDefaultBox!{T, U = string, V}
{
    first:  T
    second: U
    third:  V
}

struct PrefixDefaultBuffer!{N: s32 = 2, T}
{
    values: [N] T
}

alias MiddleDefaultAlias  = MiddleDefaultBox
alias MiddleDefaultAlias2 = MiddleDefaultAlias
alias PrefixDefaultAlias  = PrefixDefaultBuffer
alias PrefixDefaultAlias2 = PrefixDefaultAlias

struct AliasPartialHolder!{A, B}
{
    item: MiddleDefaultAlias2!{A}
}

struct AliasExplicitPrefixHolder!{A}
{
    item: PrefixDefaultAlias2!{3}
}

func localAliasPartialTail!{T, V}(value: T, tail: V)->V
{
    struct Local
    {
        item: MiddleDefaultAlias2!{T}
    }

    var data = Local{item: {first: value, second: "ok", third: tail}}
    return data.item.third
}

func localAliasPrefixBuffer!{U}(value: U)->U
{
    struct Local
    {
        item: PrefixDefaultAlias2!{3}
    }

    var data: Local
    data.item.values[0] = value
    return data.item.values[0]
}

#test
{
    var partial = AliasPartialHolder!{u32, f64}{item: {first: 7, second: "ok", third: 2.5}}
    var prefix: AliasExplicitPrefixHolder!{u8}
    let tail    = localAliasPartialTail!{bool, f32}(true, 1.5)
    let value   = localAliasPrefixBuffer!{u16}(12)

    prefix.item.values[0] = 3
    prefix.item.values[2] = 5

    #assert(#typeof(partial.item.second) == string)
    #assert(#typeof(prefix.item.values) == #type [3] u8)
    #assert(#typeof(tail) == f32)
    #assert(#typeof(value) == u16)
    Swag.require(partial.item.first == 7_u32)
    Swag.require(partial.item.second == "ok")
    Swag.require(partial.item.third == 2.5_f64)
    Swag.require(prefix.item.values[0] == 3_u8)
    Swag.require(prefix.item.values[2] == 5_u8)
    Swag.require(tail == 1.5_f32)
    Swag.require(value == 12_u16)
}
