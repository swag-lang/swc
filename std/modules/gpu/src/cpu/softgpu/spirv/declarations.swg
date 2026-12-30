#global namespace SoftGpu.Spirv

using Swag, Core

// Declarations of the module scope and of the functions: types, constants, variables, execution modes.

impl Decoder
{
    // Registers a type.
    mtd addType(id: u32, info: TypeInfo)
        where ends any Module.types
    {
        .ids[id].kind = .Type
        .ids[id].type = cast(u32, .mod.types.count)
        .mod.types.add(info)
    }

    // Decodes one type declaration.
    mtd declareType(at, len: u32, opcode: SpvOp) fail
        where ends any Module.members
        where ends any Module.types
    {
        let id = .word(at, 1)
        var info: TypeInfo
        switch opcode
        {
        case SpvOp.TypeVoid:
            info.kind = .Void

        case SpvOp.TypeBool:
            info.kind  = .Bool
            info.words = 1
            info.bits  = 32

        case SpvOp.TypeInt:
            info.bits = .word(at, 2)
            if info.bits != 8 and info.bits != 16 and info.bits != 32 and info.bits != 64
            {
                fail reject("unsupported SPIR-V integer width (only 8, 16, 32 and 64-bit integers are executed)")
            }

            info.kind      = .Int
            info.signed    = .word(at, 3) != 0
            info.words     = Math.max(info.bits / 32, 1)
            info.elemBytes = info.bits / 8
            .typed         = .typed or info.bits != 32

        case SpvOp.TypeFloat:
            info.bits = .word(at, 2)
            if len > 3 or (info.bits != 16 and info.bits != 32 and info.bits != 64)
            {
                fail reject("unsupported SPIR-V float (only IEEE 754 floats of 16, 32 and 64 bits are executed)")
            }

            info.kind      = .Float
            info.words     = Math.max(info.bits / 32, 1)
            info.elemBytes = info.bits / 8
            .typed         = .typed or info.bits != 32

        case SpvOp.TypeVector, SpvOp.TypeMatrix:
            info.kind      = opcode == SpvOp.TypeVector ? .Vector : .Matrix
            info.elem      = .ids[.word(at, 2)].type
            info.count     = .word(at, 3)
            info.words     = info.count * .typeOf(info.elem).words
            info.elemBytes = .typeOf(info.elem).elemBytes

        case SpvOp.TypeImage:
            info.kind         = .Image
            info.words        = 2
            info.sampledType  = .ids[.word(at, 2)].type
            info.imageDim     = .word(at, 3)
            info.imageDepth   = .word(at, 4)
            info.imageArrayed = .word(at, 5)
            info.imageMs      = .word(at, 6)
            info.imageSampled = .word(at, 7)
            info.imageFormat  = .word(at, 8)
            let texel = .scalarKind(info.sampledType)
            if texel == .U64 or texel == .S64
            {
                fail reject("unsupported image of 64-bit integers")
            }

            if info.sampledType != NoValue and
               .typeOf(info.sampledType).kind != .Void and
               .typeOf(info.sampledType).elemBytes != 4
            {
                fail reject("unsupported image whose texels are not 32-bit wide")
            }

        case SpvOp.TypeSampler:
            info.kind  = .Sampler
            info.words = 2

        case SpvOp.TypeSampledImage:
            info.kind  = .SampledImage
            info.words = 4
            info.elem  = .ids[.word(at, 2)].type

        case SpvOp.TypeAccelerationStructureKHR:
            info.kind  = .AccelerationStructure
            info.words = StructureWords

        case SpvOp.TypeRayQueryKHR:
            info.kind  = .RayQuery
            info.words = 1

        case SpvOp.TypeArray:
            let length = ref .ids[.word(at, 3)]
            if not length.constant
            {
                fail reject("unsupported array length that is not a constant")
            }

            info.kind        = .Array
            info.elem        = .ids[.word(at, 2)].type
            info.count       = length.cv
            info.words       = info.count * .typeOf(info.elem).words
            info.arrayStride = .decoValue(id, .ArrayStride)

        case SpvOp.TypeRuntimeArray:
            info.kind        = .RuntimeArray
            info.elem        = .ids[.word(at, 2)].type
            info.arrayStride = .decoValue(id, .ArrayStride)

        case SpvOp.TypeStruct:
            info.kind  = .Struct
            info.count = len - 2
            info.first = cast(u32, .mod.members.count)
            var offset = 0_u32
            for i in info.count
            {
                var member: MemberInfo
                member.type          = .ids[.word(at, 2 + i)].type
                member.offset        = .decoValue(id, .Offset, member: i)
                member.wordOffset    = offset
                member.matrixStride  = .decoValue(id, .MatrixStride, member: i)
                member.rowMajor      = .hasDeco(id, .RowMajor, i)
                member.builtIn       = .decoValue(id, .BuiltIn, NoValue, i)
                member.location      = .decoValue(id, .Location, NoValue, i)
                member.component     = .decoValue(id, .Component, member: i)
                member.flat          = .hasDeco(id, .Flat, i)
                member.noPerspective = .hasDeco(id, .NoPerspective, i)
                member.perPrimitive  = .hasDeco(id, .PerPrimitiveEXT, i)
                offset               += .typeOf(member.type).words
                .mod.members.add(member)
            }

            info.words = offset

        case SpvOp.TypePointer:
            info.kind        = .Pointer
            info.storage     = cast(SpvStorage, .word(at, 2))
            info.elem        = .ids[.word(at, 3)].type
            info.words       = 2
            info.arrayStride = .decoValue(id, .ArrayStride)

        case SpvOp.TypeFunction:
            info.kind = .Function

        default:
            try .unsupportedOp(opcode)
        }

        if not .completePointer(id, info)
        {
            .addType(id, info)
        }
    }

    // Defines a constant of the module.
    mtd declareConstant(at, len: u32, opcode: SpvOp) fail
        where ends any Module.template
        where ends any Module.unset
    {
        let typeId   = .word(at, 1)
        let id       = .word(at, 2)
        let type     = .ids[typeId].type
        let words    = .typeOf(type).words
        let slot     = .alloc(words)
        let constant = ref .ids[id]
        constant.kind    = .Value
        constant.type    = type
        constant.slot    = slot
        constant.isConst = true
        switch opcode
        {
        case SpvOp.ConstantTrue, SpvOp.SpecConstantTrue:
            .mod.template[slot] = 1
            constant.constant   = true
            constant.cv         = 1

        case SpvOp.ConstantFalse, SpvOp.SpecConstantFalse:
            constant.constant = true

        case SpvOp.Constant, SpvOp.SpecConstant:
            if words != 1 and words != 2
            {
                fail reject("unsupported constant width")
            }

            .mod.template[slot] = .registerWord(type, .word(at, 3))
            if words == 2
            {
                .mod.template[slot + 1] = .word(at, 4)
            }

            constant.constant = true
            constant.cv       = .mod.template[slot]

        case SpvOp.ConstantComposite, SpvOp.SpecConstantComposite:
            var offset = 0_u32
            for i in len - 3
            {
                let member = .word(at, 3 + i)
                let count  = .wordsOfValue(member)
                .copyTemplate(slot + offset, .slotOf(member), count)
                offset += count
            }

        case SpvOp.Undef:
            .markUnset(slot, words)

        case SpvOp.ConstantNull:

            // The slots start at zero.
            break

        default:
            try .unsupportedOp(opcode)
        }
    }

    // Defines a variable and returns its pointer value.
    //
    // `inFunction` is set for a variable of a function, whose initial value the caller copies when
    // the function runs.
    mtd declareVariable(at, len: u32, inFunction: bool) fail
    {
        let typeId  = .word(at, 1)
        let id      = .word(at, 2)
        let storage = cast(SpvStorage, .word(at, 3))
        let ptrType = .ids[typeId].type
        let pointee = .typeOf(ptrType).elem
        let pslot   = .alloc(2)
        .ids[id].kind      = .Value
        .ids[id].type      = ptrType
        .ids[id].slot      = pslot
        .ids[id].ptrStatic = true
        .ids[id].base      = id

        var w0 = 0_u32
        var w1 = 0_u32
        switch try .variableStorage(id, storage, len)
        {
        case SpvStorage.Function, SpvStorage.Private, SpvStorage.Input, SpvStorage.Output:
            let words = .typeOf(pointee).words
            w0 = SpaceLocal
            w1 = .alloc(words)
            .laneLayout.addVariable(w1, words)
            if len > 4 and not inFunction
            {
                .copyTemplate(w1, .operand(at, 4), words)
            }
            else if isLocalStorage(storage)
            {
                .markUnset(w1, words)
            }

        case SpvStorage.Workgroup:
            w0         = SpaceShared
            w1         = .sharedTop
            .sharedTop += .typeOf(pointee).words
            if .mod.checked
            {
                .mod.sharedUnset.resize(.sharedTop)
                fillUnset(.mod.sharedUnset.storage() + w1, .sharedTop - w1, len > 4 ? 0 : NoValue)
            }

        case SpvStorage.PushConstant:
            w0 = SpacePush

        case SpvStorage.Uniform, SpvStorage.StorageBuffer, SpvStorage.UniformConstant:
            var resource: ResourceVar
            resource.id       = id
            resource.set      = .decoValue(id, .DescriptorSet)
            resource.binding  = .decoValue(id, .Binding)
            resource.writable = not .hasDeco(id, .NonWritable)
            resource.storage  = storage
            var inner = pointee
            let outer = .typeOf(pointee)
            if outer.kind == .Array or outer.kind == .RuntimeArray
            {
                resource.arrayed = true
                inner = outer.elem
            }

            resource.type = inner
            switch .typeOf(inner).kind
            {
            case .Struct:       resource.kind = .Buffer
            case .Image:        resource.kind = .Image
            case .Sampler:      resource.kind = .Sampler
            case .SampledImage: resource.kind = .SampledImage
            case .AccelerationStructure: resource.kind = .AccelerationStructure
            default:            fail reject("unsupported resource variable type")
            }

            let index = cast(u32, .mod.resources.count)
            .mod.resources.add(resource)
            .ids[id].descVar   = index
            .ids[id].descArray = resource.arrayed
            w0 = (index << 4) | (resource.kind == .Buffer and not resource.arrayed ? SpaceBuffer : SpaceDesc)

        default:
            fail rejection(Format.toString("unsupported storage class %", .word(at, 3)))
        }

        .ids[id].ptrW0           = w0
        .ids[id].ptrW1           = w1
        .mod.template[pslot]     = w0
        .mod.template[pslot + 1] = w1
    }

    // Decodes the declarations that precede the functions.
    mtd declareModuleScope(count: u32) fail
        where ends .functionAt
    {
        var at     = 5_u32
        var inFunc = false
        while at < count
        {
            let first  = .words[at]
            let len    = first >> 16
            let opcode = cast(SpvOp, first & 0xFFFF)
            if len == 0
            {
                fail reject("invalid SPIR-V: an instruction has no length")
            }

            if opcode == SpvOp.Function
            {
                inFunc = true
                .functionAt.add(at)
            }
            else if opcode == SpvOp.FunctionEnd
            {
                inFunc = false
            }
            else if not inFunc
            {
                try .declareGlobal(at, len, opcode)
            }

            at += len
        }
    }

    // Decodes one instruction of the module scope.
    mtd declareGlobal(at, len: u32, opcode: SpvOp) fail
    {
        switch opcode
        {
        case SpvOp.Capability:
            switch cast(SpvCapability, .word(at, 1))
            {
            case SpvCapability.GroupNonUniform to SpvCapability.GroupNonUniformQuad,
                 SpvCapability.GroupNonUniformRotateKHR:
                .mod.tangled = true

            case SpvCapability.Tessellation, SpvCapability.Addresses,
                 SpvCapability.Linkage, SpvCapability.Kernel,
                 SpvCapability.WorkgroupLayout8Bit, SpvCapability.WorkgroupLayout16Bit,
                 SpvCapability.StorageInputOutput16, SpvCapability.VulkanMemoryModel:
                fail rejection(Format.toString("unsupported SPIR-V capability %", .word(at, 1)))

            default: break
            }

        case SpvOp.MemoryModel:
            .physical = .word(at, 1) == PhysicalAddressing
            if .word(at, 1) != 0 and not .physical
            {
                fail reject("unsupported SPIR-V addressing model (only the Logical and PhysicalStorageBuffer64 addressing models are executed)")
            }

        case SpvOp.EntryPoint:
            try .declareEntryPoint(at, len)

        case SpvOp.ExecutionMode:
            for ref entry in .entries where entry.function == .word(at, 1)
            {
                try .declareMode(entry, at)
            }

        case SpvOp.ExecutionModeId:
            .declareLocalSizeId(at)

        case SpvOp.TypeVoid, SpvOp.TypeBool, SpvOp.TypeInt, SpvOp.TypeFloat, SpvOp.TypeVector,
             SpvOp.TypeMatrix, SpvOp.TypeImage, SpvOp.TypeSampler, SpvOp.TypeSampledImage,
             SpvOp.TypeArray, SpvOp.TypeRuntimeArray, SpvOp.TypeStruct, SpvOp.TypePointer,
             SpvOp.TypeFunction, SpvOp.TypeAccelerationStructureKHR, SpvOp.TypeRayQueryKHR:
            try .declareType(at, len, opcode)

        case SpvOp.TypeForwardPointer:
            try .declareForwardPointer(at)

        case SpvOp.ConstantTrue, SpvOp.ConstantFalse, SpvOp.Constant, SpvOp.ConstantComposite,
             SpvOp.ConstantNull, SpvOp.SpecConstantTrue, SpvOp.SpecConstantFalse,
             SpvOp.SpecConstant, SpvOp.SpecConstantComposite, SpvOp.Undef:
            try .declareConstant(at, len, opcode)

        case SpvOp.SpecConstantOp:
            try .declareSpecOp(at, len)

        case SpvOp.Variable:
            try .declareVariable(at, len, false)

        case SpvOp.Source, SpvOp.SourceContinued, SpvOp.SourceExtension,
             SpvOp.Name, SpvOp.MemberName, SpvOp.String, SpvOp.Line,
             SpvOp.NoLine, SpvOp.Extension, SpvOp.ExtInstImport, SpvOp.Decorate,
             SpvOp.MemberDecorate, SpvOp.Nop, SpvOp.ModuleProcessed:
            break

        default:
            try .unsupportedOp(opcode)
        }
    }

    // Reserves the words of every value of a function and collects its phis.
    mtd declareFunction(at: u32) fail
    {
        var fn: FunctionInfo
        fn.returnType = .ids[.word(at, 1)].type
        let id = .word(at, 2)
        .ids[id].kind  = .Function
        .ids[id].index = cast(u32, .mod.functions.count)

        var block = 0_u32
        var pos   = at + (.words[at] >> 16)
        for
        {
            let first  = .words[pos]
            let len    = first >> 16
            let opcode = cast(SpvOp, first & 0xFFFF)
            if opcode == SpvOp.FunctionEnd
            {
                break
            }

            if len == 0
            {
                fail reject("invalid SPIR-V: an instruction has no length")
            }

            switch opcode
            {
            case SpvOp.FunctionParameter:
                .defineValue(.word(pos, 1), .word(pos, 2))
                fn.params.add(.slotOf(.word(pos, 2)))
                fn.paramWords.add(.wordsOfValue(.word(pos, 2)))

            case SpvOp.Label:
                block = .word(pos, 1)
                .ids[block].kind = .Label

            case SpvOp.Variable:
                try .declareVariable(pos, len, true)

            case SpvOp.Phi:
                .defineValue(.word(pos, 1), .word(pos, 2))
                var phi: PhiInfo
                phi.block = block
                phi.slot  = .slotOf(.word(pos, 2))
                phi.words = .wordsOfValue(.word(pos, 2))
                phi.first = cast(u32, .phiOps.count)
                phi.count = (len - 3) / 2
                for i in len - 3
                {
                    .phiOps.add(.word(pos, 3 + i))
                }

                .phis.add(phi)

            default:
                if producesValue(opcode)
                {
                    .defineValue(.word(pos, 1), .word(pos, 2))
                }
            }

            pos += len
        }

        .mod.functions.add(#move fn)
    }
}
