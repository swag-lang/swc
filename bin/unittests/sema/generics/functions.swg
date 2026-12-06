#global private

func identity!{T}(value: T)->T                        => value
func keepDeducedType!{T}(value, low, high: T)->T      => value
func doubleLeftLiteral!{T}(value: T)                  => 2 * value
func mixedMultiply!{T = s32, V = s32}(a: T, b: V)     => a * b
func defaultTypeValue!{T = s32}()->T                  => 42
func defaultConstValue!{N: s32 = 3}()->s32            => N
func arrayCount!{T, N: s32}(values: [N] T)->s32       => N
func partialCount!{T, N: s32 = 2}(values: [N] T)->s32 => N

struct Buffer!{T, N: s32}
{
    values: [N] T
}

func bufferCount!{T, N: s32}(buffer: Buffer!{T, N})->s32 => N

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

func semaTest001()
{
    #assert(identity!{s32}(42) == 42)
    #assert(identity!{bool}(true) == true)
    #assert(identity(12_u16) == 12_u16)
    #assert(doubleLeftLiteral!{s32}(21) == 42)
    #assert(doubleLeftLiteral(2.5_f32) == 5.0_f32)
    let mixed = mixedMultiply(1_s32, 2_f32)
    #assert(#typeof(mixed) == f32)
}

func semaTest002()
{
    #assert(#typeof(defaultTypeValue()) == s32)
    #assert(defaultTypeValue() == 42)
    #assert(#typeof(defaultTypeValue!{f64}()) == f64)
    #assert(defaultTypeValue!{f64}() == 42.0)
}

func semaTest003()
{
    #assert(defaultConstValue() == 3)
    #assert(defaultConstValue!{10}() == 10)
}

func semaTest004()
{
    let values: [4] u16 = [10_u16, 20, 30, 40]
    let pair:   [2] s32 = [1, 2]

    #assert(arrayCount!{u16, 4}(values) == 4)
    #assert(arrayCount(values) == 4)
    #assert(partialCount!{s32}(pair) == 2)
}

func semaTest005()
{
    func localDouble!{T}(value: T) => 2 * value
    func localMixedMultiply!{T = s32, V = s32}(a: T, b: V) => a * b

    #assert(localDouble!{s32}(21) == 42)
    #assert(localDouble(2.5_f32) == 5.0_f32)
    let localMixed = localMixedMultiply(1_s32, 2_f32)
    #assert(#typeof(localMixed) == f32)
}

func semaTest006()
{
    let buffer: Buffer!{u16, 4}

    #assert(#typeof(buffer.values) == #type [4] u16)
    #assert(bufferCount!{u16, 4}(buffer) == 4)
}

func semaTest007()
{
    let made = callGenericFactory(ref genericFunctionMakeS32)
    #assert(#typeof(made) == s32)

    acceptGenericConsumer(ref genericFunctionConsumeS32)

    let mapped = applyGenericMapper(ref genericFunctionS32ToBool, 42)
    #assert(#typeof(mapped) == bool)
}

func semaTest008()
{
    let first = genericVariadicFirst(1_u16, 2_u16)
    #assert(#typeof(first) == u16)

    let tail = genericVariadicAfterHead(10, 3_u8, 4_u8)
    #assert(#typeof(tail) == u8)

    let forwarded = genericVariadicForward(5_s64, 6_s64)
    #assert(#typeof(forwarded) == s64)
}

func semaTest009()
{
    let value = genericDefaultArgument()
    #assert(#typeof(value) == s32)
}

func semaTest010()
{
    let value = genericDefaultArray()
    #assert(#typeof(value) == u16)
}

func semaTest011()
{
    let value = genericDefaultMatrix()
    #assert(#typeof(value) == u8)
}

func semaTest012()
{
    let value = genericDefaultSlice()
    #assert(#typeof(value) == u16)
}

func semaTest013()
{
    let value = genericDefaultStringSlice()
    #assert(#typeof(value) == u8)
}

func semaTest014()
{
    let value = genericSliceFirst("abc")
    #assert(#typeof(value) == u8)
}

func semaTest015()
{
    #assert(genericDefaultBuffer() == 3)
}

func semaTest016()
{
    let value = genericDefaultRenamedBuffer()
    #assert(#typeof(value) == u8)
}

func semaTest017()
{
    let value = genericAnonymousField(struct { field: u16 }{field: 12_u16})
    #assert(#typeof(value) == u16)
}

func semaTest018()
{
    let value = genericDefaultAnonymousField()
    #assert(#typeof(value) == u16)
}

func semaTest019()
{
    let value: f32 = 0.5
    let high:  s32 = 10
    let result     = keepDeducedType(value, 0, high)
    #assert(#typeof(result) == f32)
}
