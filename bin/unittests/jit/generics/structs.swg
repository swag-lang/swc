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

func bufferCount!{T, N: s32}(buffer: Buffer!{T, N})->s32 => N

func sumFour(buffer: Buffer!{s32, 4})->s32
{
    return buffer.values[0] + buffer.values[1] + buffer.values[2] + buffer.values[3]
}

#test
{
    let stringBox: Box!{string}         = {value: "swag"}
    let wrapped:   Wrapper!{string}     = {item: stringBox}
    let buffer:    Buffer!{s32, 4}      = {values: [1, 2, 3, 4]}
    let first:     Buffer!{u8, 3}       = {values: [1_u8, 2, 3]}
    let second:    Buffer!{u8, 3}       = {values: [4_u8, 5, 6]}
    let doubled:   DoubleBuffer!{u8, 3} = {first: first, second: second}
    let partial:   DefaultBuffer!{u16}  = {values: [10_u16, 20]}

    #assert(#typeof(wrapped.item.value) == string)
    #assert(#typeof(partial.values) == #type [2] u16)

    Swag.require(bufferCount!{s32, 4}(buffer) == 4)
    Swag.require(sumFour(buffer) == 10)
    Swag.require(wrapped.item.value == "swag")
    Swag.require(doubled.second.values[2] == 6_u8)
    Swag.require(partial.values[0] == 10_u16)
    Swag.require(partial.values[1] == 20_u16)
}

#test
{
    scope
    {
        struct LocalBox!{T}
        {
            value: T
        }

        let intBox:  LocalBox!{s32}  = {value: 42}
        let boolBox: LocalBox!{bool} = {value: true}

        #assert(#typeof(intBox.value) == s32)
        #assert(#typeof(boolBox.value) == bool)
        Swag.require(intBox.value == 42)
        Swag.require(boolBox.value == true)
    }
    scope
    {
        struct LocalBuffer!{T, N: s32}
        {
            values: [N] T
        }

        let buffer: LocalBuffer!{u16, 3} = {values: [1_u16, 2, 3]}
        #assert(#typeof(buffer.values) == #type [3] u16)
        Swag.require(buffer.values[0] == 1_u16)
        Swag.require(buffer.values[2] == 3_u16)
    }
}
