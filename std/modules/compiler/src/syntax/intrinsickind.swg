#global #[Swag.StrictSafety]
#global public

using Core

// Names every operation the language spells `Swag.name(...)` and the compiler implements itself.
//
// The members follow the byte order of their spelling, which is what the lookup by name relies on.
enum IntrinsicKind: u8
{
    None                         // Not an intrinsic
    ShaderLink                   // Internal operation of Swag.Shader.link
    X64CpuId                     // `Swag.__x64CpuId`
    X64ReadXcr0                  // `Swag.__x64ReadXcr0`
    Abs                          // `Swag.abs`
    ACos                         // `Swag.acos`
    Args                         // `Swag.args`
    ASin                         // `Swag.asin`
    Assert                       // `Swag.assert`
    ATan                         // `Swag.atan`
    ATan2                        // `Swag.atan2`
    AtomicAdd                    // `Swag.atomicAdd`
    AtomicAnd                    // `Swag.atomicAnd`
    AtomicCmpXchg                // `Swag.atomicCompareExchange`
    AtomicXchg                   // `Swag.atomicExchange`
    AtomicGet                    // `Swag.atomicLoad`
    AtomicOr                     // `Swag.atomicOr`
    AtomicSet                    // `Swag.atomicStore`
    AtomicXor                    // `Swag.atomicXor`
    Breakpoint                   // `Swag.breakpoint`
    ByteSwap                     // `Swag.byteSwap`
    Ceil                         // `Swag.ceil`
    Check                        // `Swag.check`
    Compiler                     // `Swag.compiler`
    CompilerError                // `Swag.compilerError`
    CompilerWarning              // `Swag.compilerWarning`
    Cos                          // `Swag.cos`
    Cosh                         // `Swag.cosh`
    CountOnes                    // `Swag.countOnes`
    Drop                         // `Swag.drop`
    Exp                          // `Swag.exp`
    Exp2                         // `Swag.exp2`
    Floor                        // `Swag.floor`
    FusedMulAdd                  // `Swag.fusedMulAdd`
    GetContext                   // `Swag.getContext`
    Init                         // `Swag.init`
    Jit                          // `Swag.jit`
    KindOf                       // `Swag.kindOf`
    LeadingZeros                 // `Swag.leadingZeros`
    Log                          // `Swag.log`
    Log10                        // `Swag.log10`
    Log2                         // `Swag.log2`
    MakeAny                      // `Swag.makeAny`
    MakeInterface                // `Swag.makeInterface`
    MakeSlice                    // `Swag.makeSlice`
    MakeString                   // `Swag.makeString`
    Max                          // `Swag.max`
    MemCmp                       // `Swag.memcmp`
    MemCpy                       // `Swag.memcpy`
    MemMove                      // `Swag.memmove`
    MemSet                       // `Swag.memset`
    Min                          // `Swag.min`
    Modules                      // `Swag.modules`
    MulAdd                       // `Swag.mulAdd`
    MulWide                      // `Swag.mulWide`
    Panic                        // `Swag.panic`
    PostCopy                     // `Swag.postCopy`
    PostMove                     // `Swag.postMove`
    Pow                          // `Swag.pow`
    Prefetch                     // `Swag.prefetch`
    Print                        // `Swag.print`
    ProcessInfo                  // `Swag.processInfo`
    Prove                        // `Swag.prove`
    Require                      // `Swag.require`
    Rol                          // `Swag.rol`
    Ror                          // `Swag.ror`
    Round                        // `Swag.round`
    RtFlags                      // `Swag.runtimeFlags`
    SafetyPanic                  // `Swag.safetyPanic`
    SetContext                   // `Swag.setContext`
    ShaderOf                     // `Swag.shaderOf`
    Sin                          // `Swag.sin`
    Sinh                         // `Swag.sinh`
    Sqrt                         // `Swag.sqrt`
    StringCmp                    // `Swag.stringCmp`
    TableOf                      // `Swag.tableOf`
    Tan                          // `Swag.tan`
    Tanh                         // `Swag.tanh`
    TrailingZeros                // `Swag.trailingZeros`
    Trunc                        // `Swag.trunc`
    TypeCmp                      // `Swag.typeCmp`
    VecAesDecryptLastRound       // `Swag.vecAesDecryptLastRound`
    VecAesDecryptRound           // `Swag.vecAesDecryptRound`
    VecAesEncryptLastRound       // `Swag.vecAesEncryptLastRound`
    VecAesEncryptRound           // `Swag.vecAesEncryptRound`
    VecAesInverseMixColumns      // `Swag.vecAesInverseMixColumns`
    VecAlign                     // `Swag.vecAlign`
    VecAll                       // `Swag.vecAll`
    VecAny                       // `Swag.vecAny`
    VecAvgR                      // `Swag.vecAvgRound`
    VecClmul                     // `Swag.vecCarrylessMul`
    VecClmul2XorPair             // `Swag.vecCarrylessMul2XorPair`
    VecClmul2XorQuad             // `Swag.vecCarrylessMul2XorQuad`
    VecCarrylessProductSum16     // `Swag.vecCarrylessProductSum16`
    VecCross                     // `Swag.vecCross`
    VecDot                       // `Swag.vecDot`
    VecDotAddPairs               // `Swag.vecDotAddPairs`
    VecGather                    // `Swag.vecGather`
    VecHalfHi                    // `Swag.vecHalfHi`
    VecHalfLo                    // `Swag.vecHalfLo`
    VecInterleaveHi              // `Swag.vecInterleaveHi`
    VecInterleaveLo              // `Swag.vecInterleaveLo`
    VecJoin                      // `Swag.vecJoin`
    VecLength                    // `Swag.vecLength`
    VecMask                      // `Swag.vecMask`
    VecMadd                      // `Swag.vecMulAddPairs`
    VecMaddUBS                   // `Swag.vecMulAddPairsSat`
    VecMulHi                     // `Swag.vecMulHigh`
    VecMulRoundQ15               // `Swag.vecMulRoundQ15`
    VecMultiplyAdd52High         // `Swag.vecMultiplyAdd52High`
    VecMultiplyAdd52Low          // `Swag.vecMultiplyAdd52Low`
    VecPackSS                    // `Swag.vecNarrowSatS`
    VecPackUS                    // `Swag.vecNarrowSatU`
    VecNormalized                // `Swag.vecNormalized`
    VecPerm                      // `Swag.vecPermute`
    VecReduceAdd                 // `Swag.vecReduceAdd`
    VecReduceAnd                 // `Swag.vecReduceAnd`
    VecReduceMax                 // `Swag.vecReduceMax`
    VecReduceMin                 // `Swag.vecReduceMin`
    VecReduceOr                  // `Swag.vecReduceOr`
    VecReduceXor                 // `Swag.vecReduceXor`
    VecRotateRight               // `Swag.vecRotateRight`
    VecSatAdd                    // `Swag.vecSatAdd`
    VecSatSub                    // `Swag.vecSatSub`
    VecSelect                    // `Swag.vecSelect`
    VecSha1NextE                 // `Swag.vecSha1NextE`
    VecSha1Rounds4               // `Swag.vecSha1Rounds4`
    VecSha1Schedule1             // `Swag.vecSha1Schedule1`
    VecSha1Schedule2             // `Swag.vecSha1Schedule2`
    VecSha256Rounds2             // `Swag.vecSha256Rounds2`
    VecSha256Schedule1           // `Swag.vecSha256Schedule1`
    VecSha256Schedule2           // `Swag.vecSha256Schedule2`
    VecShuffle                   // `Swag.vecShuffle`
    VecShuffle2                  // `Swag.vecShuffle2`
    VecSplat                     // `Swag.vecSplat`
    VecSplatWide                 // `Swag.vecSplatWide`
    VecSad                       // `Swag.vecSumAbsDiff`
    VecTruncS32                  // `Swag.vecTruncToS32`
    VecWeightedByteSums          // `Swag.vecWeightedByteSums`
    VecWidenHi                   // `Swag.vecWidenHi`
    VecWidenLo                   // `Swag.vecWidenLo`
}

// Describes one intrinsic.
private struct IntrinsicInfo
{
    kind:    IntrinsicKind
    name:    string
    minimum: u8
    maximum: u8
}

// Upper bound of an intrinsic that takes any number of arguments.
private const AnyCount = 255_u8

private const IntrinsicInfos: [?] IntrinsicInfo = [
    {.ShaderLink,               "__shaderLink",             2, 3},
    {.X64CpuId,                 "__x64CpuId",               3, 3},
    {.X64ReadXcr0,              "__x64ReadXcr0",            0, 0},
    {.Abs,                      "abs",                      1, 1},
    {.ACos,                     "acos",                     1, 1},
    {.Args,                     "args",                     0, 0},
    {.ASin,                     "asin",                     1, 1},
    {.Assert,                   "assert",                   1, 3},
    {.ATan,                     "atan",                     1, 1},
    {.ATan2,                    "atan2",                    2, 2},
    {.AtomicAdd,                "atomicAdd",                2, 2},
    {.AtomicAnd,                "atomicAnd",                2, 2},
    {.AtomicCmpXchg,            "atomicCompareExchange",    3, 3},
    {.AtomicXchg,               "atomicExchange",           2, 2},
    {.AtomicGet,                "atomicLoad",               1, 1},
    {.AtomicOr,                 "atomicOr",                 2, 2},
    {.AtomicSet,                "atomicStore",              2, 2},
    {.AtomicXor,                "atomicXor",                2, 2},
    {.Breakpoint,               "breakpoint",               0, 0},
    {.ByteSwap,                 "byteSwap",                 1, 1},
    {.Ceil,                     "ceil",                     1, 1},
    {.Check,                    "check",                    1, 3},
    {.Compiler,                 "compiler",                 0, 0},
    {.CompilerError,            "compilerError",            2, 2},
    {.CompilerWarning,          "compilerWarning",          2, 2},
    {.Cos,                      "cos",                      1, 1},
    {.Cosh,                     "cosh",                     1, 1},
    {.CountOnes,                "countOnes",                1, 1},
    {.Drop,                     "drop",                     1, 2},
    {.Exp,                      "exp",                      1, 1},
    {.Exp2,                     "exp2",                     1, 1},
    {.Floor,                    "floor",                    1, 1},
    {.FusedMulAdd,              "fusedMulAdd",              3, 3},
    {.GetContext,               "getContext",               0, 0},
    {.Init,                     "init",                     1, 2},
    {.Jit,                      "jit",                      0, 0},
    {.KindOf,                   "kindOf",                   1, 1},
    {.LeadingZeros,             "leadingZeros",             1, 1},
    {.Log,                      "log",                      1, 1},
    {.Log10,                    "log10",                    1, 1},
    {.Log2,                     "log2",                     1, 1},
    {.MakeAny,                  "makeAny",                  2, 2},
    {.MakeInterface,            "makeInterface",            3, 3},
    {.MakeSlice,                "makeSlice",                2, 2},
    {.MakeString,               "makeString",               2, 2},
    {.Max,                      "max",                      2, 2},
    {.MemCmp,                   "memcmp",                   3, 3},
    {.MemCpy,                   "memcpy",                   3, 3},
    {.MemMove,                  "memmove",                  3, 3},
    {.MemSet,                   "memset",                   3, 3},
    {.Min,                      "min",                      2, 2},
    {.Modules,                  "modules",                  0, 0},
    {.MulAdd,                   "mulAdd",                   3, 3},
    {.MulWide,                  "mulWide",                  3, 5},
    {.Panic,                    "panic",                    2, 2},
    {.PostCopy,                 "postCopy",                 1, 2},
    {.PostMove,                 "postMove",                 1, 2},
    {.Pow,                      "pow",                      2, 2},
    {.Prefetch,                 "prefetch",                 1, 1},
    {.Print,                    "print",                    1, AnyCount},
    {.ProcessInfo,              "processInfo",              0, 0},
    {.Prove,                    "prove",                    1, 1},
    {.Require,                  "require",                  1, 3},
    {.Rol,                      "rol",                      2, 2},
    {.Ror,                      "ror",                      2, 2},
    {.Round,                    "round",                    1, 1},
    {.RtFlags,                  "runtimeFlags",             0, 0},
    {.SafetyPanic,              "safetyPanic",              2, 2},
    {.SetContext,               "setContext",               1, 1},
    {.ShaderOf,                 "shaderOf",                 1, 3},
    {.Sin,                      "sin",                      1, 1},
    {.Sinh,                     "sinh",                     1, 1},
    {.Sqrt,                     "sqrt",                     1, 1},
    {.StringCmp,                "stringCmp",                2, 2},
    {.TableOf,                  "tableOf",                  2, 2},
    {.Tan,                      "tan",                      1, 1},
    {.Tanh,                     "tanh",                     1, 1},
    {.TrailingZeros,            "trailingZeros",            1, 1},
    {.Trunc,                    "trunc",                    1, 1},
    {.TypeCmp,                  "typeCmp",                  3, 3},
    {.VecAesDecryptLastRound,   "vecAesDecryptLastRound",   2, 2},
    {.VecAesDecryptRound,       "vecAesDecryptRound",       2, 2},
    {.VecAesEncryptLastRound,   "vecAesEncryptLastRound",   2, 2},
    {.VecAesEncryptRound,       "vecAesEncryptRound",       2, 2},
    {.VecAesInverseMixColumns,  "vecAesInverseMixColumns",  1, 1},
    {.VecAlign,                 "vecAlign",                 3, 3},
    {.VecAll,                   "vecAll",                   1, 1},
    {.VecAny,                   "vecAny",                   1, 1},
    {.VecAvgR,                  "vecAvgRound",              2, 2},
    {.VecClmul,                 "vecCarrylessMul",          3, 3},
    {.VecClmul2XorPair,         "vecCarrylessMul2XorPair",  5, 5},
    {.VecClmul2XorQuad,         "vecCarrylessMul2XorQuad",  3, 5},
    {.VecCarrylessProductSum16, "vecCarrylessProductSum16", 4, 4},
    {.VecCross,                 "vecCross",                 2, 2},
    {.VecDot,                   "vecDot",                   2, 2},
    {.VecDotAddPairs,           "vecDotAddPairs",           3, 3},
    {.VecGather,                "vecGather",                2, 2},
    {.VecHalfHi,                "vecHalfHi",                1, 1},
    {.VecHalfLo,                "vecHalfLo",                1, 1},
    {.VecInterleaveHi,          "vecInterleaveHi",          2, 2},
    {.VecInterleaveLo,          "vecInterleaveLo",          2, 2},
    {.VecJoin,                  "vecJoin",                  2, 2},
    {.VecLength,                "vecLength",                1, 1},
    {.VecMask,                  "vecMask",                  1, 1},
    {.VecMadd,                  "vecMulAddPairs",           2, 2},
    {.VecMaddUBS,               "vecMulAddPairsSat",        2, 2},
    {.VecMulHi,                 "vecMulHigh",               2, 2},
    {.VecMulRoundQ15,           "vecMulRoundQ15",           2, 2},
    {.VecMultiplyAdd52High,     "vecMultiplyAdd52High",     3, 3},
    {.VecMultiplyAdd52Low,      "vecMultiplyAdd52Low",      3, 3},
    {.VecPackSS,                "vecNarrowSatS",            2, 2},
    {.VecPackUS,                "vecNarrowSatU",            2, 2},
    {.VecNormalized,            "vecNormalized",            1, 1},
    {.VecPerm,                  "vecPermute",               2, 2},
    {.VecReduceAdd,             "vecReduceAdd",             1, 1},
    {.VecReduceAnd,             "vecReduceAnd",             1, 1},
    {.VecReduceMax,             "vecReduceMax",             1, 1},
    {.VecReduceMin,             "vecReduceMin",             1, 1},
    {.VecReduceOr,              "vecReduceOr",              1, 1},
    {.VecReduceXor,             "vecReduceXor",             1, 1},
    {.VecRotateRight,           "vecRotateRight",           2, 2},
    {.VecSatAdd,                "vecSatAdd",                2, 2},
    {.VecSatSub,                "vecSatSub",                2, 2},
    {.VecSelect,                "vecSelect",                3, 3},
    {.VecSha1NextE,             "vecSha1NextE",             2, 2},
    {.VecSha1Rounds4,           "vecSha1Rounds4",           3, 3},
    {.VecSha1Schedule1,         "vecSha1Schedule1",         2, 2},
    {.VecSha1Schedule2,         "vecSha1Schedule2",         2, 2},
    {.VecSha256Rounds2,         "vecSha256Rounds2",         3, 3},
    {.VecSha256Schedule1,       "vecSha256Schedule1",       2, 2},
    {.VecSha256Schedule2,       "vecSha256Schedule2",       2, 2},
    {.VecShuffle,               "vecShuffle",               2, 2},
    {.VecShuffle2,              "vecShuffle2",              3, 3},
    {.VecSplat,                 "vecSplat",                 1, 1},
    {.VecSplatWide,             "vecSplatWide",             1, 1},
    {.VecSad,                   "vecSumAbsDiff",            2, 2},
    {.VecTruncS32,              "vecTruncToS32",            1, 1},
    {.VecWeightedByteSums,      "vecWeightedByteSums",      4, 4},
    {.VecWidenHi,               "vecWidenHi",               1, 1},
    {.VecWidenLo,               "vecWidenLo",               1, 1}]

impl IntrinsicKind
{
    // Returns the intrinsic spelled `Swag.name`, or [[Compiler.IntrinsicKind.None]].
    func fromName(name: string)->IntrinsicKind
    {
        var low  = 0_u64
        var high = cast(u64, IntrinsicInfos.count)
        while low < high
        {
            let mid   = (low + high) / 2
            let order = Utf8.compare(IntrinsicInfos[mid].name, name)
            if order == 0
            {
                return IntrinsicInfos[mid].kind
            }

            if order < 0
            {
                low = mid + 1
            }
            else
            {
                high = mid
            }
        }

        return .None
    }

    // Returns the name after `Swag.`, or an empty string for [[Compiler.IntrinsicKind.None]].
    mtd name()->string => me == .None ? "" : IntrinsicInfos[cast(u32, me) - 1].name

    // Returns the number of arguments a call that passes `actual` of them must have.
    //
    // The result equals `actual` when the call is well formed.
    mtd requiredCount(actual: u32)->u32
    {
        if me == .None
        {
            return actual
        }

        // These two accept three or five arguments and nothing between.
        let info = ref IntrinsicInfos[cast(u32, me) - 1]
        if (me == .MulWide or me == .VecClmul2XorQuad) and actual == 4
        {
            return me == .MulWide ? 3 : 5
        }

        if actual < info.minimum
        {
            return info.minimum
        }

        return info.maximum != AnyCount and actual > info.maximum ? info.maximum : actual
    }
}
