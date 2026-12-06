#global private

struct Box!{T}
{
    value: T
}

struct Buffer!{T, N: s32}
{
    values: [N] T
}

struct ReorderedRenamedDoubleBufferImplicit!{M: s32, U}
{
    first:  Buffer
    second: Buffer
}

struct ComposedTypeDefaultBox!{T, U = Box!{T}}
{
    value: U
}

struct ComposedTypeDefaultHolder!{A}
{
    item: ComposedTypeDefaultBox
}

struct SizeofDefaultBuffer!{T, N: s32 = #sizeof(T)}
{
    values: [N] u8
}

struct SizeofDefaultHolder!{A}
{
    item: SizeofDefaultBuffer
}

struct AnonymousStructBufferHolder!{T, N: s32}
{
    inner: struct
    {
        item: Buffer
    }
}

struct AnonymousUnionFieldHolder!{T}
{
    inner: union
    {
        item: Box
        alt:  Box
    }
}

#test
{
    var reordered: ReorderedRenamedDoubleBufferImplicit!{5, u32}
    reordered.first.values[0]  = 11
    reordered.second.values[4] = 29

    #assert(#typeof(reordered.first.values) == #type [5] u32)
    Swag.require(reordered.first.values[0] == 11_u32)
    Swag.require(reordered.second.values[4] == 29_u32)
}

#test
{
    var composed: ComposedTypeDefaultHolder!{s16}
    var sized:    SizeofDefaultHolder!{u64}

    composed.item.value.value = 7
    sized.item.values[0]      = 1
    sized.item.values[7]      = 9

    #assert(#typeof(composed.item.value) == Box!{s16})
    #assert(#typeof(sized.item.values) == #type [8] u8)
    Swag.require(composed.item.value.value == 7_s16)
    Swag.require(sized.item.values[0] == 1_u8)
    Swag.require(sized.item.values[7] == 9_u8)
}

#test
{
    var anonymousStruct: AnonymousStructBufferHolder!{u8, 4}
    var anonymousUnion:  AnonymousUnionFieldHolder!{s32}

    anonymousStruct.inner.item.values[0] = 3
    anonymousStruct.inner.item.values[3] = 5
    anonymousUnion.inner.item.value      = 42

    #assert(#typeof(anonymousStruct.inner.item.values) == #type [4] u8)
    #assert(#typeof(anonymousUnion.inner.item.value) == s32)
    Swag.require(anonymousStruct.inner.item.values[0] == 3_u8)
    Swag.require(anonymousStruct.inner.item.values[3] == 5_u8)
    Swag.require(anonymousUnion.inner.item.value == 42)
}
