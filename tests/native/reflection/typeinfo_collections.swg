#global private

enum ReflectMode: s16
{
    First  = -2
    Second = 7
    Third  = 9
}

func isSecond(mode: ReflectMode)->bool => mode == .Second

const ENUM_INFO = cast(*const Swag.TypeInfoEnum, #typeof(ReflectMode))
#assert(#typeof(ReflectMode).kind == .Enum)
#assert(ENUM_INFO.rawType == s16)
#assert(ENUM_INFO.values.count == 3)
#assert(ENUM_INFO.values[0].name == "First")
#assert(ENUM_INFO.values[1].name == "Second")
#assert(ENUM_INFO.values[2].name == "Third")

const FIRST_VALUE  = cast(maybe *const ReflectMode, ENUM_INFO.values[0].value)
const SECOND_VALUE = cast(maybe *const ReflectMode, ENUM_INFO.values[1].value)
#assert(cast(s16, deref FIRST_VALUE) == -2_s16)
#assert(cast(s16, deref SECOND_VALUE) == 7_s16)

const ARRAY_INFO0 = cast(*const Swag.TypeInfoArray, #typeof(#type [2] s32))
#assert(#typeof(#type [2] s32).kind == .Array)
#assert(ARRAY_INFO0.count == 2)
#assert(ARRAY_INFO0.totalCount == 2)
#assert(ARRAY_INFO0.pointedType == s32)
#assert(ARRAY_INFO0.finalType == s32)

const ARRAY_INFO1 = cast(*const Swag.TypeInfoArray, #typeof(#type [2, 3] ReflectMode))
#assert(ARRAY_INFO1.count == 2)
#assert(ARRAY_INFO1.totalCount == 6)
#assert(ARRAY_INFO1.pointedType == #type [3] ReflectMode)
#assert(ARRAY_INFO1.finalType == ReflectMode)

const SLICE_INFO = cast(*const Swag.TypeInfoSlice, #typeof(#type [..] ReflectMode))
#assert(#typeof(#type [..] ReflectMode).kind == .Slice)
#assert(SLICE_INFO.pointedType == ReflectMode)

const FUNC_INFO = cast(*const Swag.TypeInfoFunc, #typeof(isSecond))
#assert(#typeof(isSecond) == #type func(ReflectMode)->bool)
#assert(FUNC_INFO.parameters.count == 1)
#assert(FUNC_INFO.parameters[0].pointedType == ReflectMode)
#assert(FUNC_INFO.returnType == bool)

#test
{
    let enumInfo  = cast(*const Swag.TypeInfoEnum, #typeof(ReflectMode))
    let second    = cast(maybe *const ReflectMode, enumInfo.values[1].value)
    let arrayInfo = cast(*const Swag.TypeInfoArray, #typeof(#type [2, 3] ReflectMode))
    let sliceInfo = cast(*const Swag.TypeInfoSlice, #typeof(#type [..] ReflectMode))

    Swag.require(enumInfo.rawType == s16)
    Swag.require(cast(s16, deref second) == 7)
    Swag.require(arrayInfo.count == 2)
    Swag.require(arrayInfo.totalCount == 6)
    Swag.require(arrayInfo.finalType == ReflectMode)
    Swag.require(sliceInfo.pointedType == ReflectMode)
}

#test
{
    var types: [?] typeinfo = [#typeof(ReflectMode), #typeof(#type [2] ReflectMode), #typeof(#type [..] ReflectMode), #typeof(isSecond)]
    let enumInfo  = assume cast(*const Swag.TypeInfoEnum, types[0])
    let arrayInfo = assume cast(*const Swag.TypeInfoArray, types[1])
    let sliceInfo = assume cast(*const Swag.TypeInfoSlice, types[2])
    let funcInfo  = assume cast (*const Swag.TypeInfoFunc, types[3])
    Swag.require(types[0] == ReflectMode)
    Swag.require(types[1] == #type [2] ReflectMode)
    Swag.require(types[2] == #type [..] ReflectMode)
    Swag.require(types[3] == #type func(ReflectMode)->bool)
    Swag.require(enumInfo.rawType == s16)
    Swag.require(arrayInfo.count == 2)
    Swag.require(arrayInfo.pointedType == ReflectMode)
    Swag.require(sliceInfo.pointedType == ReflectMode)
    Swag.require(funcInfo.parameters![0].pointedType == ReflectMode)
    Swag.require(funcInfo.returnType == bool)
}
