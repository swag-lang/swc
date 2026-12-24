#global private
using Swag

alias SimplePingFn         = func(*const SimpleMethodProbe)->s32
alias GenericCopyFromFn    = func(*GenericMethodProbe!{s32}, [..] const s32)->s32
alias ExportedScaleValueFn = func(s32, s32)->s32
alias ExportedAddFn        = func(*ExportedMethodProbe, s32)->s32
alias ExportedScaledFn     = func(*const ExportedMethodProbe, s32)->s32
alias ExportedScoreFn      = func(*ExportedMethodProbe, s32)->s32

struct HiddenMethodProbe
{
    value: s32
}

impl HiddenMethodProbe
{
    mtd hidden()->s32
    {
        return .value
    }
}

#[Swag.ExportType(.Methods)]
struct SimpleMethodProbe
{
    value: s32
}

impl SimpleMethodProbe
{
    mtd const ping()->s32
    {
        return .value + 1
    }

    #[Macro]
    mtd visitMacro(stmt: #code)
    {
        #inject(stmt)
    }
}

#[Swag.ExportType(.Methods)]
struct GenericMethodProbe!{T}
{
    value: T
}

impl GenericMethodProbe
{
    mtd copyFrom(values: [..] const T)->T
    {
        .value = values[0]
        return .value
    }
}

interface IExportedMethodScore
{
    mtd score(bonus: s32)->s32
}

#[Swag.ExportType(.Methods)]
struct ExportedMethodProbe
{
    value: s32
}

impl ExportedMethodProbe
{
    func scaleValue(value, factor: s32)->s32
    {
        return value * factor
    }

    mtd add(delta: s32)->s32
    {
        .value += delta
        return .value
    }

    mtd const scaled(factor: s32)->s32
    {
        return .value * factor
    }

    #[Mixin]
    func injectStmt(stmt: #code)
    {
        #inject(stmt)
    }

    #[Compiler]
    func compilerOnly()->s32
    {
        return 77
    }
}

impl IExportedMethodScore for ExportedMethodProbe
{
    mtd impl score(bonus: s32)->s32
    {
        return .value + bonus
    }
}

const HIDDEN_INFO          = assume cast(*const Swag.TypeInfoStruct, #typeof(HiddenMethodProbe))
const SIMPLE_INFO          = assume cast(*const Swag.TypeInfoStruct, #typeof(SimpleMethodProbe))
const GENERIC_INFO         = assume cast(*const Swag.TypeInfoStruct, #typeof(GenericMethodProbe))
const ARRAY_INFO           = assume cast(*const Swag.TypeInfoStruct, #typeof(GenericMethodProbe!{s32}))
const EXPORTED_INFO        = assume cast(*const Swag.TypeInfoStruct, #typeof(ExportedMethodProbe))
const SIMPLE_METHOD_INFO   = SIMPLE_INFO.methods[0]
const ARRAY_METHOD_INFO    = ARRAY_INFO.methods[0]
const EXPORTED_SCALE_INFO  = EXPORTED_INFO.methods[0]
const EXPORTED_ADD_INFO    = EXPORTED_INFO.methods[1]
const EXPORTED_SCALED_INFO = EXPORTED_INFO.methods[2]
const EXPORTED_SCORE_INFO  = EXPORTED_INFO.methods[3]
const SIMPLE_METHOD_TYPE   = assume cast(maybe *const Swag.TypeInfoFunc, SIMPLE_METHOD_INFO.pointedType)
const ARRAY_METHOD_TYPE    = assume cast(maybe *const Swag.TypeInfoFunc, ARRAY_METHOD_INFO.pointedType)
const EXPORTED_SCALE_TYPE  = assume cast(maybe *const Swag.TypeInfoFunc, EXPORTED_SCALE_INFO.pointedType)
const EXPORTED_ADD_TYPE    = assume cast(maybe *const Swag.TypeInfoFunc, EXPORTED_ADD_INFO.pointedType)
const EXPORTED_SCALED_TYPE = assume cast(maybe *const Swag.TypeInfoFunc, EXPORTED_SCALED_INFO.pointedType)
const EXPORTED_SCORE_TYPE  = assume cast(maybe *const Swag.TypeInfoFunc, EXPORTED_SCORE_INFO.pointedType)

func hasExpectedMethodReflection(type: typeinfo, expectedCount: u64, expectedName: string)->bool
{
    let info = assume cast(*const Swag.TypeInfoStruct, type)
    if info.methods.count != expectedCount
    {
        return false
    }

    if expectedCount == 0
    {
        return true
    }

    let methods = unwrap info.methods
    let m0Type  = methods[0].pointedType
    return methods[0].name == expectedName and
           m0Type != null and m0Type.kind == .Func and
           methods[0].value != null
}

func hasMethodNamed(type: typeinfo, expectedName: string)->bool
{
    let info = assume cast(*const Swag.TypeInfoStruct, type)
    for ref methodInfo in info.methods
    {
        if methodInfo.name == expectedName
        {
            return true
        }
    }

    return false
}

func callReflectedSimpleMethod(type: typeinfo, seed: s32)->bool
{
    let info = assume cast(*const Swag.TypeInfoStruct, type)
    if info.methods.count != 1
    {
        return false
    }

    let methodInfo = info.methods![0]
    let methodType = assume cast(maybe *const Swag.TypeInfoFunc, methodInfo.pointedType)
    if methodType == null
    {
        return false
    }
    let params = methodType.parameters
    if methodInfo.name != "ping" or
       methodType.kind != .Func or
       params == null or
       params.count != 1 or
       params[0].pointedType != #type *const SimpleMethodProbe or
       methodType.returnType != s32 or
       methodInfo.value == null
    {
        return false
    }

    var probe: SimpleMethodProbe = SimpleMethodProbe{value: seed}
    let method = cast(SimplePingFn, methodInfo.value)
    return method(ref probe) == seed + 1
}

func callReflectedGenericMethod(type: typeinfo, start: s32, next: s32)->bool
{
    let info = assume cast(*const Swag.TypeInfoStruct, type)
    if info.methods.count != 1
    {
        return false
    }

    let methodInfo = info.methods![0]
    let methodType = assume cast(maybe *const Swag.TypeInfoFunc, methodInfo.pointedType)
    if methodType == null
    {
        return false
    }
    let params = methodType.parameters
    if methodInfo.name != "copyFrom" or
       methodType.kind != .Func or
       params == null or
       params.count != 2 or
       params[0].pointedType != #type *GenericMethodProbe!{s32} or
       params[1].pointedType != #type [..] const s32 or
       methodType.returnType != s32 or
       methodInfo.value == null
    {
        return false
    }

    var probe: GenericMethodProbe!{s32} = {value: start}
    let values = [next, start]
    let method = cast(GenericCopyFromFn, methodInfo.value)
    let result = method(ref probe, values)
    return result == next and probe.value == next
}

func callReflectedExportedMethods(type: typeinfo, seed: s32)->bool
{
    let info = assume cast(*const Swag.TypeInfoStruct, type)
    if info.methods.count != 4
    {
        return false
    }

    let methods    = unwrap info.methods
    let scaleInfo  = methods[0]
    let addInfo    = methods[1]
    let scaledInfo = methods[2]
    let scoreInfo  = methods[3]

    let scaleType  = assume cast(maybe *const Swag.TypeInfoFunc, scaleInfo.pointedType)
    let addType    = assume cast(maybe *const Swag.TypeInfoFunc, addInfo.pointedType)
    let scaledType = assume cast(maybe *const Swag.TypeInfoFunc, scaledInfo.pointedType)
    let scoreType  = assume cast(maybe *const Swag.TypeInfoFunc, scoreInfo.pointedType)
    if scaleType == null or addType == null or scaledType == null or scoreType == null
    {
        return false
    }

    let scaleParams = scaleType.parameters
    if scaleInfo.name != "scaleValue" or
       scaleType.kind != .Func or
       scaleParams == null or
       scaleParams.count != 2 or
       scaleParams[0].pointedType != s32 or
       scaleParams[1].pointedType != s32 or
       scaleType.returnType != s32 or
       scaleInfo.value == null
    {
        return false
    }

    let addParams = addType.parameters
    if addInfo.name != "add" or
       addType.kind != .Func or
       addParams == null or
       addParams.count != 2 or
       addParams[0].pointedType != #type *ExportedMethodProbe or
       addParams[1].pointedType != s32 or
       addType.returnType != s32 or
       addInfo.value == null
    {
        return false
    }

    let scaledParams = scaledType.parameters
    if scaledInfo.name != "scaled" or
       scaledType.kind != .Func or
       scaledParams == null or
       scaledParams.count != 2 or
       scaledParams[0].pointedType != #type *const ExportedMethodProbe or
       scaledParams[1].pointedType != s32 or
       scaledType.returnType != s32 or
       scaledInfo.value == null
    {
        return false
    }

    let scoreParams = scoreType.parameters
    if scoreInfo.name != "score" or
       scoreType.kind != .Func or
       scoreParams == null or
       scoreParams.count != 2 or
       scoreParams[0].pointedType != #type *ExportedMethodProbe or
       scoreParams[1].pointedType != s32 or
       scoreType.returnType != s32 or
       scoreInfo.value == null
    {
        return false
    }

    let scaleValue = cast(ExportedScaleValueFn, scaleInfo.value)
    if scaleValue(seed, 3) != seed * 3
    {
        return false
    }

    var probe: ExportedMethodProbe = ExportedMethodProbe{value: seed}

    let add = cast(ExportedAddFn, addInfo.value)
    if add(ref probe, 5) != seed + 5 or probe.value != seed + 5
    {
        return false
    }

    let scaled = cast(ExportedScaledFn, scaledInfo.value)
    if scaled(ref probe, 2) != (seed + 5) * 2
    {
        return false
    }

    let score = cast(ExportedScoreFn, scoreInfo.value)
    if score(ref probe, 7) != seed + 12
    {
        return false
    }

    return not hasMethodNamed(type, "injectStmt") and not hasMethodNamed(type, "compilerOnly")
}

func compileTimeMethodReflectionWorks()->bool
{
    // Optional method addresses may be absent while their bodies are still being analyzed.
    // Direct calls establish readiness before comparing the reflected signatures and calls.
    var simple     = SimpleMethodProbe{value: 41}
    let directPing = simple.ping()
    Swag.assert(directPing == 42)

    var generic    = GenericMethodProbe!{s32}{value: 1}
    let values     = [17, 1]
    let directCopy = generic.copyFrom(values)
    Swag.assert(directCopy == 17 and generic.value == 17)

    var exported     = ExportedMethodProbe{value: 10}
    let directScale  = ExportedMethodProbe.scaleValue(10, 3)
    let directAdd    = exported.add(5)
    let directScaled = exported.scaled(2)
    let scorer: IExportedMethodScore = ref exported
    let directScore  = scorer.score(7)
    Swag.assert(directScale == 30 and directAdd == 15 and directScaled == 30 and directScore == 22)

    var result = true
    result = hasExpectedMethodReflection(#typeof(HiddenMethodProbe), 0, "") and result
    result = hasExpectedMethodReflection(#typeof(SimpleMethodProbe), 1, "ping") and result
    result = hasExpectedMethodReflection(#typeof(GenericMethodProbe), 0, "") and result
    result = hasExpectedMethodReflection(#typeof(GenericMethodProbe!{s32}), 1, "copyFrom") and result
    result = hasExpectedMethodReflection(#typeof(ExportedMethodProbe), 4, "scaleValue") and result
    result = callReflectedSimpleMethod(#typeof(SimpleMethodProbe), 41) and result
    result = callReflectedGenericMethod(#typeof(GenericMethodProbe!{s32}), 1, 17) and result
    result = callReflectedExportedMethods(#typeof(ExportedMethodProbe), 10) and result
    return result
}

const COMPILE_TIME_METHOD_REFLECTION_OK = #run compileTimeMethodReflectionWorks()

#assert(HIDDEN_INFO.methods == null)

#assert(SIMPLE_INFO.methods.count == 1)
#assert(SIMPLE_METHOD_INFO.name == "ping")
#assert(SIMPLE_METHOD_INFO.pointedType.kind == .Func)
#assert(SIMPLE_METHOD_TYPE.parameters.count == 1)
#assert(SIMPLE_METHOD_TYPE.parameters[0].pointedType == #type *const SimpleMethodProbe)
#assert(SIMPLE_METHOD_TYPE.returnType == s32)

#assert(GENERIC_INFO.name == "GenericMethodProbe")
#assert(GENERIC_INFO.methods == null)

#assert(ARRAY_INFO.methods.count == 1)
#assert(ARRAY_METHOD_INFO.name == "copyFrom")
#assert(ARRAY_METHOD_INFO.pointedType.kind == .Func)
#assert(ARRAY_METHOD_TYPE.parameters.count == 2)
#assert(ARRAY_METHOD_TYPE.parameters[0].pointedType == #type *GenericMethodProbe!{s32})
#assert(ARRAY_METHOD_TYPE.parameters[1].pointedType == #type [..] const s32)
#assert(ARRAY_METHOD_TYPE.returnType == s32)

#assert(EXPORTED_INFO.methods.count == 4)
#assert(EXPORTED_SCALE_INFO.name == "scaleValue")
#assert(EXPORTED_SCALE_INFO.pointedType.kind == .Func)
#assert(EXPORTED_SCALE_TYPE.parameters.count == 2)
#assert(EXPORTED_SCALE_TYPE.parameters[0].pointedType == s32)
#assert(EXPORTED_SCALE_TYPE.parameters[1].pointedType == s32)
#assert(EXPORTED_SCALE_TYPE.returnType == s32)

#assert(EXPORTED_ADD_INFO.name == "add")
#assert(EXPORTED_ADD_INFO.pointedType.kind == .Func)
#assert(EXPORTED_ADD_TYPE.parameters.count == 2)
#assert(EXPORTED_ADD_TYPE.parameters[0].pointedType == #type *ExportedMethodProbe)
#assert(EXPORTED_ADD_TYPE.parameters[1].pointedType == s32)
#assert(EXPORTED_ADD_TYPE.returnType == s32)

#assert(EXPORTED_SCALED_INFO.name == "scaled")
#assert(EXPORTED_SCALED_INFO.pointedType.kind == .Func)
#assert(EXPORTED_SCALED_TYPE.parameters.count == 2)
#assert(EXPORTED_SCALED_TYPE.parameters[0].pointedType == #type *const ExportedMethodProbe)
#assert(EXPORTED_SCALED_TYPE.parameters[1].pointedType == s32)
#assert(EXPORTED_SCALED_TYPE.returnType == s32)

#assert(EXPORTED_SCORE_INFO.name == "score")
#assert(EXPORTED_SCORE_INFO.pointedType.kind == .Func)
#assert(EXPORTED_SCORE_TYPE.parameters.count == 2)
#assert(EXPORTED_SCORE_TYPE.parameters[0].pointedType == #type *ExportedMethodProbe)
#assert(EXPORTED_SCORE_TYPE.parameters[1].pointedType == s32)
#assert(EXPORTED_SCORE_TYPE.returnType == s32)

const NO_INJECT_STMT_METHOD   = #run not hasMethodNamed(#typeof(ExportedMethodProbe), "injectStmt")
const NO_COMPILER_ONLY_METHOD = #run not hasMethodNamed(#typeof(ExportedMethodProbe), "compilerOnly")
#assert(NO_INJECT_STMT_METHOD)
#assert(NO_COMPILER_ONLY_METHOD)
#assert(COMPILE_TIME_METHOD_REFLECTION_OK)
