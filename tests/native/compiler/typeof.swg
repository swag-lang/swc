#global private
const TypedValue: s32 = 10

#assert(#typeof(TypedValue) == s32)
#assert(#typeof(10) == s32)
#assert(#typeof(-10) == s32)
#assert(#typeof(0xFF) == s32)
#assert(#typeof(0x1_0000) == s32)
#assert(#typeof(1.0) == f32)
#assert(#typeof(1.0_f64) == f64)
#assert(#typeof(10_u8 + 20_u16) == u16)
#assert(#typeof(10_u8 + 20_s16) == s16)
#assert(#typeof(10_s16 + 20_s64) == s64)
#assert(#typeof(1 + 1_u32) == u32)
#assert(#typeof(1 + 1_s64) == s64)
#assert(#typeof(cast(maybe *u8, null)) == maybe *u8)
#assert(#typeof(true) == bool)
#assert(#typeof("x") == string)
#assert(#typeof(func()->s32) == #type func()->s32)

struct TypeOfPair { left, right: s16 }

const TYPEOF_ARRAY = cast(*const Swag.TypeInfoArray, #typeof(#type [2, 3] TypeOfPair))
#assert(#typeof(#type [2, 3] TypeOfPair) == #type [2, 3] TypeOfPair)
#assert(TYPEOF_ARRAY.count == 2)
#assert(TYPEOF_ARRAY.totalCount == 6)
#assert(TYPEOF_ARRAY.pointedType == #type [3] TypeOfPair)
#assert(TYPEOF_ARRAY.finalType == TypeOfPair)

const TYPEOF_SLICE = cast(*const Swag.TypeInfoSlice, #typeof(#type [..] TypeOfPair))
#assert(#typeof(#type [..] TypeOfPair) == #type [..] TypeOfPair)
#assert(TYPEOF_SLICE.pointedType == TypeOfPair)

const TYPEOF_FUNC = cast(*const Swag.TypeInfoFunc, #typeof(#type func(s32)->bool))
#assert(#typeof(#type func(s32)->bool) == #type func(s32)->bool)
#assert(TYPEOF_FUNC.parameters.count == 1)
#assert(TYPEOF_FUNC.parameters[0].pointedType == s32)
#assert(TYPEOF_FUNC.returnType == bool)

// #typeof on local vars matches expected types
#test
{
    var local = 1 + 1_u16
    var ptr   = cast(maybe *u8, null)

    #assert(#typeof(local) == u32)
    #assert(#typeof(ptr) == maybe *u8)

    Swag.require(local == 2_u16)
    Swag.require(ptr == null)
}

// #typeof on compound types inspected at runtime
#test
{
    var types: [?] typeinfo = [#typeof(#type [2, 3] TypeOfPair), #typeof(#type [..] TypeOfPair)]

    let arrayInfo = assume cast(*const Swag.TypeInfoArray, types[0])
    let sliceInfo = assume cast(*const Swag.TypeInfoSlice, types[1])

    Swag.require(types[0] == #type [2, 3] TypeOfPair)
    Swag.require(types[1] == #type [..] TypeOfPair)
    Swag.require(arrayInfo.totalCount == 6)
    Swag.require(arrayInfo.finalType == TypeOfPair)
    Swag.require(sliceInfo.pointedType == TypeOfPair)
}
