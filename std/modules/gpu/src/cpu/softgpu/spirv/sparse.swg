#global namespace SoftGpu.Spirv
#global #[Swag.StrictSafety]

using Swag, Core

// Image instructions that also tell whether the texels they read are in memory (`OpImageSparse*`).
//
// A texture of SoftGpu is always resident. Each of these instructions is the ordinary one, whose result comes
// after a residency code, and `OpImageSparseTexelsResident` answers yes to every code they give.

// The residency code of texels that are all in memory. SPIR-V leaves its value to the implementation.
const ResidentCode = 1_u32

// Returns the instruction that reads the same texels without a residency code, or `Nop`.
func residentOp(opcode: SpvOp)->SpvOp
{
    switch opcode
    {
    case SpvOp.ImageSparseSampleImplicitLod:     return .ImageSampleImplicitLod
    case SpvOp.ImageSparseSampleExplicitLod:     return .ImageSampleExplicitLod
    case SpvOp.ImageSparseSampleDrefImplicitLod: return .ImageSampleDrefImplicitLod
    case SpvOp.ImageSparseSampleDrefExplicitLod: return .ImageSampleDrefExplicitLod
    case SpvOp.ImageSparseFetch:                 return .ImageFetch
    case SpvOp.ImageSparseGather:                return .ImageGather
    case SpvOp.ImageSparseDrefGather:            return .ImageDrefGather
    case SpvOp.ImageSparseRead:                  return .ImageRead
    default: return .Nop
    }
}

impl Decoder
{
    // Emits an `OpImageSparse*` instruction and returns the coordinate slots shared by its quad, if any.
    mtd emitSparse(at, len: u32, opcode: SpvOp)->SlotRange fail
        where ends any Module.code
        where ends any Module.sites
        where ends any Module.template
    {
        let result = .typeOf(.ids[.word(at, 2)].type)
        let image  = .typeOf(.ids[.word(at, 3)].type).kind
        if result.kind != .Struct or result.count != 2 or (image != .Image and image != .SampledImage)
        {
            fail rejection(Format.toString("invalid SPIR-V: % does not read an image into a structure of a residency code and a texel",
                                           spvOpName(cast(u32, opcode))))
        }

        // The texel follows the code in the result.
        let shared = try .emitImage(at, len, residentOp(opcode))
        let record = cast(u32, .mod.code.count) - ImgLen
        .mod.code[record + ImgDst]      += 1
        .mod.code[record + ImgDstWords] -= 1

        let code = .alloc(1)
        .mod.template[code] = ResidentCode
        .emitCopy(.operand(at, 2), code, 1)
        return shared
    }

    // Emits `OpImageSparseTexelsResident`.
    mtd emitTexelsResident(at: u32)
        where ends any Module.code
        where ends any Module.sites
        where ends any Module.template
    {
        let absent = .alloc(1)
        .emitIns(.INe, [.operand(at, 2), .operand(at, 3), absent, 1])
    }
}
