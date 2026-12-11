#global public

using Core

// The kind of resource one descriptor binding holds.
enum ResourceKind: u32
{
    Sampler                   // A sampler alone.
    CombinedImageSampler      // A sampled image and its sampler, as a GLSL `sampler2D`.
    SampledImage              // An image read through a separate sampler, as a GLSL `texture2D`.
    StorageImage              // An image read and written without sampling, as a GLSL `image2D`.
    UniformTexelBuffer        // A formatted buffer read through a sampler, as a GLSL `samplerBuffer`.
    StorageTexelBuffer        // A formatted buffer read and written, as a GLSL `imageBuffer`.
    UniformBuffer             // A uniform block.
    StorageBuffer             // A shader storage block.
    InputAttachment           // A render pass attachment read at the same pixel.
    AccelerationStructure     // A ray-tracing acceleration structure.
}

// One descriptor binding a shader declares.
struct Binding
{
    public
    {
        set:     u32              // Descriptor set index.
        binding: u32              // Binding index inside the set.
        kind:    ResourceKind     // Kind of resource bound.
        count:   u32              // Array size: 1 for one resource, 0 for a runtime-sized array.
        stages:  StageFlags       // Stages that declare the binding.
        name:    String           // Variable name, or the block name of an unnamed block; empty when stripped.
    }
}

// The push-constant range a shader or a pipeline reads.
struct PushConstantRange
{
    public
    {
        offset: u32            // First byte read, in bytes.
        size:   u32            // Bytes read from `offset`; zero when no push constant is declared.
        stages: StageFlags     // Stages that read the range.
    }
}

// The resource interface of one SPIR-V shader: its stage, descriptor bindings and push constants.
//
// [[Shader.Reflection.parse]] reads the SPIR-V words directly. Bindings are sorted by set, then
// by binding. A pipeline combines the reflections of its stages with [[Shader.Layout.merge]].
struct Reflection
{
    public readonly
    {
        stage:         Stage                 // Stage of the first entry point.
        entryPoint:    String                // Name of the first entry point.
        bindings:      Array!{Binding}       // Descriptor bindings, sorted by set and binding.
        pushConstants: PushConstantRange     // Push-constant range; its size is zero when there is none.
        workgroupSize: [3] u32               // Local workgroup size of a compute, task or mesh shader.
    }
}

// The SPIR-V magic number, the first word of every module.
const SpirvMagic = 0x07230203_u32

// Returns the SPIR-V words held by `bytes`, in the host byte order.
//
// Fails when the size is not a multiple of four bytes or the magic number is missing. A module
// stored in the opposite byte order is swapped.
func wordsFromBytes(bytes: [..] const u8)->Array!{u32} fail
{
    if bytes.count < 20 or bytes.count % 4 != 0
    {
        fail Errors.InvalidFormatError{"a SPIR-V module holds a whole number of words and a header"}
    }

    var result: #returntype
    result.resize(bytes.count / 4)
    Swag.memcpy(result.storage(), bytes.buffer, bytes.count)
    if result[0] == Swag.byteSwap(SpirvMagic)
    {
        for ref word in result
        {
            deref word = Swag.byteSwap(deref word)
        }
    }

    if result[0] != SpirvMagic
    {
        fail Errors.InvalidFormatError{"the data is not a SPIR-V module"}
    }

    return result
}

// SPIR-V opcodes, storage classes, decorations and dimensions read by the reflection.
private namespace Spv
{
    const OpName                 = 5_u32
    const OpMemberName           = 6_u32
    const OpEntryPoint           = 15_u32
    const OpExecutionMode        = 16_u32
    const OpTypeVoid             = 19_u32
    const OpTypeBool             = 20_u32
    const OpTypeInt              = 21_u32
    const OpTypeFloat            = 22_u32
    const OpTypeVector           = 23_u32
    const OpTypeMatrix           = 24_u32
    const OpTypeImage            = 25_u32
    const OpTypeSampler          = 26_u32
    const OpTypeSampledImage     = 27_u32
    const OpTypeArray            = 28_u32
    const OpTypeRuntimeArray     = 29_u32
    const OpTypeStruct           = 30_u32
    const OpTypePointer          = 32_u32
    const OpConstant             = 43_u32
    const OpSpecConstant         = 50_u32
    const OpVariable             = 59_u32
    const OpDecorate             = 71_u32
    const OpMemberDecorate       = 72_u32
    const OpTypeAccelerationKhr  = 5341_u32
    const OpTypeForwardPointer   = 39_u32

    const ExecutionModeLocalSize   = 17_u32
    const ExecutionModeLocalSizeId = 38_u32

    const DecorationBlock         = 2_u32
    const DecorationBufferBlock   = 3_u32
    const DecorationArrayStride   = 6_u32
    const DecorationMatrixStride  = 7_u32
    const DecorationBinding       = 33_u32
    const DecorationDescriptorSet = 34_u32
    const DecorationOffset        = 35_u32

    const StorageUniformConstant = 0_u32
    const StorageUniform         = 2_u32
    const StoragePushConstant    = 9_u32
    const StorageStorageBuffer   = 12_u32

    const DimBuffer      = 5_u32
    const DimSubpassData = 6_u32
}

// What the parser records about one SPIR-V id.
private struct IdInfo
{
    opcode:      u32              // Opcode of the instruction that defines the id; zero when unseen.
    operand:     u32              // Word index of the first operand after the result id.
    nameAt:      u32              // Word index of the OpName literal; zero without a name.
    set:         u32 = Swag.U32.Max
    binding:     u32 = Swag.U32.Max
    arrayStride: u32
    isBlock:     bool
    isBuffer:    bool
}

// A decoration on one member of a structure.
private struct MemberInfo
{
    structId:     u32
    member:       u32
    offset:       u32 = Swag.U32.Max
    matrixStride: u32
}

private struct SpirvParser
{
    words:   [..] const u32
    ids:     Array!{IdInfo}
    members: Array!{MemberInfo}
}

impl Reflection
{
    // Reads the resource interface of a SPIR-V module.
    //
    // Fails when the words are not a valid SPIR-V module or declare no entry point. Only the first
    // entry point is described; resources are those of the whole module.
    func parse(words: [..] const u32)->Reflection fail
    {
        if words.count < 5 or words[0] != SpirvMagic
        {
            fail Errors.InvalidFormatError{"the data is not a SPIR-V module"}
        }

        var parser = SpirvParser{words: words}
        parser.ids.resize(words[3])

        var result:     #returntype
        var entryId     = 0_u32
        var variables:  Array!{u32}
        var cursor      = 5_u64
        while cursor < words.count
        {
            let count  = cast(u64, words[cursor] >> 16)
            let opcode = words[cursor] & 0xFFFF
            if count == 0 or cursor + count > words.count
            {
                fail Errors.InvalidFormatError{"a SPIR-V instruction runs past the end of the module"}
            }

            switch opcode
            {
            case Spv.OpEntryPoint where entryId == 0:
                result.stage      = try stageOf(words[cursor + 1])
                entryId           = words[cursor + 2]
                result.entryPoint = parser.literal(cast(u32, cursor + 3))
            case Spv.OpExecutionMode where words[cursor + 1] == entryId and words[cursor + 2] == Spv.ExecutionModeLocalSize:
                for axis in 3
                {
                    result.workgroupSize[axis] = words[cursor + 3 + axis]
                }
            case Spv.OpExecutionMode where words[cursor + 1] == entryId and words[cursor + 2] == Spv.ExecutionModeLocalSizeId:
                for axis in 3
                {
                    result.workgroupSize[axis] = parser.constant(words[cursor + 3 + axis])
                }
            case Spv.OpName:
                parser.idOf(words[cursor + 1]).nameAt = cast(u32, cursor + 2)
            case Spv.OpDecorate:
                parser.decorate(cast(u32, cursor))
            case Spv.OpMemberDecorate:
                parser.decorateMember(cast(u32, cursor))
            case Spv.OpTypeVoid, Spv.OpTypeBool, Spv.OpTypeInt, Spv.OpTypeFloat, Spv.OpTypeVector, Spv.OpTypeMatrix,
                 Spv.OpTypeImage, Spv.OpTypeSampler, Spv.OpTypeSampledImage, Spv.OpTypeArray, Spv.OpTypeRuntimeArray,
                 Spv.OpTypeStruct, Spv.OpTypePointer, Spv.OpTypeAccelerationKhr:
                with let info = parser.idOf(words[cursor + 1])
                {
                    .opcode  = opcode
                    .operand = cast(u32, cursor + 2)
                }
            case Spv.OpConstant, Spv.OpSpecConstant, Spv.OpVariable:
                with let info = parser.idOf(words[cursor + 2])
                {
                    .opcode  = opcode
                    .operand = cast(u32, cursor + 3)
                }

                if opcode == Spv.OpVariable
                {
                    variables.add(words[cursor + 2])
                }
            }

            cursor += count
        }

        if entryId == 0
        {
            fail Errors.InvalidFormatError{"the SPIR-V module declares no entry point"}
        }

        // Describe the descriptors and the push-constant block among the module variables.
        let stages = result.stage.toFlags()
        for id in variables
        {
            let variable = parser.ids[id]
            let storage  = words[variable.operand]
            let pointer  = parser.ids[words[variable.operand - 2]]
            let pointee  = words[pointer.operand + 1]
            if storage == Spv.StoragePushConstant
            {
                let range = try parser.blockRange(pointee)
                result.pushConstants = {range.offset, range.size, stages}
                continue
            }

            if variable.set == Swag.U32.Max or variable.binding == Swag.U32.Max
            {
                continue
            }

            var count    = 1_u32
            var resource = pointee
            if parser.ids[resource].opcode == Spv.OpTypeArray
            {
                count    = parser.constant(words[parser.ids[resource].operand + 1])
                resource = words[parser.ids[resource].operand]
            }
            else if parser.ids[resource].opcode == Spv.OpTypeRuntimeArray
            {
                count    = 0
                resource = words[parser.ids[resource].operand]
            }

            var name = parser.literal(variable.nameAt)
            if name.isEmpty()
            {
                name = parser.literal(parser.ids[resource].nameAt)
            }

            result.bindings.add({variable.set, variable.binding, try parser.kindOf(storage, resource), count, stages, #move name})
        }

        result.bindings.sort(func(a, b: Binding)->s32 => compareSlots(a, b))
        return result
    }

    private func stageOf(model: u32)->Stage fail
    {
        switch model
        {
        case 0:    return .Vertex
        case 1:    return .TessellationControl
        case 2:    return .TessellationEvaluation
        case 3:    return .Geometry
        case 4:    return .Fragment
        case 5:    return .Compute
        case 5364: return .Task
        case 5365: return .Mesh
        default:   fail Errors.UnsupportedFormatError{"the SPIR-V entry point uses an unsupported execution model"}
        }
    }
}

// Orders bindings by set, then by binding.
internal func compareSlots(a, b: Binding)->s32
{
    if a.set != b.set
    {
        return a.set < b.set ? -1 : 1
    }

    if a.binding != b.binding
    {
        return a.binding < b.binding ? -1 : 1
    }

    return 0
}

private impl SpirvParser
{
    mtd idOf(id: u32)->*IdInfo
    {
        Swag.assert(id < .ids.count)
        return ref .ids[id]
    }

    // Returns the zero-terminated literal string that starts at word `at`, or an empty string.
    mtd const literal(at: u32)->String
    {
        if at == 0
        {
            return ""
        }

        let bytes = cast([*] const u8, .words.buffer + at)
        let limit = (.words.count - at) * 4
        var length = 0_u64
        while length < limit and bytes[length] != 0
        {
            length += 1
        }

        return cast(string, Swag.makeSlice(bytes, length))
    }

    // Returns the value of a 32-bit integer constant, or zero when `id` is not a constant.
    mtd const constant(id: u32)->u32
    {
        let info = .ids[id]
        return info.opcode == Spv.OpConstant or info.opcode == Spv.OpSpecConstant ? .words[info.operand] : 0
    }

    mtd decorate(at: u32)
    {
        let info = .idOf(.words[at + 1])
        switch .words[at + 2]
        {
        case Spv.DecorationDescriptorSet: info.set = .words[at + 3]
        case Spv.DecorationBinding:       info.binding = .words[at + 3]
        case Spv.DecorationBlock:         info.isBlock = true
        case Spv.DecorationBufferBlock:   info.isBuffer = true
        case Spv.DecorationArrayStride:   info.arrayStride = .words[at + 3]
        }
    }

    mtd decorateMember(at: u32)
    {
        let decoration = .words[at + 3]
        if decoration != Spv.DecorationOffset and decoration != Spv.DecorationMatrixStride
        {
            return
        }

        let member = .memberOf(.words[at + 1], .words[at + 2])
        if decoration == Spv.DecorationOffset
        {
            member.offset = .words[at + 4]
        }
        else
        {
            member.matrixStride = .words[at + 4]
        }
    }

    mtd memberOf(structId, member: u32)->*MemberInfo
    {
        for ref info in .members where info.structId == structId and info.member == member
        {
            return info
        }

        .members.add({structId: structId, member: member})
        return .members.backPtr()
    }

    // Returns the resource kind of a descriptor variable from its storage class and type.
    mtd const kindOf(storage: u32, typeId: u32)->ResourceKind fail
    {
        let info = .ids[typeId]
        switch storage
        {
        case Spv.StorageStorageBuffer:
            return .StorageBuffer
        case Spv.StorageUniform:
            return info.isBuffer ? .StorageBuffer : .UniformBuffer
        case Spv.StorageUniformConstant:
            switch info.opcode
            {
            case Spv.OpTypeSampler:         return .Sampler
            case Spv.OpTypeSampledImage:    return .CombinedImageSampler
            case Spv.OpTypeAccelerationKhr: return .AccelerationStructure
            case Spv.OpTypeImage:
                let dim     = .words[info.operand + 1]
                let sampled = .words[info.operand + 5]
                if dim == Spv.DimBuffer
                {
                    return sampled == 2 ? .StorageTexelBuffer : .UniformTexelBuffer
                }

                if dim == Spv.DimSubpassData
                {
                    return .InputAttachment
                }

                return sampled == 2 ? .StorageImage : .SampledImage
            }
        }

        fail Errors.UnsupportedFormatError{"a SPIR-V descriptor has an unsupported type"}
    }

    // Returns the first byte and the extent of a push-constant block.
    mtd const blockRange(structId: u32)->PushConstantRange fail
    {
        let info = .ids[structId]
        if info.opcode != Spv.OpTypeStruct
        {
            fail Errors.InvalidFormatError{"a SPIR-V push-constant block is not a structure"}
        }

        let first = .memberOffset(structId, 0)
        return {first, try .sizeOf(structId) - first}
    }

    mtd const memberOffset(structId, member: u32)->u32
    {
        for info in .members where info.structId == structId and info.member == member and info.offset != Swag.U32.Max
        {
            return info.offset
        }

        return 0
    }

    // Returns the size in bytes of a type laid out with explicit offsets and strides.
    mtd const sizeOf(typeId: u32)->u32 fail
    {
        let info = .ids[typeId]
        switch info.opcode
        {
        case Spv.OpTypeBool:
            return 4
        case Spv.OpTypeInt, Spv.OpTypeFloat:
            return .words[info.operand] / 8
        case Spv.OpTypeVector:
            return .words[info.operand + 1] * (try .sizeOf(.words[info.operand]))
        case Spv.OpTypeMatrix:
            return .words[info.operand + 1] * (try .sizeOf(.words[info.operand]))
        case Spv.OpTypePointer:
            return 8
        case Spv.OpTypeArray:
            let length = .constant(.words[info.operand + 1])
            let stride = info.arrayStride ? info.arrayStride : try .sizeOf(.words[info.operand])
            return length * stride
        case Spv.OpTypeStruct:
            let instructionEnd = (.words[info.operand - 2] >> 16) + info.operand - 2
            var extent = 0_u32
            for member in instructionEnd - info.operand
            {
                let memberType = .words[info.operand + member]
                var memberSize = try .sizeOf(memberType)
                for decoration in .members where decoration.structId == typeId and decoration.member == member and decoration.matrixStride
                {
                    memberSize = .words[.ids[memberType].operand + 1] * decoration.matrixStride
                }

                extent = Swag.max(extent, .memberOffset(typeId, member) + memberSize)
            }

            return extent
        }

        fail Errors.UnsupportedFormatError{"a SPIR-V push-constant member has an unsupported type"}
    }
}
