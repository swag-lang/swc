#global internal
#global namespace Vulkan.Shader.Glsl

using Core, Math

// Writes a module as SPIR-V words.
//
// Each [[Ref]] takes the next id at its first use, and a type, a constant or a variable is defined
// at that moment. So the words hold only what the entry point reaches, in an order that depends on
// nothing but the code. The sections of a module fill apart and are joined at the end.
struct Writer
{
    late module: *ShaderModule
    late unit:   *Unit

    // The id of each [[Ref]], or zero. The four kinds follow each other: the locals of the current
    // function, the types, the constants, the globals.
    ids:    Array!{u32}
    bases:  [4] u32
    nextId: u32
    named:  bool     // Debug names are written.

    hasNarrow:   bool     // A type of 8 or 16 bits is written.
    hasCoherent: bool     // A variable or a member is coherent or volatile.

    aliases:      Array!{TypeId}     // The type written for each type, when it is not always itself.
    interfaces:   Array!{u32}        // Ids of the variables, for the entry point.
    functions:    Array!{u32}        // Functions to write, by place in the module.
    capabilities: Array!{u32}
    extensions:   Array!{string}
    imports:      WordBuffer
    debug:        WordBuffer
    decorations:  WordBuffer
    definitions:  WordBuffer
    code:         WordBuffer
    opcodes:      [MaxOpcode / 64] u64     // One bit by opcode that the code holds.
    operands:     Array!{u32}
}

// The decoration of a member qualifier.
private struct FlagDecoration
{
    flag: MemberFlags
    kind: SpvDecoration
}

private struct StageModel
{
    model:      SpvExecutionModel
    capability: SpvCapability
}

// More than the greatest opcode.
private const MaxOpcode = 8192

private const TypeBase     = cast(u32, RefType >> 29)
private const ConstantBase = cast(u32, RefConstant >> 29)
private const GlobalBase   = cast(u32, RefGlobal >> 29)

impl Writer
{
    // Replaces `words` by the SPIR-V of the module of `unit`.
    mtd write(unit: *Unit, words: *Array!{u32}) fail
    {
        let module = unit.module
        .unit        = unit
        .module      = module
        .named       = unit.source.dialect == .Implicit or unit.source.compileOptions.debugInfo
        .nextId      = 1
        .hasNarrow   = false
        .hasCoherent = false
        .interfaces.clear()
        .capabilities.clear()
        .extensions.clear()
        .imports.words.clear()
        .debug.words.clear()
        .decorations.words.clear()
        .definitions.words.clear()
        .code.words.clear()
        Memory.clear(ref .opcodes[0], #sizeof(#typeof(.opcodes)))

        .prepareTypes()
        .collectFunctions()
        .numberKinds()

        for capability in module.capabilities
        {
            .need(cast(u32, capability))
        }

        for function in .functions
        {
            for capability in module.functions[function].capabilities
            {
                .need(cast(u32, capability))
            }
        }

        // Without optimization the interface keeps the variables that no code reads, as declared.
        for function in .functions
        {
            .writeFunction(ref module.functions[function])
        }

        .needOpcodes()
        if unit.source.compileOptions.optimization == .None
        {
            for variable, index in module.globals where variable.kind == .Variable
            {
                if variable.storage != .Private and variable.builtIn == Unassigned
                {
                    discard .idOf(RefGlobal | cast(u32, index))
                }
            }

            for constant in module.names where module.constants.get(constant.id).kind == .Specialization
            {
                discard .idOf(constant.id)
            }
        }

        if unit.source.compileOptions.debugInfo
        {
            discard .idOf(module.sourceFile)
        }

        .writeModes()
        .writeGlobalDecorations()
        if .hasNarrow
        {
            .needNarrowArithmetic()
        }

        // That model has the accesses say what is coherent, which the bodies do not do.
        if .hasCoherent and .capabilities.contains(cast(u32, SpvCapability.VulkanMemoryModel))
        {
            fail shaderError(unit.source, 1, "coherent variables are not supported with the Vulkan memory model")
        }

        .assemble(words)
    }

    // Interns what definitions need, before the ids are laid out: lengths of arrays, and the
    // written type of those that differ in GLSL only.
    private mtd prepareTypes()
    {
        let types = ref .module.types
        let count = types.types.count
        .aliases.clear()

        for index in count
        {
            let type = ref types.types[index]
            if type.kind == .Array and type.lengthRef == NoRef
            {
                discard .module.constants.u32Constant(type.length)
            }
        }

        // A shadow sampler is a sampler, and so are the pointers to it.
        if not .unit.stream.uses(cast(u32, Word.T_samplerShadow))
        {
            return
        }

        for index in count
        {
            let id      = RefType | cast(u32, index)
            var type    = types.types[index]
            var written = id
            switch type.kind
            {
            case .Sampler:
                written = types.sampler()

            case .Pointer, .Array, .RuntimeArray:
                type.element = .aliases[refIndex(type.element)]
                written      = types.add(type)

            case .Function:
                var parameters: Array!{TypeId}
                for place in type.length
                {
                    parameters.add(.aliases[refIndex(types.parameter(id, place))])
                }

                written = types.function(.aliases[refIndex(type.element)], parameters.toSlice())

            default:
                break
            }

            .aliases.add(written)
        }
    }

    // Lists the functions to write, in the order of the module.
    private mtd collectFunctions()
    {
        .module.markReachable()
        .functions.clear()
        for index in .module.functionCount where .module.functions[index].reachable
        {
            .functions.add(index)
        }
    }

    // Lays out `ids`, with room for the locals of the largest function.
    private mtd numberKinds()
    {
        let module = .module
        var locals = 0_u32
        for function in .functions
        {
            locals = Math.max(locals, module.functions[function].idCount)
        }

        .bases[0]            = 0
        .bases[TypeBase]     = locals
        .bases[ConstantBase] = .bases[TypeBase] + cast(u32, module.types.types.count)
        .bases[GlobalBase]   = .bases[ConstantBase] + cast(u32, module.constants.constants.count)
        .ids.resize(.bases[GlobalBase] + module.globals.count)
        Memory.clear(.ids.storage(), .ids.count * #sizeof(u32))
    }

    // Returns the id of `target`, and defines a type, a constant or a global at its first use.
    #[Swag.Inline]
    private mtd idOf(target: Ref)->u32
    {
        let id = .ids[.bases[(target >> 29) & 3] + refIndex(target)]
        return id ? id : .define(target)
    }

    private mtd define(target: Ref)->u32
    {
        switch target & RefKindMask
        {
        case RefType:     .defineType(target)
        case RefConstant: .defineConstant(target)
        case RefGlobal:   .defineGlobal(target)
        default:          return .setId(target)
        }

        return .ids[.bases[(target >> 29) & 3] + refIndex(target)]
    }

    // Gives `target` the next id.
    private mtd setId(target: Ref)->u32
    {
        let id = .nextId
        .ids[.bases[(target >> 29) & 3] + refIndex(target)] = id
        .nextId += 1
        return id
    }

    // Declares a capability and the extension it comes from.
    private mtd need(capability: u32)
    {
        if .capabilities.contains(capability)
        {
            return
        }

        .capabilities.add(capability)
        if capability >= cast(u32, SpvCapability.GroupNonUniformVote) and capability <= cast(u32, SpvCapability.GroupNonUniformQuad)
        {
            .need(.GroupNonUniform)
        }

        let name = capabilityExtension(cast(SpvCapability, capability))
        if name != "" and not .extensions.contains(name)
        {
            .extensions.add(name)
        }
    }

    private mtd need(capability: SpvCapability) { .need(cast(u32, capability)); }

    // Names.
    private mtd nameId(id: u32, name: NameId)
    {
        if .named
        {
            .addText(ref .debug, .Name, [id], .unit.stream.names.text(name))
        }
    }

    // Appends an instruction whose operands end with a string.
    private mtd addText(buffer: *WordBuffer, op: SpvOp, head: [..] const u32, text: string)
    {
        let textWords = cast(u32, text.count) / 4 + 1
        let at        = buffer.begin(op, 1 + head.count + textWords)
        at[head.count + textWords - 1] = 0
        Memory.copy(at, head.buffer, head.count * #sizeof(u32))
        if text.count
        {
            Memory.copy(at + head.count, text.buffer, text.count)
        }
    }

    // Decorations.
    private mtd decorate(id: u32, kind: SpvDecoration) { .decorations.add(.Decorate, id, cast(u32, kind)); }

    private mtd decorate(id: u32, kind: SpvDecoration, operand: u32)
    {
        .decorations.add(.Decorate, id, cast(u32, kind), operand)
    }

    private mtd decorateStated(id: u32, kind: SpvDecoration, operand: u32)
    {
        if operand != Unassigned
        {
            .decorate(id, kind, operand)
        }
    }

    // Decorates a variable, or member `member` of a struct, with its qualifiers.
    private mtd decorateFlags(id, member: u32, flags: MemberFlags)
    {
        const Pairs: [?] FlagDecoration = [
            {.Coherent,      .Coherent},
            {.Volatile,      .Volatile},
            {.Restrict,      .Restrict},
            {.ReadOnly,      .NonWritable},
            {.WriteOnly,     .NonReadable},
            {.Flat,          .Flat},
            {.NoPerspective, .NoPerspective},
            {.Centroid,      .Centroid},
            {.Sample,        .Sample},
            {.Invariant,     .Invariant},
            {.PerPrimitive,  .PerPrimitiveEXT},
            {.Patch,         .Patch}]
        .hasCoherent = .hasCoherent or flags & (MemberFlags.Coherent | .Volatile) != 0
        for pair in Pairs where flags & pair.flag != 0
        {
            if member == Swag.U32.Max
            {
                .decorate(id, pair.kind)
            }
            else
            {
                .decorations.add(.MemberDecorate, id, member, cast(u32, pair.kind))
            }
        }

        if flags & .Sample
        {
            .need(.SampleRateShading)
        }

        if flags & .PerPrimitive
        {
            .need(.MeshShadingEXT)
        }
    }

    // Types.
    private mtd defineType(target: TypeId)
    {
        if .aliases.count and .aliases[refIndex(target)] != target
        {
            let id = .idOf(.aliases[refIndex(target)])
            .ids[.bases[TypeBase] + refIndex(target)] = id
            return
        }

        let type   = deref .module.types.get(target)
        let buffer = ref .definitions
        switch type.kind
        {
        case .Void:
            buffer.add(.TypeVoid, .setId(target))

        case .Scalar:
            .defineScalar(target, type.scalar)

        case .Vector:
            let element = .idOf(type.element)
            buffer.add(.TypeVector, .setId(target), element, type.rows)

        case .Matrix:
            let element = .idOf(type.element)
            buffer.add(.TypeMatrix, .setId(target), element, type.columns)

        case .Array:
            let element = .idOf(type.element)
            let length  = .idOf(type.lengthRef != NoRef ? type.lengthRef : .module.constants.u32Constant(type.length))
            let id      = .setId(target)
            buffer.add(.TypeArray, id, element, length)
            if type.stride
            {
                .decorate(id, .ArrayStride, type.stride)
            }

        case .RuntimeArray:
            let element = .idOf(type.element)
            let id      = .setId(target)
            buffer.add(.TypeRuntimeArray, id, element)
            if type.stride
            {
                .decorate(id, .ArrayStride, type.stride)
            }

        case .Struct:
            .defineStruct(target, type)

        case .Pointer:
            let element = .idOf(type.element)
            buffer.add(.TypePointer, .setId(target), cast(u32, type.storage), element)

        case .Function:
            let first = .operands.count
            .operands.add(.idOf(type.element))
            for index in type.length
            {
                .operands.add(.idOf(.module.types.parameter(target, index)))
            }

            buffer.addList(.TypeFunction, [.setId(target)], .operandsFrom(first))
            .operands.resize(first)

        case .Image:
            .defineImage(target, type)

        case .Sampler:
            buffer.add(.TypeSampler, .setId(target))

        case .SampledImage:
            let image = .idOf(type.element)
            buffer.add(.TypeSampledImage, .setId(target), image)

        case .AccelerationStructure:
            .need(.RayQueryKHR)
            buffer.add(.TypeAccelerationStructureKHR, .setId(target))

        case .RayQuery:
            .need(.RayQueryKHR)
            buffer.add(.TypeRayQueryKHR, .setId(target))
        }
    }

    private mtd operandsFrom(first: u64)->[..] const u32
    {
        return Swag.makeSlice(.operands.storage() + first, .operands.count - first)
    }

    private mtd defineScalar(target: TypeId, scalar: Scalar)
    {
        let id = .setId(target)
        switch scalar
        {
        case .Void:
            break

        case .Bool:
            .definitions.add(.TypeBool, id)

        case .Float:
            .definitions.add(.TypeFloat, id, 32)

        case .Float16:
            .definitions.add(.TypeFloat, id, 16)

        case .Double:
            .need(.Float64)
            .definitions.add(.TypeFloat, id, 64)

        case .Int, .Int8, .Int16, .Int64:
            .definitions.add(.TypeInt, id, scalarBits(scalar), 1)

        case .UInt, .UInt8, .UInt16, .UInt64:
            .definitions.add(.TypeInt, id, scalarBits(scalar), 0)
        }

        if scalar == .Int64 or scalar == .UInt64
        {
            .need(.Int64)
        }

        if scalarBits(scalar) == 8 or scalarBits(scalar) == 16
        {
            .hasNarrow = true
        }
    }

    private mtd defineStruct(target: TypeId, type: Type)
    {
        let first = .operands.count
        for index in type.length
        {
            .operands.add(.idOf(.module.types.member(target, index).type))
        }

        let id = .setId(target)
        .definitions.addList(.TypeStruct, [id], .operandsFrom(first))
        .operands.resize(first)
        .nameId(id, type.name)
        if type.isBlock
        {
            .decorate(id, .Block)
        }

        for index in type.length
        {
            let member = .module.types.member(target, index)
            if .named
            {
                .addText(ref .debug, .MemberName, [id, index], .unit.stream.names.text(member.name))
            }

            func add(buffer: *WordBuffer, id, index: u32, kind: SpvDecoration, operand: u32)
            {
                if operand != Unassigned
                {
                    buffer.add(.MemberDecorate, id, index, cast(u32, kind), operand)
                }
            }

            .decorateFlags(id, index, member.flags)
            let decorations = ref .decorations
            add(decorations, id, index, .BuiltIn, member.builtIn)
            if type.isBlock
            {
                add(decorations, id, index, .Location, member.location)
                add(decorations, id, index, .Component, member.component)
            }

            if type.rules != .None
            {
                add(decorations, id, index, .Offset, member.offset)
                if member.matrixStride
                {
                    let order = member.flags & .RowMajor ? SpvDecoration.RowMajor : SpvDecoration.ColMajor
                    add(decorations, id, index, .MatrixStride, member.matrixStride)
                    decorations.add(.MemberDecorate, id, index, cast(u32, order))
                }
            }
        }
    }

    private mtd defineImage(target: TypeId, type: Type)
    {
        let shape     = type.image
        let isStorage = shape.sampled == 2
        let texel     = .idOf(TypeTable.scalarType(type.scalar))
        switch shape.dim
        {
        case .D1:
            .need(isStorage ? SpvCapability.Image1D : SpvCapability.Sampled1D)

        case .Buffer:
            .need(isStorage ? SpvCapability.ImageBuffer : SpvCapability.SampledBuffer)

        case .Rect:
            .need(isStorage ? SpvCapability.ImageRect : SpvCapability.SampledRect)

        case .SubpassData:
            .need(.InputAttachment)

        case .Cube:
            if shape.arrayed
            {
                .need(isStorage ? SpvCapability.ImageCubeArray : SpvCapability.SampledCubeArray)
            }

        case .D2:
            if isStorage and shape.multisampled
            {
                .need(.StorageImageMultisample)
                if shape.arrayed
                {
                    .need(.ImageMSArray)
                }
            }

        default:
            break
        }

        if isStorage and shape.dim != .SubpassData and isExtendedFormat(shape.format)
        {
            .need(.StorageImageExtendedFormats)
        }

        if type.scalar == .Int64 or type.scalar == .UInt64
        {
            .need(.Int64ImageEXT)
        }

        .definitions.addList(.TypeImage, [.setId(target), texel], [
            cast(u32, shape.dim),
            shape.shadow ? 1 : 0,
            shape.arrayed ? 1 : 0,
            shape.multisampled ? 1 : 0,
            shape.sampled,
            cast(u32, shape.format)])
    }

    // Constants.
    private mtd defineConstant(target: Ref)
    {
        let constant = deref .module.constants.get(target)
        let type     = .idOf(constant.type)
        let buffer   = ref .definitions
        switch constant.kind
        {
        case .Null:
            buffer.add(.ConstantNull, type, .setId(target))

        case .Undefined:
            buffer.add(.Undef, type, .setId(target))

        case .Scalar, .Specialization:
            let id     = .setId(target)
            let isSpec = constant.kind == .Specialization
            let scalar = .module.types.get(constant.type).scalar
            if scalar == .Bool
            {
                if constant.low
                {
                    buffer.add(isSpec ? SpvOp.SpecConstantTrue : SpvOp.ConstantTrue, type, id)
                }
                else
                {
                    buffer.add(isSpec ? SpvOp.SpecConstantFalse : SpvOp.ConstantFalse, type, id)
                }
            }
            else
            {
                let op = isSpec ? SpvOp.SpecConstant : SpvOp.Constant
                if scalarBits(scalar) == 64
                {
                    buffer.add(op, type, id, constant.low, constant.high)
                }
                else
                {
                    buffer.add(op, type, id, constant.low)
                }
            }

            if isSpec
            {
                .decorate(id, .SpecId, constant.specId)
            }

        case .Composite, .SpecComposite, .SpecOperation:
            let first = .operands.count
            if constant.kind == .SpecOperation
            {
                .addSpecOperands(target, constant)
            }
            else
            {
                for index in constant.count
                {
                    .operands.add(.idOf(.module.constants.part(target, index)))
                }
            }

            var op = SpvOp.ConstantComposite
            if constant.kind == .SpecComposite
            {
                op = .SpecConstantComposite
            }

            if constant.kind == .SpecOperation
            {
                op = .SpecConstantOp
            }

            buffer.addList(op, [type, .setId(target)], .operandsFrom(first))
            .operands.resize(first)
        }
    }

    // Stacks the opcode and the operands of an `OpSpecConstantOp`, of which some are literals.
    private mtd addSpecOperands(target: Ref, constant: Constant)
    {
        .operands.add(constant.opcode)
        let shape = spvShape(constant.opcode)
        for index in constant.count
        {
            let operand = .module.constants.part(target, index)
            let isId    = index < shape.count ? shape.ids & (1_u32 << index) != 0 : shape.tail == .Ids
            .operands.add(isId ? .idOf(operand) : operand)
        }
    }

    // Globals.
    private mtd defineGlobal(target: Ref)
    {
        let entry = deref .module.globalAt(target)
        switch entry.kind
        {
        case .Function:   .nameId(.setId(target), entry.name)
        case .ExtInstSet: .addText(ref .imports, .ExtInstImport, [.setId(target)], "GLSL.std.450")
        case .SourceFile: discard .setId(target)
        case .Variable:   .defineVariable(target, entry)
        }
    }

    private mtd defineVariable(target: Ref, variable: Global)
    {
        let type    = .idOf(variable.pointerType)
        let initial = variable.initializer != NoRef ? .idOf(variable.initializer) : 0
        let id      = .setId(target)
        .module.globalAt(target).used = true
        .interfaces.add(id)
        .nameId(id, variable.name)
        if initial
        {
            .definitions.add(.Variable, type, id, cast(u32, variable.storage), initial)
        }
        else
        {
            .definitions.add(.Variable, type, id, cast(u32, variable.storage))
        }

        .decorateFlags(id, Swag.U32.Max, variable.isBlock ? variable.flags & .Patch : variable.flags)
        .decorateStated(id, .BuiltIn, variable.builtIn)
        .decorateStated(id, .Location, variable.location)
        .decorateStated(id, .Component, variable.component)
        .decorateStated(id, .Index, variable.blendIndex)
        .decorateStated(id, .InputAttachmentIndex, variable.inputAttachment)
        let isResource = variable.storage == .UniformConstant or
                         variable.storage == .Uniform or
                         variable.storage == .StorageBuffer
        if isResource
        {
            .decorate(id, .DescriptorSet, variable.set == Unassigned ? 0 : variable.set)
            .decorateStated(id, .Binding, variable.binding)
            if .module.types.get(variable.type).kind == .RuntimeArray
            {
                .need(.RuntimeDescriptorArray)
            }
        }

        if variable.builtIn != Unassigned
        {
            let capability = builtInCapability(deref cast(*const SpvBuiltIn, ref variable.builtIn), .module.stage)
            if capability != NoCapability
            {
                .need(capability)
            }
        }

        .needNarrowStorage(variable)
        if variable.builtIn == cast(u32, SpvBuiltIn.FragDepth)
        {
            .writeDepthModes()
        }
    }

    // Declares the capability to hold 8 and 16-bit numbers in the storage of `variable`.
    private mtd needNarrowStorage(variable: Global)
    {
        if variable.storage == .Private or
           variable.storage == .UniformConstant or
           variable.storage == .Workgroup
        {
            return
        }

        let bits = .narrowBits(variable.type)
        if not bits
        {
            return
        }

        switch variable.storage
        {
        case .StorageBuffer:
            if bits & 8
            {
                .need(.StorageBuffer8BitAccess)
            }

            if bits & 16
            {
                .need(.StorageBuffer16BitAccess)
            }

        case .Uniform:
            if bits & 8
            {
                .need(.UniformAndStorageBuffer8BitAccess)
            }

            if bits & 16
            {
                .need(.UniformAndStorageBuffer16BitAccess)
            }

        case .PushConstant:
            if bits & 8
            {
                .need(.StoragePushConstant8)
            }

            if bits & 16
            {
                .need(.StoragePushConstant16)
            }

        case .Input, .Output:
            if bits & 16
            {
                .need(.StorageInputOutput16)
            }

        default:
            break
        }
    }

    // Declares the capability to compute with 8 and 16-bit numbers when the code does more than
    // move them between memory and 32-bit numbers.
    private mtd needNarrowArithmetic()
    {
        // The capability of each id that is a narrow type or a value of one.
        var narrow: Array!{u32}
        narrow.resize(.nextId)
        Memory.clear(narrow.storage(), narrow.count * #sizeof(u32))
        let definitions = .definitions.words.toSlice()
        var at = 0_u64
        while at < definitions.count
        {
            let words = definitions.buffer + at
            switch words[0] & 0xFFFF
            {
            case cast(u32, SpvOp.TypeFloat):
                if words[2] == 16
                {
                    narrow[words[1]] = cast(u32, SpvCapability.Float16)
                }

            case cast(u32, SpvOp.TypeInt):
                if words[2] == 8
                {
                    narrow[words[1]] = cast(u32, SpvCapability.Int8)
                }

                if words[2] == 16
                {
                    narrow[words[1]] = cast(u32, SpvCapability.Int16)
                }

            case cast(u32, SpvOp.TypeVector), cast(u32, SpvOp.TypeMatrix):
                narrow[words[1]] = narrow[words[2]]

            case cast(u32, SpvOp.Constant), cast(u32, SpvOp.ConstantComposite),
                 cast(u32, SpvOp.SpecConstant), cast(u32, SpvOp.SpecConstantComposite),
                 cast(u32, SpvOp.SpecConstantOp):
                if narrow[words[1]]
                {
                    .need(narrow[words[1]])
                }

            default:
                break
            }

            at += words[0] >> 16
        }

        let hasStorage = .capabilities.contains(cast(u32, SpvCapability.StorageBuffer8BitAccess)) or
                         .capabilities.contains(cast(u32, SpvCapability.StorageBuffer16BitAccess)) or
                         .capabilities.contains(cast(u32, SpvCapability.UniformAndStorageBuffer8BitAccess)) or
                         .capabilities.contains(cast(u32, SpvCapability.UniformAndStorageBuffer16BitAccess)) or
                         .capabilities.contains(cast(u32, SpvCapability.StoragePushConstant8)) or
                         .capabilities.contains(cast(u32, SpvCapability.StoragePushConstant16)) or
                         .capabilities.contains(cast(u32, SpvCapability.StorageInputOutput16))
        let code  = .code.words.storage()
        let count = .code.words.count
        at = 0
        while at < count
        {
            let words = Swag.makeSlice(code + at, cast(u64, code[at] >> 16))
            let op    = words[0] & 0xFFFF
            let shape = spvShape(op)
            at += words.count
            let result = shape.hasType ? narrow[words[1]] : 0
            if result and shape.hasResult
            {
                narrow[words[2]] = result
            }

            switch op
            {
            case cast(u32, SpvOp.Load), cast(u32, SpvOp.Store), cast(u32, SpvOp.CopyObject),
                 cast(u32, SpvOp.CopyLogical), cast(u32, SpvOp.FunctionParameter):
                continue

            case cast(u32, SpvOp.FConvert),
                 cast(u32, SpvOp.SConvert),
                 cast(u32, SpvOp.UConvert):
                if hasStorage
                {
                    continue
                }

            default:
                break
            }

            visitIds(words) #code
            {
                if narrow[deref id]
                {
                    .need(narrow[deref id])
                }
            }
        }
    }

    // Returns the sizes below 32 bits of the numbers a type holds: 8, 16, both or zero.
    private mtd const narrowBits(type: TypeId)->u32
    {
        let described = .module.types.get(type)
        switch described.kind
        {
        case .Scalar, .Vector, .Matrix:
            return scalarBits(described.scalar) & 24

        case .Array, .RuntimeArray:
            return .narrowBits(described.element)

        case .Struct:
            var result = 0_u32
            for index in described.length
            {
                result |= .narrowBits(.module.types.member(type, index).type)
            }

            return result

        default:
            return 0
        }
    }

    // Functions.
    private mtd writeFunction(function: *const FunctionIr)
    {
        Memory.clear(.ids.storage(), function.idCount * #sizeof(u32))

        // `OpFunction`, its parameters, then the first label, the variables and the rest.
        let returnType = .idOf(function.returnType)
        let type       = .idOf(function.type)
        .code.add(.Function, returnType, .idOf(function.globalId), 0, type)
        for parameter, place in function.parameters
        {
            let parameterType = .idOf(.module.types.parameter(function.type, cast(u32, place)))
            .code.add(.FunctionParameter, parameterType, .idOf(parameter))
        }

        const LabelWords = 2_u64
        let code      = function.code.words.toSlice()
        let variables = function.variables.words.toSlice()
        let first     = .code.words.count
        let target    = .code.words.emplaceAddress(cast(u32, code.count + variables.count))
        Memory.copy(target, code.buffer, LabelWords * #sizeof(u32))
        Memory.copy(target + LabelWords, variables.buffer, variables.count * #sizeof(u32))
        Memory.copy(target + LabelWords + variables.count,
                    code.buffer + LabelWords,
                    (code.count - LabelWords) * #sizeof(u32))
        visitIds(Swag.makeSlice(target, .code.words.count - first)) #code
        {
            deref id = .idOf(deref id)
        }

        .noteCapabilities(code)
        .code.add(.FunctionEnd)
        for decoration in function.decorations where .ids[refIndex(decoration.target)]
        {
            .writeDecoration(decoration)
        }

        if .named
        {
            for local in function.names where .ids[refIndex(local.id)]
            {
                .nameId(.ids[refIndex(local.id)], local.name)
            }
        }
    }

    // Records which opcodes `code` holds, and what its extended instructions need.
    private mtd noteCapabilities(code: [..] const u32)
    {
        var at = 0_u64
        while at < code.count
        {
            let head = code[at]
            let op   = head & 0xFFFF
            .opcodes[op / 64] |= 1_u64 << (op & 63)
            if op == cast(u32, SpvOp.ExtInst)
            {
                let number     = code[at + 4]
                let capability = extInstCapability(deref cast(*const GlslOp, ref number))
                if capability != NoCapability
                {
                    .need(capability)
                }
            }

            at += head >> 16
        }
    }

    // Declares the capabilities of the opcodes the code holds.
    private mtd needOpcodes()
    {
        for word, index in .opcodes
        {
            var bits = word
            while bits
            {
                let op         = cast(u32, index) * 64 + cast(u32, Swag.trailingZeros(bits))
                let capability = opcodeCapability(deref cast(*const SpvOp, ref op))
                bits &= bits - 1
                if capability != NoCapability
                {
                    .need(capability)
                }
            }
        }
    }

    private mtd writeDecoration(decoration: Decoration)
    {
        if decoration.kind == .NonUniform
        {
            .need(.ShaderNonUniform)
        }

        if decoration.hasOperand
        {
            .decorate(.idOf(decoration.target), decoration.kind, decoration.operand)
        }
        else
        {
            .decorate(.idOf(decoration.target), decoration.kind)
        }
    }

    // Decorates and names the constants and the variables that the code uses.
    private mtd writeGlobalDecorations()
    {
        for decoration in .module.decorations where .isDefined(decoration.target)
        {
            .writeDecoration(decoration)
        }

        for constant in .module.names where .isDefined(constant.id)
        {
            .nameId(.idOf(constant.id), constant.name)
        }
    }

    private mtd const isDefined(target: Ref)->bool => .ids[.bases[(target >> 29) & 3] + refIndex(target)] != 0

    private mtd writeDepthModes()
    {
        let modes = ref .module.executionModes
        let entry = .module.layout.entry
        modes.add(.ExecutionMode, entry, cast(u32, SpvExecutionMode.DepthReplacing))
        switch .module.layout.depth
        {
        case .L_depth_greater:   modes.add(.ExecutionMode, entry, cast(u32, SpvExecutionMode.DepthGreater))
        case .L_depth_less:      modes.add(.ExecutionMode, entry, cast(u32, SpvExecutionMode.DepthLess))
        case .L_depth_unchanged: modes.add(.ExecutionMode, entry, cast(u32, SpvExecutionMode.DepthUnchanged))
        default: break
        }
    }

    // Renames the ids of the execution modes, which can define constants.
    private mtd writeModes()
    {
        visitIds(.module.executionModes.words.toSlice()) #code
        {
            deref id = .idOf(deref id)
        }
    }

    // Joins the sections.
    private mtd assemble(words: *Array!{u32})
    {
        const Models: [?] StageModel = [
            {.Vertex,                 .Shader},
            {.TessellationControl,    .Tessellation},
            {.TessellationEvaluation, .Tessellation},
            {.Geometry,               .Geometry},
            {.Fragment,               .Shader},
            {.GLCompute,              .Shader},
            {.TaskEXT,                .MeshShadingEXT},
            {.MeshEXT,                .MeshShadingEXT}]
        let stage = Models[cast(u32, .module.stage)]
        .need(stage.capability)
        for extension in .module.extensions where not .extensions.contains(extension)
        {
            .extensions.add(extension)
        }

        const SpirvMagic   = 0x0723_0203_u32
        const SpirvVersion = 0x0001_0600_u32
        const Generator    = 1_u32     // No registered tool, version 1 of this writer.

        var result: WordBuffer
        result.words = #move deref words
        result.words.clear()
        result.words.add([SpirvMagic, SpirvVersion, Generator, .nextId, 0])
        for capability in .capabilities
        {
            result.add(.Capability, capability)
        }

        for extension in .extensions
        {
            .addText(ref result, .Extension, [], extension)
        }

        result.words.add(.imports.words.toSlice())

        // Logical addressing, and the Vulkan memory model for the shaders that ask for it.
        let hasVulkanMemory = .capabilities.contains(cast(u32, SpvCapability.VulkanMemoryModel))
        result.add(.MemoryModel, 0, hasVulkanMemory ? 3 : 1)

        let entry     = .idOf(.module.layout.entry)
        let firstWord = result.words.count
        .addText(ref result, .EntryPoint, [cast(u32, stage.model), entry], .unit.source.entryPoint)
        result.words.add(.interfaces.toSlice())
        result.words[firstWord] += cast(u32, .interfaces.count) << 16

        result.words.add(.module.executionModes.words.toSlice())
        if .named
        {
            .writeSource(ref result)
        }

        for section in [ref .debug, ref .decorations, ref .definitions, ref .code]
        {
            result.words.add(section.words.toSlice())
        }

        deref words = #move result.words
    }

    // Writes the language, and with debug information the name of the shader and its text.
    private mtd writeSource(result: *WordBuffer)
    {
        const Glsl     = 2_u32     // The language, in `OpSource`.
        const MaxBytes = (65_535_u64 - 4) * #sizeof(u32) - 1     // Text of one instruction.
        let version = .unit.stream.version
        if not .unit.source.compileOptions.debugInfo
        {
            result.add(.Source, Glsl, version)
            return
        }

        let file = .idOf(.module.sourceFile)
        var text = .unit.source.text
        .addText(result, .String, [file], .unit.source.fileName)
        for entry, index in .module.globals where entry.kind == .SourceFile and entry.name
        {
            let id = .ids[.bases[GlobalBase] + cast(u32, index)]
            if id
            {
                .addText(result, .String, [id], .unit.stream.names.text(entry.name))
            }
        }

        var part = Math.min(text.count, MaxBytes)
        .addText(result, .Source, [Glsl, version, file], text[0 until part])
        while part < text.count
        {
            text = text[part until text.count]
            part = Math.min(text.count, MaxBytes)
            .addText(result, .SourceContinued, [], text[0 until part])
        }
    }
}

// Returns whether a storage image of `format` needs `StorageImageExtendedFormats`.
private func isExtendedFormat(format: SpvImageFormat)->bool
{
    switch format
    {
    case .Unknown, .Rgba32f, .Rgba16f, .R32f, .Rgba8, .Rgba8Snorm, .Rgba32i, .Rgba16i,
         .Rgba8i, .R32i, .Rgba32ui, .Rgba16ui, .Rgba8ui, .R32ui, .R64i, .R64ui:
        return false

    default: return true
    }
}
