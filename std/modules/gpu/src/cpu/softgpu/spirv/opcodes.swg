#global #[Swag.StrictSafety]
#global namespace SoftGpu.Spirv

using Swag, Core

// SPIR-V opcodes that the decoder knows by name, so a rejected module reports the opcode and
// not a number. The values are those of the SPIR-V specification.
#[Swag.Incomplete]
enum SpvOp: u32
{
    Nop                                = 0
    Undef                              = 1
    SourceContinued                    = 2
    Source                             = 3
    SourceExtension                    = 4
    Name                               = 5
    MemberName                         = 6
    String                             = 7
    Line                               = 8
    Extension                          = 10
    ExtInstImport                      = 11
    ExtInst                            = 12
    MemoryModel                        = 14
    EntryPoint                         = 15
    ExecutionMode                      = 16
    Capability                         = 17
    TypeVoid                           = 19
    TypeBool                           = 20
    TypeInt                            = 21
    TypeFloat                          = 22
    TypeVector                         = 23
    TypeMatrix                         = 24
    TypeImage                          = 25
    TypeSampler                        = 26
    TypeSampledImage                   = 27
    TypeArray                          = 28
    TypeRuntimeArray                   = 29
    TypeStruct                         = 30
    TypeOpaque                         = 31
    TypePointer                        = 32
    TypeFunction                       = 33
    TypeEvent                          = 34
    TypeDeviceEvent                    = 35
    TypeReserveId                      = 36
    TypeQueue                          = 37
    TypePipe                           = 38
    TypeForwardPointer                 = 39
    ConstantTrue                       = 41
    ConstantFalse                      = 42
    Constant                           = 43
    ConstantComposite                  = 44
    ConstantSampler                    = 45
    ConstantNull                       = 46
    SpecConstantTrue                   = 48
    SpecConstantFalse                  = 49
    SpecConstant                       = 50
    SpecConstantComposite              = 51
    SpecConstantOp                     = 52
    Function                           = 54
    FunctionParameter                  = 55
    FunctionEnd                        = 56
    FunctionCall                       = 57
    Variable                           = 59
    ImageTexelPointer                  = 60
    Load                               = 61
    Store                              = 62
    CopyMemory                         = 63
    CopyMemorySized                    = 64
    AccessChain                        = 65
    InBoundsAccessChain                = 66
    PtrAccessChain                     = 67
    ArrayLength                        = 68
    GenericPtrMemSemantics             = 69
    InBoundsPtrAccessChain             = 70
    Decorate                           = 71
    MemberDecorate                     = 72
    DecorationGroup                    = 73
    GroupDecorate                      = 74
    GroupMemberDecorate                = 75
    VectorExtractDynamic               = 77
    VectorInsertDynamic                = 78
    VectorShuffle                      = 79
    CompositeConstruct                 = 80
    CompositeExtract                   = 81
    CompositeInsert                    = 82
    CopyObject                         = 83
    Transpose                          = 84
    SampledImage                       = 86
    ImageSampleImplicitLod             = 87
    ImageSampleExplicitLod             = 88
    ImageSampleDrefImplicitLod         = 89
    ImageSampleDrefExplicitLod         = 90
    ImageSampleProjImplicitLod         = 91
    ImageSampleProjExplicitLod         = 92
    ImageSampleProjDrefImplicitLod     = 93
    ImageSampleProjDrefExplicitLod     = 94
    ImageFetch                         = 95
    ImageGather                        = 96
    ImageDrefGather                    = 97
    ImageRead                          = 98
    ImageWrite                         = 99
    Image                              = 100
    ImageQueryFormat                   = 101
    ImageQueryOrder                    = 102
    ImageQuerySizeLod                  = 103
    ImageQuerySize                     = 104
    ImageQueryLod                      = 105
    ImageQueryLevels                   = 106
    ImageQuerySamples                  = 107
    ConvertFToU                        = 109
    ConvertFToS                        = 110
    ConvertSToF                        = 111
    ConvertUToF                        = 112
    UConvert                           = 113
    SConvert                           = 114
    FConvert                           = 115
    QuantizeToF16                      = 116
    ConvertPtrToU                      = 117
    SatConvertSToU                     = 118
    SatConvertUToS                     = 119
    ConvertUToPtr                      = 120
    PtrCastToGeneric                   = 121
    GenericCastToPtr                   = 122
    GenericCastToPtrExplicit           = 123
    Bitcast                            = 124
    SNegate                            = 126
    FNegate                            = 127
    IAdd                               = 128
    FAdd                               = 129
    ISub                               = 130
    FSub                               = 131
    IMul                               = 132
    FMul                               = 133
    UDiv                               = 134
    SDiv                               = 135
    FDiv                               = 136
    UMod                               = 137
    SRem                               = 138
    SMod                               = 139
    FRem                               = 140
    FMod                               = 141
    VectorTimesScalar                  = 142
    MatrixTimesScalar                  = 143
    VectorTimesMatrix                  = 144
    MatrixTimesVector                  = 145
    MatrixTimesMatrix                  = 146
    OuterProduct                       = 147
    Dot                                = 148
    IAddCarry                          = 149
    ISubBorrow                         = 150
    UMulExtended                       = 151
    SMulExtended                       = 152
    Any                                = 154
    All                                = 155
    IsNan                              = 156
    IsInf                              = 157
    IsFinite                           = 158
    IsNormal                           = 159
    SignBitSet                         = 160
    LessOrGreater                      = 161
    Ordered                            = 162
    Unordered                          = 163
    LogicalEqual                       = 164
    LogicalNotEqual                    = 165
    LogicalOr                          = 166
    LogicalAnd                         = 167
    LogicalNot                         = 168
    Select                             = 169
    IEqual                             = 170
    INotEqual                          = 171
    UGreaterThan                       = 172
    SGreaterThan                       = 173
    UGreaterThanEqual                  = 174
    SGreaterThanEqual                  = 175
    ULessThan                          = 176
    SLessThan                          = 177
    ULessThanEqual                     = 178
    SLessThanEqual                     = 179
    FOrdEqual                          = 180
    FUnordEqual                        = 181
    FOrdNotEqual                       = 182
    FUnordNotEqual                     = 183
    FOrdLessThan                       = 184
    FUnordLessThan                     = 185
    FOrdGreaterThan                    = 186
    FUnordGreaterThan                  = 187
    FOrdLessThanEqual                  = 188
    FUnordLessThanEqual                = 189
    FOrdGreaterThanEqual               = 190
    FUnordGreaterThanEqual             = 191
    ShiftRightLogical                  = 194
    ShiftRightArithmetic               = 195
    ShiftLeftLogical                   = 196
    BitwiseOr                          = 197
    BitwiseXor                         = 198
    BitwiseAnd                         = 199
    Not                                = 200
    BitFieldInsert                     = 201
    BitFieldSExtract                   = 202
    BitFieldUExtract                   = 203
    BitReverse                         = 204
    BitCount                           = 205
    DPdx                               = 207
    DPdy                               = 208
    Fwidth                             = 209
    DPdxFine                           = 210
    DPdyFine                           = 211
    FwidthFine                         = 212
    DPdxCoarse                         = 213
    DPdyCoarse                         = 214
    FwidthCoarse                       = 215
    EmitVertex                         = 218
    EndPrimitive                       = 219
    EmitStreamVertex                   = 220
    EndStreamPrimitive                 = 221
    ControlBarrier                     = 224
    MemoryBarrier                      = 225
    AtomicLoad                         = 227
    AtomicStore                        = 228
    AtomicExchange                     = 229
    AtomicCompareExchange              = 230
    AtomicCompareExchangeWeak          = 231
    AtomicIIncrement                   = 232
    AtomicIDecrement                   = 233
    AtomicIAdd                         = 234
    AtomicISub                         = 235
    AtomicSMin                         = 236
    AtomicUMin                         = 237
    AtomicSMax                         = 238
    AtomicUMax                         = 239
    AtomicAnd                          = 240
    AtomicOr                           = 241
    AtomicXor                          = 242
    Phi                                = 245
    LoopMerge                          = 246
    SelectionMerge                     = 247
    Label                              = 248
    Branch                             = 249
    BranchConditional                  = 250
    Switch                             = 251
    Kill                               = 252
    Return                             = 253
    ReturnValue                        = 254
    Unreachable                        = 255
    LifetimeStart                      = 256
    LifetimeStop                       = 257
    GroupAsyncCopy                     = 259
    GroupWaitEvents                    = 260
    GroupAll                           = 261
    GroupAny                           = 262
    GroupBroadcast                     = 263
    GroupIAdd                          = 264
    GroupFAdd                          = 265
    GroupFMin                          = 266
    GroupUMin                          = 267
    GroupSMin                          = 268
    GroupFMax                          = 269
    GroupUMax                          = 270
    GroupSMax                          = 271
    ReadPipe                           = 274
    WritePipe                          = 275
    NoLine                             = 317
    ExecutionModeId                    = 331
    ImageSparseSampleImplicitLod       = 305
    ImageSparseSampleExplicitLod       = 306
    ImageSparseSampleDrefImplicitLod   = 307
    ImageSparseSampleDrefExplicitLod   = 308
    ImageSparseFetch                   = 313
    ImageSparseGather                  = 314
    ImageSparseDrefGather              = 315
    ImageSparseTexelsResident          = 316
    ImageSparseRead                    = 320
    SizeOf                             = 321
    ModuleProcessed                    = 330
    CopyLogical                        = 400
    PtrEqual                           = 401
    PtrNotEqual                        = 402
    PtrDiff                            = 403
    ColorAttachmentReadEXT             = 4160
    TerminateInvocation                = 4416
    SubgroupBallotKHR                  = 4421
    SubgroupFirstInvocationKHR         = 4422
    SubgroupAllKHR                     = 4428
    SubgroupAnyKHR                     = 4429
    SubgroupAllEqualKHR                = 4430
    SubgroupReadInvocationKHR          = 4432
    TraceRayKHR                        = 4445
    ExecuteCallableKHR                 = 4446
    ConvertUToAccelerationStructureKHR = 4447
    IgnoreIntersectionKHR              = 4448
    TerminateRayKHR                    = 4449
    SDot                               = 4450
    UDot                               = 4451
    SUDot                              = 4452
    TypeRayQueryKHR                    = 4472
    RayQueryInitializeKHR              = 4473
    RayQueryTerminateKHR               = 4474
    RayQueryGenerateIntersectionKHR    = 4475
    RayQueryConfirmIntersectionKHR     = 4476
    RayQueryProceedKHR                 = 4477
    RayQueryGetIntersectionTypeKHR     = 4479
    GroupNonUniformElect               = 333
    GroupNonUniformAll                 = 334
    GroupNonUniformAny                 = 335
    GroupNonUniformAllEqual            = 336
    GroupNonUniformBroadcast           = 337
    GroupNonUniformBroadcastFirst      = 338
    GroupNonUniformBallot              = 339
    GroupNonUniformInverseBallot       = 340
    GroupNonUniformBallotBitExtract    = 341
    GroupNonUniformBallotBitCount      = 342
    GroupNonUniformBallotFindLSB       = 343
    GroupNonUniformBallotFindMSB       = 344
    GroupNonUniformShuffle             = 345
    GroupNonUniformShuffleXor          = 346
    GroupNonUniformShuffleUp           = 347
    GroupNonUniformShuffleDown         = 348
    GroupNonUniformIAdd                = 349
    GroupNonUniformFAdd                = 350
    GroupNonUniformIMul                = 351
    GroupNonUniformFMul                = 352
    GroupNonUniformSMin                = 353
    GroupNonUniformUMin                = 354
    GroupNonUniformFMin                = 355
    GroupNonUniformSMax                = 356
    GroupNonUniformUMax                = 357
    GroupNonUniformFMax                = 358
    GroupNonUniformBitwiseAnd          = 359
    GroupNonUniformBitwiseOr           = 360
    GroupNonUniformBitwiseXor          = 361
    GroupNonUniformLogicalAnd          = 362
    GroupNonUniformLogicalOr           = 363
    GroupNonUniformLogicalXor          = 364
    GroupNonUniformQuadBroadcast       = 365
    GroupNonUniformQuadSwap            = 366
    GroupNonUniformRotateKHR           = 4431
    DemoteToHelperInvocation           = 5380
    IsHelperInvocationEXT              = 5381
    FragmentMaskFetchAMD               = 5011
    TypeAccelerationStructureKHR       = 5341
    ReadClockKHR                       = 5056
    AtomicFAddEXT                      = 6035
    AtomicFMinEXT                      = 5614
    AtomicFMaxEXT                      = 5615
    EmitMeshTasksEXT                   = 5294
    SetMeshOutputsEXT                  = 5295

    RayQueryGetRayTMinKHR                         = 6016
    RayQueryGetRayFlagsKHR                        = 6017
    RayQueryGetIntersectionTKHR                   = 6018
    RayQueryGetIntersectionInstanceCustomIndexKHR = 6019
    RayQueryGetIntersectionInstanceIdKHR          = 6020
    RayQueryGetIntersectionInstanceShaderBindingTableRecordOffsetKHR = 6021
    RayQueryGetIntersectionGeometryIndexKHR       = 6022
    RayQueryGetIntersectionPrimitiveIndexKHR      = 6023
    RayQueryGetIntersectionBarycentricsKHR        = 6024
    RayQueryGetIntersectionFrontFaceKHR           = 6025
    RayQueryGetIntersectionCandidateAABBOpaqueKHR = 6026
    RayQueryGetIntersectionObjectRayDirectionKHR  = 6027
    RayQueryGetIntersectionObjectRayOriginKHR     = 6028
    RayQueryGetWorldRayDirectionKHR               = 6029
    RayQueryGetWorldRayOriginKHR                  = 6030
    RayQueryGetIntersectionObjectToWorldKHR       = 6031
    RayQueryGetIntersectionWorldToObjectKHR       = 6032
}

// Storage classes of a pointer type.
#[Swag.Incomplete]
enum SpvStorage: u32
{
    UniformConstant = 0
    Input           = 1
    Uniform         = 2
    Output          = 3
    Workgroup       = 4
    CrossWorkgroup  = 5
    Private         = 6
    Function        = 7
    Generic         = 8
    PushConstant    = 9
    AtomicCounter   = 10
    Image           = 11
    StorageBuffer   = 12

    PhysicalStorageBuffer   = 5349
    TaskPayloadWorkgroupEXT = 5402
}

// Capabilities that the decoder accepts for a reason or refuses.
#[Swag.Incomplete]
enum SpvCapability: u32
{
    Tessellation             = 3
    Addresses                = 4
    Linkage                  = 5
    Kernel                   = 6
    GroupNonUniform          = 61
    GroupNonUniformQuad      = 68
    WorkgroupLayout8Bit      = 4429
    WorkgroupLayout16Bit     = 4430
    StorageInputOutput16     = 4436
    VulkanMemoryModel        = 5345
    GroupNonUniformRotateKHR = 6026
}

// Execution models of an entry point.
#[Swag.Incomplete]
enum SpvModel: u32
{
    Vertex    = 0
    Geometry  = 3
    Fragment  = 4
    GLCompute = 5
    TaskEXT   = 5364
    MeshEXT   = 5365
}

// Execution modes of an entry point.
#[Swag.Incomplete]
enum SpvMode: u32
{
    OriginUpperLeft     = 7
    EarlyFragmentTests  = 9
    DepthReplacing      = 12
    DepthGreater        = 14
    DepthLess           = 15
    LocalSize           = 17
    OutputVertices      = 26
    OutputPoints        = 27
    LocalSizeId         = 38
    DenormFlushToZero   = 4460
    RoundingModeRTZ     = 4463
    OutputLinesEXT      = 5269
    OutputPrimitivesEXT = 5270
    OutputTrianglesEXT  = 5298
}

// Decorations the decoder reads.
#[Swag.Incomplete]
enum SpvDeco: u32
{
    RelaxedPrecision = 0
    SpecId           = 1
    Block            = 2
    BufferBlock      = 3
    RowMajor         = 4
    ColMajor         = 5
    ArrayStride      = 6
    MatrixStride     = 7
    GLSLShared       = 8
    GLSLPacked       = 9
    BuiltIn          = 11
    NoPerspective    = 13
    Flat             = 14
    Patch            = 15
    Centroid         = 16
    Sample           = 17
    Invariant        = 18
    Restrict         = 19
    Aliased          = 20
    Volatile         = 21
    Coherent         = 23
    NonWritable      = 24
    NonReadable      = 25
    Uniform          = 26
    Location         = 30
    Component        = 31
    Index            = 32
    Binding          = 33
    DescriptorSet    = 34
    Offset           = 35
    FPRoundingMode   = 39
    NonUniform       = 5300
    PerPrimitiveEXT  = 5271
}

// Built-in variable kinds.
#[Swag.Incomplete]
enum SpvBuiltIn: u32
{
    Position             = 0
    PointSize            = 1
    ClipDistance         = 3
    CullDistance         = 4
    VertexId             = 5
    InstanceId           = 6
    PrimitiveId          = 7
    InvocationId         = 8
    Layer                = 9
    ViewportIndex        = 10
    TessLevelOuter       = 11
    TessLevelInner       = 12
    TessCoord            = 13
    PatchVertices        = 14
    FragCoord            = 15
    PointCoord           = 16
    FrontFacing          = 17
    SampleId             = 18
    SamplePosition       = 19
    SampleMask           = 20
    FragDepth            = 22
    HelperInvocation     = 23
    NumWorkgroups        = 24
    WorkgroupSize        = 25
    WorkgroupId          = 26
    LocalInvocationId    = 27
    GlobalInvocationId   = 28
    LocalInvocationIndex = 29
    SubgroupSize         = 36
    NumSubgroups         = 38
    SubgroupId           = 40
    SubgroupInvocationId = 41
    VertexIndex          = 42
    InstanceIndex        = 43
    SubgroupEqMask       = 4416
    SubgroupGeMask       = 4417
    SubgroupGtMask       = 4418
    SubgroupLeMask       = 4419
    SubgroupLtMask       = 4420
    BaseVertex           = 4424
    BaseInstance         = 4425
    DrawIndex            = 4426
    ViewIndex            = 4440

    PrimitivePointIndicesEXT    = 5294
    PrimitiveLineIndicesEXT     = 5295
    PrimitiveTriangleIndicesEXT = 5296
    CullPrimitiveEXT            = 5299
}

// GLSL.std.450 extended instruction numbers.
#[Swag.Incomplete]
enum GlslOp: u32
{
    Round                 = 1
    RoundEven             = 2
    Trunc                 = 3
    FAbs                  = 4
    SAbs                  = 5
    FSign                 = 6
    SSign                 = 7
    Floor                 = 8
    Ceil                  = 9
    Fract                 = 10
    Radians               = 11
    Degrees               = 12
    Sin                   = 13
    Cos                   = 14
    Tan                   = 15
    Asin                  = 16
    Acos                  = 17
    Atan                  = 18
    Sinh                  = 19
    Cosh                  = 20
    Tanh                  = 21
    Asinh                 = 22
    Acosh                 = 23
    Atanh                 = 24
    Atan2                 = 25
    Pow                   = 26
    Exp                   = 27
    Log                   = 28
    Exp2                  = 29
    Log2                  = 30
    Sqrt                  = 31
    InverseSqrt           = 32
    Determinant           = 33
    MatrixInverse         = 34
    Modf                  = 35
    ModfStruct            = 36
    FMin                  = 37
    UMin                  = 38
    SMin                  = 39
    FMax                  = 40
    UMax                  = 41
    SMax                  = 42
    FClamp                = 43
    UClamp                = 44
    SClamp                = 45
    FMix                  = 46
    IMix                  = 47
    Step                  = 48
    SmoothStep            = 49
    Fma                   = 50
    Frexp                 = 51
    FrexpStruct           = 52
    Ldexp                 = 53
    PackSnorm4x8          = 54
    PackUnorm4x8          = 55
    PackSnorm2x16         = 56
    PackUnorm2x16         = 57
    PackHalf2x16          = 58
    PackDouble2x32        = 59
    UnpackSnorm2x16       = 60
    UnpackUnorm2x16       = 61
    UnpackHalf2x16        = 62
    UnpackSnorm4x8        = 63
    UnpackUnorm4x8        = 64
    UnpackDouble2x32      = 65
    Length                = 66
    Distance              = 67
    Cross                 = 68
    Normalize             = 69
    FaceForward           = 70
    Reflect               = 71
    Refract               = 72
    FindILsb              = 73
    FindSMsb              = 74
    FindUMsb              = 75
    InterpolateAtCentroid = 76
    InterpolateAtSample   = 77
    InterpolateAtOffset   = 78
    NMin                  = 79
    NMax                  = 80
    NClamp                = 81
}

// Returns the name of the value `value` of an enumeration of opcodes, or its number when it is not known.
private func opcodeName(info: *const Swag.TypeInfoEnum, value: u32)->String
{
    for ref caseInfo in info.values where caseInfo.value
    {
        var caseValue: u32
        #[Swag.Trusted("The value of an enumeration of opcodes is a constant of its 'u32' type")]
        {
            caseValue = deref cast(*const u32, caseInfo.value)
        }

        if caseValue == value
        {
            return String.from(unwrap caseInfo.name)
        }
    }

    var text = String.from("Op#")
    text += Format.toString("%", value)
    return text
}

// Returns the name of a SPIR-V opcode for diagnostics, or its number when it is not known.
func spvOpName(op: u32)->String => opcodeName(assume cast(*const Swag.TypeInfoEnum, #typeof(SpvOp)), op)

// Returns the name of a GLSL.std.450 instruction for diagnostics, or its number when it is not known.
func glslOpName(op: u32)->String => opcodeName(assume cast(*const Swag.TypeInfoEnum, #typeof(GlslOp)), op)

// Returns the name of a built-in variable for diagnostics, or its number when it is not known.
func builtInName(kind: u32)->String => opcodeName(assume cast(*const Swag.TypeInfoEnum, #typeof(SpvBuiltIn)), kind)

// Returns the number of channels that a storage image of the SPIR-V image format `format` keeps,
// four when the format is unknown.
func imageChannels(format: u32)->u32
{
    // The numbers of the SPIR-V `Image Format` enumeration, from `R32f`, `Rg32f` and `R11fG11fB10f`.
    switch format
    {
    case 3, 9, 14, 15, 19, 20, 24, 28, 29, 33, 38, 39, 40, 41: return 1
    case 6, 7, 12, 13, 17, 18, 25, 26, 27, 35, 36, 37:         return 2
    case 8:                                                    return 3
    default:                                                   return 4
    }
}
