#global public
#global namespace Vulkan.Shader

using Core

// The kind of resource one descriptor binding holds.
enum ResourceKind: u32
{
    Sampler                   // A sampler alone.
    CombinedImageSampler      // A sampled image and its sampler in one descriptor.
    SampledImage              // An image read through a separate sampler.
    StorageImage              // An image read and written without sampling.
    UniformTexelBuffer        // A formatted buffer read through a sampler.
    StorageTexelBuffer        // A formatted buffer read and written.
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
        set:       u32              // Descriptor set index.
        binding:   u32              // Binding index inside the set.
        kind:      ResourceKind     // Kind of resource bound.
        count:     u32              // Array size: 1 for one resource, 0 for a runtime-sized array.
        stages:    StageFlags       // Stages that declare the binding.
        name:      String           // Variable name, or the block name of an unnamed block; empty when stripped.
        dimension: ImageDimension = .None     // Dimension of an image resource; `None` for other resources.
    }
}

// Dimension of the image a descriptor reads, as SPIR-V declares it.
//
// Backends bind a default image of the matching view type to a binding nothing else fills.
enum ImageDimension: u32
{
    None            // The resource is not an image.
    Image1D         // One-dimensional image.
    Image2D         // Two-dimensional image.
    Image3D         // Three-dimensional image.
    Cube            // Cube of six square faces.
    Rect            // Rectangle image, addressed by texel coordinates.
    Buffer          // Texel buffer.
    SubpassData     // Input attachment.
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

// One input or output variable of a stage, placed at a location.
struct InterfaceVariable
{
    public
    {
        name:     String     // Variable name; empty when stripped.
        location: u32        // First location the variable occupies.
    }

    internal typeLayout: Array!{u32}
}

// The resource interface of one SPIR-V shader: its stage, descriptor bindings, push constants and
// the locations of its inputs and outputs.
//
// [[Gpu.Vulkan.Shader.Reflection.parse]] reads the SPIR-V words directly. Bindings are sorted by set, then
// by binding, and interface variables by location; built-in variables, such as `gl_Position`, are
// not listed. A pipeline combines the reflections of its stages with [[Gpu.Vulkan.Shader.Layout.merge]].
struct Reflection
{
    public readonly
    {
        stage:         Stage                         // Stage of the first entry point.
        entryPoint:    String                        // Name of the first entry point.
        bindings:      Array!{Binding}               // Descriptor bindings, sorted by set and binding.
        pushConstants: PushConstantRange             // Push-constant range; its size is zero when there is none.
        workgroupSize: [3] u32                       // Local workgroup size of a compute, task or mesh shader.
        inputs:        Array!{InterfaceVariable}     // Input variables with a location, sorted by location.
        outputs:       Array!{InterfaceVariable}     // Output variables with a location, sorted by location.
    }

    internal pushLayout: Array!{u32}    // The structural layout recorded for live reload.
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
internal namespace Spv
{
    const OpName                = 5_u32
    const OpMemberName          = 6_u32
    const OpEntryPoint          = 15_u32
    const OpExecutionMode       = 16_u32
    const OpTypeVoid            = 19_u32
    const OpTypeBool            = 20_u32
    const OpTypeInt             = 21_u32
    const OpTypeFloat           = 22_u32
    const OpTypeVector          = 23_u32
    const OpTypeMatrix          = 24_u32
    const OpTypeImage           = 25_u32
    const OpTypeSampler         = 26_u32
    const OpTypeSampledImage    = 27_u32
    const OpTypeArray           = 28_u32
    const OpTypeRuntimeArray    = 29_u32
    const OpTypeStruct          = 30_u32
    const OpTypePointer         = 32_u32
    const OpConstant            = 43_u32
    const OpSpecConstant        = 50_u32
    const OpVariable            = 59_u32
    const OpDecorate            = 71_u32
    const OpMemberDecorate      = 72_u32
    const OpTypeAccelerationKhr = 5341_u32
    const OpTypeForwardPointer  = 39_u32

    const ExecutionModeLocalSize   = 17_u32
    const ExecutionModeLocalSizeId = 38_u32

    const DecorationBlock         = 2_u32
    const DecorationBufferBlock   = 3_u32
    const DecorationRowMajor      = 4_u32
    const DecorationArrayStride   = 6_u32
    const DecorationMatrixStride  = 7_u32
    const DecorationBinding       = 33_u32
    const DecorationDescriptorSet = 34_u32
    const DecorationOffset        = 35_u32
    const DecorationLocation      = 30_u32

    const StorageUniformConstant = 0_u32
    const StorageInput           = 1_u32
    const StorageUniform         = 2_u32
    const StorageOutput          = 3_u32
    const StoragePushConstant    = 9_u32
    const StorageStorageBuffer   = 12_u32

    const DimBuffer      = 5_u32
    const DimSubpassData = 6_u32
}

// What the parser records about one SPIR-V id.
internal struct IdInfo
{
    opcode:      u32     // Opcode of the instruction that defines the id; zero when unseen.
    operand:     u32     // Word index of the first operand after the result id.
    nameAt:      u32     // Word index of the OpName literal; zero without a name.
    set:         u32 = Swag.U32.Max
    binding:     u32 = Swag.U32.Max
    location:    u32 = Swag.U32.Max
    setAt:       u32     // Word index of the literal of each decoration, zero without it.
    bindingAt:   u32
    locationAt:  u32
    arrayStride: u32
    isBlock:     bool
    isBuffer:    bool
}

// A decoration on one member of a structure.
internal struct MemberInfo
{
    structId:     u32
    member:       u32
    offset:       u32
    matrixStride: u32
    rowMajor:     bool
}

// Indexes the ids, names and decorations of a SPIR-V module, for the reflection and the remap.
internal struct SpirvParser
{
    words:        [..] const u32
    ids:          Array!{IdInfo}
    members:      Array!{MemberInfo}
    variables:    Array!{u32}     // Ids of every module variable, in declaration order.
    entryId:      u32             // Function of the first entry point; zero without one.
    entryModel:   u32             // Execution model of the first entry point.
    entryNameAt:  u32             // Word index of the name of the first entry point.
    localSize:    [3] u32         // Workgroup size of the first entry point, as literals or constant ids.
    localSizeIds: bool            // Whether `localSize` holds constant ids.
}

impl Reflection
{
    // Reads the resource interface of a SPIR-V module.
    //
    // Fails when the words are not a valid SPIR-V module or declare no entry point. Only the first
    // entry point is described; resources are those of the whole module.
    func parse(words: [..] const u32)->Reflection fail => try parseModule(words, withReloadLayout: false)

    // Includes push-constant and vertex input layouts for a reload compatibility check.
    internal func parseForReload(words: [..] const u32)->Reflection fail => try parseModule(words, withReloadLayout: true)

    private func parseModule(words: [..] const u32, withReloadLayout: bool)->Reflection fail
    {
        var parser = SpirvParser{words: words}
        try parser.scan()
        if parser.entryId == 0
        {
            fail Errors.InvalidFormatError{"the SPIR-V module declares no entry point"}
        }

        var result: #returntype
        result.stage      = try stageOf(parser.entryModel)
        result.entryPoint = parser.literal(parser.entryNameAt)
        for axis in 3
        {
            result.workgroupSize[axis] = parser.localSizeIds ? parser.constant(parser.localSize[axis]) : parser.localSize[axis]
        }

        // Describe the descriptors, the push-constant block and the stage interface among the module
        // variables.
        let stages = result.stage.toFlags()
        for id in parser.variables
        {
            let variable = parser.ids[id]
            let storage  = words[variable.operand]
            let pointee  = parser.pointeeOf(id)
            if storage == Spv.StoragePushConstant
            {
                let range = try parser.blockRange(pointee)
                result.pushConstants = {range.offset, range.size, stages}
                if withReloadLayout
                {
                    try parser.appendTypeLayout(pointee, ref result.pushLayout)
                }

                continue
            }

            if storage == Spv.StorageInput or storage == Spv.StorageOutput
            {
                if variable.location != Swag.U32.Max
                {
                    var located = InterfaceVariable{parser.literal(variable.nameAt), variable.location}
                    let input = storage == Spv.StorageInput
                    if withReloadLayout and (result.stage == .Vertex or (input and result.stage == .Fragment))
                    {
                        try parser.appendTypeLayout(pointee, ref located.typeLayout)
                    }

                    if input
                    {
                        result.inputs.add(#move located)
                    }
                    else
                    {
                        result.outputs.add(#move located)
                    }
                }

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

            result.bindings.add({variable.set, variable.binding, try parser.kindOf(storage, resource), count, stages, #move name, parser.dimensionOf(resource)})
        }

        result.bindings.sort(func(a, b: Binding)->s32 => compareSlots(a, b))
        result.inputs.sort(func(a, b: InterfaceVariable)->s32 => compareLocations(a, b))
        result.outputs.sort(func(a, b: InterfaceVariable)->s32 => compareLocations(a, b))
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

// Orders interface variables by location.
internal func compareLocations(a, b: InterfaceVariable)->s32
{
    if a.location != b.location
    {
        return a.location < b.location ? -1 : 1
    }

    return 0
}

internal impl SpirvParser
{
    // Indexes every instruction of the module.
    //
    // Fails when the words are not a SPIR-V module or an instruction runs past their end.
    mtd scan() fail
        where ends .ids
        where ends .members
        where ends .variables
    {
        let words = .words
        if words.count < 5 or words[0] != SpirvMagic
        {
            fail Errors.InvalidFormatError{"the data is not a SPIR-V module"}
        }

        .ids.resize(words[3])
        var cursor = 5_u64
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
            case Spv.OpEntryPoint where .entryId == 0:
                .entryModel  = words[cursor + 1]
                .entryId     = words[cursor + 2]
                .entryNameAt = cast(u32, cursor + 3)

            case Spv.OpExecutionMode where words[cursor + 1] == .entryId and words[cursor + 2] == Spv.ExecutionModeLocalSize:
                for axis in 3_u32
                {
                    .localSize[axis] = words[cursor + 3 + axis]
                }

            case Spv.OpExecutionMode where words[cursor + 1] == .entryId and words[cursor + 2] == Spv.ExecutionModeLocalSizeId:
                for axis in 3_u32
                {
                    .localSize[axis] = words[cursor + 3 + axis]
                }

                .localSizeIds = true

            case Spv.OpName:
                .idOf(words[cursor + 1]).nameAt = cast(u32, cursor + 2)

            case Spv.OpDecorate:
                .decorate(cast(u32, cursor))

            case Spv.OpMemberDecorate:
                .decorateMember(cast(u32, cursor))

            case Spv.OpTypeVoid, Spv.OpTypeBool, Spv.OpTypeInt, Spv.OpTypeFloat,
                 Spv.OpTypeVector, Spv.OpTypeMatrix, Spv.OpTypeImage, Spv.OpTypeSampler,
                 Spv.OpTypeSampledImage, Spv.OpTypeArray, Spv.OpTypeRuntimeArray,
                 Spv.OpTypeStruct, Spv.OpTypePointer, Spv.OpTypeAccelerationKhr:
                with let info = .idOf(words[cursor + 1])
                {
                    .opcode  = opcode
                    .operand = cast(u32, cursor + 2)
                }

            case Spv.OpConstant, Spv.OpSpecConstant, Spv.OpVariable:
                with let info = .idOf(words[cursor + 2])
                {
                    .opcode  = opcode
                    .operand = cast(u32, cursor + 3)
                }

                if opcode == Spv.OpVariable
                {
                    .variables.add(words[cursor + 2])
                }
            }

            cursor += count
        }
    }

    // Returns the type a variable points to.
    mtd const pointeeOf(variable: u32)->u32
    {
        let pointer = .ids[.words[.ids[variable].operand - 2]]
        return .words[pointer.operand + 1]
    }

    // Returns the name a remap matches a resource variable by: the block name of a uniform or storage
    // block, the variable name of anything else.
    mtd const resourceName(variable: u32)->String
    {
        var resource = .pointeeOf(variable)
        let opcode   = .ids[resource].opcode
        if opcode == Spv.OpTypeArray or opcode == Spv.OpTypeRuntimeArray
        {
            resource = .words[.ids[resource].operand]
        }

        let type = .ids[resource]
        if type.opcode == Spv.OpTypeStruct and (type.isBlock or type.isBuffer)
        {
            return .literal(type.nameAt)
        }

        return .literal(.ids[variable].nameAt)
    }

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

        let bytes  = cast([*] const u8, .words.buffer + at)
        let limit  = (.words.count - at) * 4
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
        case Spv.DecorationDescriptorSet:
            info.set   = .words[at + 3]
            info.setAt = at + 3

        case Spv.DecorationBinding:
            info.binding   = .words[at + 3]
            info.bindingAt = at + 3

        case Spv.DecorationLocation:
            info.location   = .words[at + 3]
            info.locationAt = at + 3

        case Spv.DecorationBlock:
            info.isBlock = true

        case Spv.DecorationBufferBlock:
            info.isBuffer = true

        case Spv.DecorationArrayStride:
            info.arrayStride = .words[at + 3]
        }
    }

    mtd decorateMember(at: u32)
        where ends .members
    {
        let decoration = .words[at + 3]
        if decoration != Spv.DecorationOffset and decoration != Spv.DecorationMatrixStride and decoration != Spv.DecorationRowMajor
        {
            return
        }

        let member = .memberOf(.words[at + 1], .words[at + 2])
        switch decoration
        {
        case Spv.DecorationOffset:
            member.offset = .words[at + 4]
        case Spv.DecorationMatrixStride:
            member.matrixStride = .words[at + 4]
        case Spv.DecorationRowMajor:
            member.rowMajor = true
        }
    }

    mtd memberOf(structId, member: u32)->*MemberInfo
        where ends .members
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
            case Spv.OpTypeSampler:
                return .Sampler

            case Spv.OpTypeSampledImage:
                return .CombinedImageSampler

            case Spv.OpTypeAccelerationKhr:
                return .AccelerationStructure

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

    // Returns the dimension of an image or sampled image type, `None` for any other type.
    mtd const dimensionOf(typeId: u32)->ImageDimension
    {
        var info = .ids[typeId]
        if info.opcode == Spv.OpTypeSampledImage
        {
            info = .ids[.words[info.operand]]
        }

        if info.opcode != Spv.OpTypeImage
        {
            return .None
        }

        switch .words[info.operand + 1]
        {
        case 0:                  return .Image1D
        case 1:                  return .Image2D
        case 2:                  return .Image3D
        case 3:                  return .Cube
        case 4:                  return .Rect
        case Spv.DimBuffer:      return .Buffer
        case Spv.DimSubpassData: return .SubpassData
        default:                 return .None
        }
    }

    // Returns the first byte and the extent of a push-constant block.
    mtd const blockRange(structId: u32)->PushConstantRange fail
    {
        let info = .ids[structId]
        if info.opcode != Spv.OpTypeStruct
        {
            fail Errors.InvalidFormatError{"a SPIR-V push-constant block is not a structure"}
        }

        let first = .memberLayout(structId, 0).offset
        return {first, try .sizeOf(structId) - first}
    }

    mtd const memberLayout(structId, member: u32)->MemberInfo
    {
        for info in .members where info.structId == structId and info.member == member
        {
            return deref info
        }

        return {}
    }

    // Records a type's layout independently of the ids allocated by the compiler.
    private mtd const appendTypeLayout(typeId: u32, layout: *Array!{u32}) fail
        where ends layout
    {
        let type = .ids[typeId]
        let at   = type.operand
        layout.add(type.opcode)
        switch type.opcode
        {
        case Spv.OpTypeBool:
            return

        case Spv.OpTypeInt:
            layout.add([.words[at], .words[at + 1]])

        case Spv.OpTypeFloat, Spv.OpTypePointer:
            layout.add(.words[at])

        case Spv.OpTypeVector, Spv.OpTypeMatrix:
            layout.add(.words[at + 1])
            try .appendTypeLayout(.words[at], layout)

        case Spv.OpTypeArray:
            let element = .words[at]
            let stride  = type.arrayStride ? type.arrayStride : try .sizeOf(element)
            layout.add([.constant(.words[at + 1]), stride])
            try .appendTypeLayout(element, layout)

        case Spv.OpTypeStruct:
            let count = (.words[at - 2] >> 16) - 2
            layout.add(count)
            for member in count
            {
                let field = .memberLayout(typeId, member)
                layout.add([field.offset, field.matrixStride, cast(u32, field.rowMajor)])
                try .appendTypeLayout(.words[at + member], layout)
            }

        default:
            fail Errors.UnsupportedFormatError{"a SPIR-V push-constant member has an unsupported type"}
        }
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
            var extent         = 0_u32
            for member in instructionEnd - info.operand
            {
                let memberType = .words[info.operand + member]
                let field      = .memberLayout(typeId, member)
                let memberSize = field.matrixStride ? .words[.ids[memberType].operand + 1] * field.matrixStride : try .sizeOf(memberType)
                extent = Swag.max(extent, field.offset + memberSize)
            }

            return extent
        }

        fail Errors.UnsupportedFormatError{"a SPIR-V push-constant member has an unsupported type"}
    }
}
