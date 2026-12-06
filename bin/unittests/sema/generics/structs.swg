#global private

struct Box!{T}
{
    value: T
}

struct Buffer!{T, N: s32}
{
    values: [N] T
}

struct Wrapper!{T}
{
    item: Box!{T}
}

struct DoubleBuffer!{T, N: s32}
{
    first:  Buffer!{T, N}
    second: Buffer!{T, N}
}

struct DefaultBuffer!{T, N: s32 = 2}
{
    values: [N] T
}

func semaTest001()
{
    let box:     Box!{bool}
    let buffer:  Buffer!{s32, 3}
    var wrapped: Wrapper!{string}
    let doubled: DoubleBuffer!{u8, 4}
    let partial: DefaultBuffer!{u16}

    #assert(#typeof(box.value) == bool)
    #assert(#typeof(buffer.values) == #type [3] s32)
    #assert(#typeof(wrapped.item.value) == string)
    #assert(#typeof(doubled.first.values) == #type [4] u8)
    #assert(#typeof(doubled.second.values) == #type [4] u8)
    #assert(#typeof(partial.values) == #type [2] u16)
}

func semaTest002()
{
    scope
    {
        struct LocalBox!{T}
        {
            value: T
        }

        let intBox:  LocalBox!{s32}
        let boolBox: LocalBox!{bool}

        #assert(#typeof(intBox.value) == s32)
        #assert(#typeof(boolBox.value) == bool)
    }
    scope
    {
        struct LocalBuffer!{T, N: s32}
        {
            values: [N] T
        }

        let buffer: LocalBuffer!{u16, 3}
        #assert(#typeof(buffer.values) == #type [3] u16)
    }
}

func clonedLocalUnion!{T}(value: T)->T
{
    union LocalUnion
    {
        value: T
        other: T
    }

    let data = LocalUnion{value: value}
    return data.value
}

func clonedAnonymousStruct!{T}(value: T)->T
{
    var data: struct
    {
        value: T
        other: T
    }

    data.value = value
    return data.value
}

func clonedAnonymousUnion!{T}(value: T)->T
{
    var data: union
    {
        value: T
        other: T
    }

    data.value = value
    return data.value
}

func semaTest003()
{
    #assert(#typeof(clonedLocalUnion(1)) == s32)
    #assert(#typeof(clonedAnonymousStruct(true)) == bool)
    #assert(#typeof(clonedAnonymousUnion(1_u16)) == u16)
}
