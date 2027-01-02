#global #[Swag.StrictSafety]
#global internal

// Opcodes of the instructions that the backend writes, from the SPIR-V specification.
enum SpvOp: u16
{
    Undef                      = 1
    Name                       = 5
    MemberName                 = 6
    Extension                  = 10
    ExtInstImport              = 11
    ExtInst                    = 12
    MemoryModel                = 14
    EntryPoint                 = 15
    ExecutionMode              = 16
    Capability                 = 17
    TypeVoid                   = 19
    TypeBool                   = 20
    TypeInt                    = 21
    TypeFloat                  = 22
    TypeVector                 = 23
    TypeImage                  = 25
    TypeSampler                = 26
    TypeSampledImage           = 27
    TypeArray                  = 28
    TypeRuntimeArray           = 29
    TypeStruct                 = 30
    TypePointer                = 32
    TypeFunction               = 33
    ConstantTrue               = 41
    ConstantFalse              = 42
    Constant                   = 43
    ConstantComposite          = 44
    ConstantNull               = 46
    SpecConstant               = 50
    SpecConstantComposite      = 51
    Function                   = 54
    FunctionEnd                = 56
    Variable                   = 59
    Load                       = 61
    Store                      = 62
    AccessChain                = 65
    ArrayLength                = 68
    Decorate                   = 71
    MemberDecorate             = 72
    VectorExtractDynamic       = 77
    VectorShuffle              = 79
    CompositeConstruct         = 80
    CompositeExtract           = 81
    CompositeInsert            = 82
    SampledImage               = 86
    ImageSampleImplicitLod     = 87
    ImageSampleExplicitLod     = 88
    ImageSampleDrefExplicitLod = 90
    ImageFetch                 = 95
    ImageGather                = 96
    ImageRead                  = 98
    ImageWrite                 = 99
    ImageQuerySizeLod          = 103
    ImageQuerySize             = 104
    ImageQueryLevels           = 106
    ImageQuerySamples          = 107
    ConvertFToU                = 109
    ConvertFToS                = 110
    ConvertSToF                = 111
    ConvertUToF                = 112
    UConvert                   = 113
    SConvert                   = 114
    FConvert                   = 115
    Bitcast                    = 124
    SNegate                    = 126
    FNegate                    = 127
    IAdd                       = 128
    FAdd                       = 129
    ISub                       = 130
    FSub                       = 131
    IMul                       = 132
    FMul                       = 133
    UDiv                       = 134
    SDiv                       = 135
    FDiv                       = 136
    UMod                       = 137
    SRem                       = 138
    VectorTimesScalar          = 142
    Dot                        = 148
    Any                        = 154
    All                        = 155
    LogicalEqual               = 164
    LogicalNotEqual            = 165
    LogicalOr                  = 166
    LogicalAnd                 = 167
    LogicalNot                 = 168
    Select                     = 169
    IEqual                     = 170
    INotEqual                  = 171
    ULessThan                  = 176
    SLessThan                  = 177
    ULessThanEqual             = 178
    SLessThanEqual             = 179
    FOrdEqual                  = 180
    FUnordNotEqual             = 183
    FOrdLessThan               = 184
    FOrdLessThanEqual          = 188
    ShiftRightLogical          = 194
    ShiftRightArithmetic       = 195
    ShiftLeftLogical           = 196
    BitwiseOr                  = 197
    BitwiseXor                 = 198
    BitwiseAnd                 = 199
    Not                        = 200
    BitReverse                 = 204
    BitCount                   = 205
    DPdx                       = 207
    DPdy                       = 208
    Fwidth                     = 209
    ControlBarrier             = 224
    MemoryBarrier              = 225
    AtomicExchange             = 229
    AtomicCompareExchange      = 230
    AtomicIAdd                 = 234
    AtomicSMin                 = 236
    AtomicUMin                 = 237
    AtomicSMax                 = 238
    AtomicUMax                 = 239
    AtomicAnd                  = 240
    AtomicOr                   = 241
    AtomicXor                  = 242
    Phi                        = 245
    LoopMerge                  = 246
    SelectionMerge             = 247
    Label                      = 248
    Branch                     = 249
    BranchConditional          = 250
    Return                     = 253
    Unreachable                = 255
    TerminateInvocation        = 4416
    ConvertToScene             = 4447     // `OpConvertUToAccelerationStructureKHR`
    TypeRay                    = 4472     // `OpTypeRayQueryKHR`, then the other instructions of the same family
    RayInitialize              = 4473
    RayTerminate               = 4474
    RayGenerateIntersection    = 4475
    RayConfirmIntersection     = 4476
    RayProceed                 = 4477
    RayHitType                 = 4479
    TypeScene                  = 5341     // `OpTypeAccelerationStructureKHR`
    EmitMeshTasks              = 5294
    SetMeshOutputs             = 5295
    DemoteToHelper             = 5380
    RayHitDistance             = 6018
    RayHitCustomIndex          = 6019
    RayHitInstance             = 6020
    RayHitTableOffset          = 6021
    RayHitGeometry             = 6022
    RayHitPrimitive            = 6023
    RayHitWeights              = 6024
    RayHitFrontFace            = 6025
    RayHitObjectDirection      = 6027
    RayHitObjectOrigin         = 6028
}

// Instructions of the set `GLSL.std.450`.
enum SpvExt: u32
{
    None
    RoundEven       = 2
    Trunc           = 3
    FAbs            = 4
    SAbs            = 5
    FSign           = 6
    Floor           = 8
    Ceil            = 9
    Sin             = 13
    Cos             = 14
    Tan             = 15
    Asin            = 16
    Acos            = 17
    Atan            = 18
    Sinh            = 19
    Cosh            = 20
    Tanh            = 21
    Atan2           = 25
    Pow             = 26
    Exp             = 27
    Log             = 28
    Exp2            = 29
    Log2            = 30
    Sqrt            = 31
    FMin            = 37
    UMin            = 38
    SMin            = 39
    FMax            = 40
    UMax            = 41
    SMax            = 42
    Fma             = 50
    PackSnorm4x8    = 54
    PackUnorm4x8    = 55
    PackSnorm2x16   = 56
    PackUnorm2x16   = 57
    PackHalf2x16    = 58
    UnpackSnorm2x16 = 60
    UnpackUnorm2x16 = 61
    UnpackHalf2x16  = 62
    UnpackSnorm4x8  = 63
    UnpackUnorm4x8  = 64
    Length          = 66
    Cross           = 68
    Normalize       = 69
    FindILsb        = 73
    FindUMsb        = 75
}

// Memories that a pointer leads to.
enum SpvStorage: u32
{
    UniformConstant = 0
    Input           = 1
    Output          = 3
    Workgroup       = 4
    Private         = 6
    Function        = 7
    PushConstant    = 9
    StorageBuffer   = 12
    TaskPayload     = 5402
}

// Capabilities that a module declares.
enum SpvCapability: u32
{
    Shader                               = 1
    Geometry                             = 2
    Int64                                = 11
    Int64Atomics                         = 12
    SampleRateShading                    = 35
    StorageImageExtendedFormats          = 49
    ImageQuery                           = 50
    DenormPreserve                       = 4464
    SignedZeroInfNanPreserve             = 4466
    RoundingModeRTE                      = 4467
    RayQuery                             = 4472
    MeshShading                          = 5283
    ShaderNonUniform                     = 5301
    RuntimeDescriptorArray               = 5302
    SampledImageArrayNonUniformIndexing  = 5307
    StorageBufferArrayNonUniformIndexing = 5308
    StorageImageArrayNonUniformIndexing  = 5309
    DemoteToHelperInvocation             = 5379
}

// Decorations of an id or of a member.
enum SpvDecoration: u32
{
    SpecId        = 1
    Block         = 2
    ArrayStride   = 6
    BuiltIn       = 11
    NoPerspective = 13
    Flat          = 14
    Sample        = 17
    Invariant     = 18
    Coherent      = 23
    NonWritable   = 24
    NonReadable   = 25
    Location      = 30
    Binding       = 33
    DescriptorSet = 34
    Offset        = 35
    NoContraction = 42
    PerPrimitive  = 5271
    NonUniform    = 5300
}

// Variables that the device fills.
enum SpvBuiltIn: u32
{
    Position             = 0
    PointSize            = 1
    PrimitiveId          = 7
    FragCoord            = 15
    FrontFacing          = 17
    FragDepth            = 22
    NumWorkgroups        = 24
    WorkgroupId          = 26
    LocalInvocationId    = 27
    GlobalInvocationId   = 28
    LocalInvocationIndex = 29
    VertexIndex          = 42
    InstanceIndex        = 43
    TriangleIndices      = 5296
}

// What starts an entry point.
enum SpvModel: u32
{
    Vertex    = 0
    Fragment  = 4
    GLCompute = 5
    Task      = 5364
    Mesh      = 5365
}

// Ways to run an entry point.
enum SpvMode: u32
{
    OriginUpperLeft    = 7
    EarlyFragmentTests = 9
    DepthReplacing     = 12
    LocalSize          = 17
    OutputVertices     = 26
    DenormPreserve     = 4459
    SignedZeroInfNanPreserve = 4461
    RoundingModeRTE    = 4462
    OutputPrimitives   = 5270
    OutputTriangles    = 5298
}

const SpvMagic          = 0x0723_0203_u32
const SpvVersion        = 0x0001_0600_u32
const SpvDeviceScope    = 1_u32
const SpvWorkgroupScope = 2_u32
const SpvBiasOperand    = 1_u32      // Says that what is added to the mip level follows
const SpvLodOperand     = 2_u32      // Says that the mip level follows
const SpvGradOperand    = 4_u32      // Says that the changes of the coordinates follow
const SpvSampleOperand  = 64_u32     // Says that the number of a sample follows

// Memory semantics of a barrier: what it does, and the memories that it orders.
const SpvAcquireRelease  = 0x008_u32
const SpvBufferMemory    = 0x040_u32
const SpvWorkgroupMemory = 0x100_u32
const SpvImageMemory     = 0x800_u32
