#global #[Swag.StrictSafety]
#global namespace SoftGpu.Spirv

using Swag, Core

// Decodes the image instructions, which imageops.swg executes.

// Offset of each word of an image instruction.
const ImgLen         = 22
const ImgSpvOp       = 1
const ImgDst         = 2
const ImgDstWords    = 3
const ImgImage       = 4
const ImgCoord       = 5
const ImgCoordWords  = 6
const ImgDref        = 7
const ImgComponent   = 8
const ImgMask        = 9
const ImgBias        = 10
const ImgLod         = 11
const ImgGradX       = 12
const ImgGradY       = 13
const ImgOffset      = 14
const ImgOffsetWords = 15
const ImgSample      = 16
const ImgImageType   = 17
const ImgSync        = 18
const ImgTexel       = 19
const ImgConstOffset = 20
const ImgMinLod      = 21

// Record words of the image operands, from the lowest bit of their mask.
const ImageOperands: [?] u32 = [ImgBias, ImgLod, ImgGradX, ImgConstOffset, ImgOffset, ImgConstOffset, ImgSample, ImgMinLod]

impl Decoder
{
    // Emits the operations of one image instruction.
    mtd emitImage(at, len: u32, opcode: SpvOp) fail
        where ends .sharedSlots
        where ends any Module.code
        where ends any Module.sites
    {
        var rec: [ImgLen] u32
        for i in ImgLen
        {
            rec[i] = NoValue
        }

        // Word of the image, of its coordinate and of the mask of the image operands, zero without them.
        var image   = 3_u32
        var coord   = 4_u32
        var operand = 5_u32
        switch opcode
        {
        case SpvOp.ImageSampleImplicitLod, SpvOp.ImageSampleExplicitLod,
             SpvOp.ImageSampleProjImplicitLod, SpvOp.ImageSampleProjExplicitLod,
             SpvOp.ImageFetch, SpvOp.ImageRead:
            break

        case SpvOp.ImageSampleDrefImplicitLod, SpvOp.ImageSampleDrefExplicitLod,
             SpvOp.ImageSampleProjDrefImplicitLod,
             SpvOp.ImageSampleProjDrefExplicitLod, SpvOp.ImageDrefGather:
            rec[ImgDref] = .operand(at, 5)
            operand      = 6

        case SpvOp.ImageGather:
            rec[ImgComponent] = .operand(at, 5)
            operand = 6

        case SpvOp.ImageWrite:
            image         = 1
            coord         = 2
            operand       = 4
            rec[ImgTexel] = .operand(at, 3)

        case SpvOp.ImageQueryLod:
            operand = 0

        case SpvOp.ImageQuerySizeLod:
            rec[ImgLod] = .operand(at, 4)
            coord       = 0
            operand     = 0

        case SpvOp.ImageQuerySize, SpvOp.ImageQueryLevels, SpvOp.ImageQuerySamples:
            coord   = 0
            operand = 0

        default:
            try .unsupportedOp(opcode)
        }

        rec[ImgSpvOp] = cast(u32, opcode)
        if opcode != SpvOp.ImageWrite
        {
            rec[ImgDst] = .operand(at, 2)
        }

        // The words of the texel, which a write reads and any other instruction gives.
        rec[ImgDstWords]  = .operandWords(at, opcode == SpvOp.ImageWrite ? 3 : 2)
        rec[ImgImage]     = .operand(at, image)
        rec[ImgImageType] = .ids[.word(at, image)].type
        if coord != 0
        {
            rec[ImgCoord]      = .operand(at, coord)
            rec[ImgCoordWords] = .operandWords(at, coord)
        }

        let mask = operand != 0 and operand < len ? .word(at, operand) : 0
        rec[ImgMask] = mask
        if (mask & 0x20) != 0 and opcode != SpvOp.ImageGather and opcode != SpvOp.ImageDrefGather
        {
            fail reject("invalid SPIR-V: the image operand ConstOffsets on an instruction that is not a gather")
        }

        var next = operand + 1
        for word, bit in ImageOperands where (mask & (1_u32 << cast(u32, bit))) != 0
        {
            rec[word] = .operand(at, next)
            switch word
            {
            case ImgGradX:
                next += 1
                rec[ImgGradY] = .operand(at, next)

            case ImgOffset, ImgConstOffset:
                rec[ImgOffsetWords] = .operandWords(at, next)

            default:
                break
            }

            next += 1
        }

        let implicit = opcode == SpvOp.ImageSampleImplicitLod or
                       opcode == SpvOp.ImageSampleDrefImplicitLod or
                       opcode == SpvOp.ImageSampleProjImplicitLod or
                       opcode == SpvOp.ImageSampleProjDrefImplicitLod or
                       opcode == SpvOp.ImageQueryLod
        rec[ImgSync] = implicit ? 1 : 0
        if implicit
        {
            .shareValue(rec[ImgCoord], rec[ImgCoordWords])
        }

        .emitIns(.Img, rec[1 until ImgLen])
    }
}
