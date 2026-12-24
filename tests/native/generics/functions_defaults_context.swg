#global private

struct Buffer!{T, N: s32}
{
    values: [N] T
}

func genericFunctionMakeS32()->s32 => 42
func genericFunctionConsumeS32(_: s32) {}
func genericFunctionS32ToBool(value: s32)->bool => value == 42

func callGenericFactory!{T}(factory: func()->T)->T
{
    return factory()
}

func acceptGenericConsumer!{T}(consumer: func(T))
{
    consumer(42)
}

func applyGenericMapper!{T, U}(mapper: func(T)->U, value: T)->U
{
    return mapper(value)
}

func genericVariadicFirst!{T}(values: T...)->T
{
    return values[0]
}

func genericVariadicAfterHead!{T}(head: s32, values: T...)->T
{
    return values[1]
}

func genericVariadicForward!{T}(values: T...)->T
{
    return genericVariadicFirst(values)
}

func genericDefaultArgument!{T}(value: T = 42)->T
{
    return value
}

func genericDefaultArray!{T}(values: [2] T = [1_u16, 2_u16])->T
{
    return values[0]
}

func genericDefaultMatrix!{T}(values: [2, 2] T = [[1_u8, 2_u8], [3_u8, 4_u8]])->T
{
    return values[1][0]
}

func genericDefaultSlice!{T}(values: [..] const T = [1_u16, 2_u16])->T
{
    return values[0]
}

func genericDefaultStringSlice!{T}(values: [..] const T = "abc")->T
{
    return values[0]
}

func genericSliceFirst!{T}(values: [..] const T)->T
{
    return values[0]
}

func genericDefaultBuffer!{T, N: s32}(buffer: Buffer!{T, N} = {values: [1_u16, 2_u16, 3_u16]})->s32
{
    return N
}

func genericDefaultRenamedBuffer!{U, M: s32}(buffer: Buffer!{U, M} = {values: [1_u8, 2_u8]})->U
{
    return buffer.values[0]
}

func genericAnonymousField!{T}(value: struct { field: T })->T
{
    return value.field
}

func genericDefaultAnonymousField!{T}(value: struct { field: T } = {field: 12_u16})->T
{
    return value.field
}

#test
{
    let made   = callGenericFactory(ref genericFunctionMakeS32)
    let mapped = applyGenericMapper(ref genericFunctionS32ToBool, 42)

    #assert(#typeof(made) == s32)
    #assert(#typeof(mapped) == bool)
    Swag.require(made == 42)
    Swag.require(mapped)
}

#test
{
    acceptGenericConsumer(ref genericFunctionConsumeS32)

    let first     = genericVariadicFirst(1_u16, 2_u16)
    let tail      = genericVariadicAfterHead(10, 3_u8, 4_u8)
    let forwarded = genericVariadicForward(5_s64, 6_s64)

    #assert(#typeof(first) == u16)
    #assert(#typeof(tail) == u8)
    #assert(#typeof(forwarded) == s64)
    Swag.require(first == 1_u16)
    Swag.require(tail == 4_u8)
    Swag.require(forwarded == 5_s64)
}

#test
{
    let value       = genericDefaultArgument()
    let arrayValue  = genericDefaultArray()
    let matrixValue = genericDefaultMatrix()
    let sliceValue  = genericDefaultSlice()
    let stringValue = genericDefaultStringSlice()
    let firstChar   = genericSliceFirst("abc")

    #assert(#typeof(value) == s32)
    #assert(#typeof(arrayValue) == u16)
    #assert(#typeof(matrixValue) == u8)
    #assert(#typeof(sliceValue) == u16)
    #assert(#typeof(stringValue) == u8)
    #assert(#typeof(firstChar) == u8)
    Swag.require(value == 42)
    Swag.require(arrayValue == 1_u16)
    Swag.require(matrixValue == 3_u8)
    Swag.require(sliceValue == 1_u16)
    Swag.require(stringValue == "a"[0])
    Swag.require(firstChar == "a"[0])
}

#test
{
    let count        = genericDefaultBuffer()
    let renamed      = genericDefaultRenamedBuffer()
    let field        = genericAnonymousField(struct { field: u16 }{field: 12_u16})
    let defaultField = genericDefaultAnonymousField()

    #assert(#typeof(renamed) == u8)
    #assert(#typeof(field) == u16)
    #assert(#typeof(defaultField) == u16)
    Swag.require(count == 3)
    Swag.require(renamed == 1_u8)
    Swag.require(field == 12_u16)
    Swag.require(defaultField == 12_u16)
}
