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

impl Decoder
{
    // Emits the operations of one image instruction.
    mtd emitImage(at, len: u32, opcode: SpvOp) fail
    {
        var rec: [ImgLen] u32
        for i in ImgLen
        {
            rec[i] = NoValue
        }

        rec[ImgSpvOp] = cast(u32, opcode)
        var hasResult = true
        var operand   = 0_u32
        var imageId   = .word(at, 3)
        switch opcode
        {
        case SpvOp.ImageSampleImplicitLod, SpvOp.ImageSampleExplicitLod:
            rec[ImgCoord]      = .slotOf(.word(at, 4))
            rec[ImgCoordWords] = .wordsOfValue(.word(at, 4))
            operand            = 5

        case SpvOp.ImageSampleProjImplicitLod, SpvOp.ImageSampleProjExplicitLod:
            rec[ImgCoord]      = .slotOf(.word(at, 4))
            rec[ImgCoordWords] = .wordsOfValue(.word(at, 4))
            operand            = 5

        case SpvOp.ImageSampleDrefImplicitLod, SpvOp.ImageSampleDrefExplicitLod,
             SpvOp.ImageSampleProjDrefImplicitLod,
             SpvOp.ImageSampleProjDrefExplicitLod, SpvOp.ImageDrefGather:
            rec[ImgCoord]      = .slotOf(.word(at, 4))
            rec[ImgCoordWords] = .wordsOfValue(.word(at, 4))
            rec[ImgDref]       = .slotOf(.word(at, 5))
            operand            = 6

        case SpvOp.ImageGather:
            rec[ImgCoord]      = .slotOf(.word(at, 4))
            rec[ImgCoordWords] = .wordsOfValue(.word(at, 4))
            rec[ImgComponent]  = .slotOf(.word(at, 5))
            operand            = 6

        case SpvOp.ImageFetch, SpvOp.ImageRead:
            rec[ImgCoord]      = .slotOf(.word(at, 4))
            rec[ImgCoordWords] = .wordsOfValue(.word(at, 4))
            operand            = 5

        case SpvOp.ImageWrite:
            hasResult          = false
            imageId            = .word(at, 1)
            rec[ImgCoord]      = .slotOf(.word(at, 2))
            rec[ImgCoordWords] = .wordsOfValue(.word(at, 2))
            rec[ImgTexel]      = .slotOf(.word(at, 3))
            rec[ImgDstWords]   = .wordsOfValue(.word(at, 3))
            operand            = 4

        case SpvOp.ImageQuerySizeLod:
            rec[ImgLod] = .slotOf(.word(at, 4))

        case SpvOp.ImageQuerySize, SpvOp.ImageQueryLevels, SpvOp.ImageQuerySamples:
            break

        case SpvOp.ImageQueryLod:
            rec[ImgCoord]      = .slotOf(.word(at, 4))
            rec[ImgCoordWords] = .wordsOfValue(.word(at, 4))

        default:
            try .unsupportedOp(cast(u32, opcode))
        }

        if hasResult
        {
            rec[ImgDst]      = .slotOf(.word(at, 2))
            rec[ImgDstWords] = .wordsOfValue(.word(at, 2))
        }

        rec[ImgImage]     = .slotOf(imageId)
        rec[ImgImageType] = .ids[imageId].type
        rec[ImgMask]      = 0
        if operand != 0 and operand < len
        {
            let mask = .word(at, operand)
            rec[ImgMask] = mask
            if (mask & 0x20) != 0 and opcode != SpvOp.ImageGather and opcode != SpvOp.ImageDrefGather
            {
                fail reject("the image operand ConstOffsets belongs to a gather")
            }

            var next = operand + 1
            if (mask & 0x1) != 0
            {
                rec[ImgBias] = .slotOf(.word(at, next))
                next         += 1
            }

            if (mask & 0x2) != 0
            {
                rec[ImgLod] = .slotOf(.word(at, next))
                next        += 1
            }

            if (mask & 0x4) != 0
            {
                rec[ImgGradX] = .slotOf(.word(at, next))
                rec[ImgGradY] = .slotOf(.word(at, next + 1))
                next += 2
            }

            if (mask & 0x8) != 0
            {
                rec[ImgConstOffset] = .slotOf(.word(at, next))
                rec[ImgOffsetWords] = .wordsOfValue(.word(at, next))
                next += 1
            }

            if (mask & 0x10) != 0
            {
                rec[ImgOffset]      = .slotOf(.word(at, next))
                rec[ImgOffsetWords] = .wordsOfValue(.word(at, next))
                next += 1
            }

            if (mask & 0x20) != 0
            {
                rec[ImgConstOffset] = .slotOf(.word(at, next))
                rec[ImgOffsetWords] = .wordsOfValue(.word(at, next))
                next += 1
            }

            if (mask & 0x40) != 0
            {
                rec[ImgSample] = .slotOf(.word(at, next))
                next += 1
            }

            if (mask & 0x80) != 0
            {
                rec[ImgMinLod] = .slotOf(.word(at, next))
                next += 1
            }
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

        .op(.Img)
        for i in 1 until ImgLen
        {
            .emit(rec[i])
        }
    }
}
