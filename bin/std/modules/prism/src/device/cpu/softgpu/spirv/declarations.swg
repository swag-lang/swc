#global namespace SoftGpu.Spirv

using Swag, Core

// Declarations of the module scope and of the functions: types, constants, variables, execution modes.

impl Decoder
{
    // Registers a type.
    mtd addType(id: u32, info: TypeInfo)
    {
        .ids[id].kind = .Type
        .ids[id].type = cast(u32, .mod.types.count)
        .mod.types.add(info)
    }

    // Decodes one type declaration.
    mtd declareType(at, len: u32, opcode: SpvOp) fail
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
            if .word(at, 2) != 8 and .word(at, 2) != 16 and .word(at, 2) != 32 and .word(at, 2) != 64
            {
                fail reject("unsupported SPIR-V integer width (only 8, 16, 32 and 64-bit integers are executed)")
            }

            info.kind      = .Int
            info.bits      = .word(at, 2)
            info.signed    = .word(at, 3) != 0
            info.words     = Math.max(info.bits / 32, 1)
            info.elemBytes = info.bits / 8
            .typed         = .typed or info.bits != 32

        case SpvOp.TypeFloat:
            if len > 3 or (.word(at, 2) != 16 and .word(at, 2) != 32 and .word(at, 2) != 64)
            {
                fail reject("unsupported SPIR-V float (only IEEE 754 floats of 16, 32 and 64 bits are executed)")
            }

            info.kind      = .Float
            info.bits      = .word(at, 2)
            info.words     = Math.max(info.bits / 32, 1)
            info.elemBytes = info.bits / 8
            .typed         = .typed or info.bits != 32

        case SpvOp.TypeVector:
            let elem = .ids[.word(at, 2)].type
            info.kind      = .Vector
            info.elem      = elem
            info.count     = .word(at, 3)
            info.words     = info.count * .typeOf(elem).words
            info.elemBytes = .typeOf(elem).elemBytes

        case SpvOp.TypeMatrix:
            let elem = .ids[.word(at, 2)].type
            info.kind      = .Matrix
            info.elem      = elem
            info.count     = .word(at, 3)
            info.words     = info.count * .typeOf(elem).words
            info.elemBytes = .typeOf(elem).elemBytes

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
            if .isWide(info.sampledType)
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
            let elem   = .ids[.word(at, 2)].type
            let length = .ids[.word(at, 3)]
            if not length.constant
            {
                fail reject("unsupported array length that is not a constant")
            }

            info.kind        = .Array
            info.elem        = elem
            info.count       = length.cv
            info.words       = info.count * .typeOf(elem).words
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
                member.offset        = .memberDecoValue(id, i, .Offset)
                member.wordOffset    = offset
                member.matrixStride  = .memberDecoValue(id, i, .MatrixStride)
                member.rowMajor      = .memberHasDeco(id, i, .RowMajor)
                member.builtIn       = .memberDecoValue(id, i, .BuiltIn, NoValue)
                member.location      = .memberDecoValue(id, i, .Location, NoValue)
                member.component     = .memberDecoValue(id, i, .Component)
                member.flat          = .memberHasDeco(id, i, .Flat)
                member.noPerspective = .memberHasDeco(id, i, .NoPerspective)
                member.perPrimitive  = .memberHasDeco(id, i, .PerPrimitiveEXT)
                offset               += .typeOf(member.type).words
                .mod.members.add(member)
            }

            info.words = offset

        case SpvOp.TypePointer:
            info.kind        = .Pointer
            info.storage     = .word(at, 2)
            info.elem        = .ids[.word(at, 3)].type
            info.words       = 2
            info.arrayStride = .decoValue(id, .ArrayStride)

        case SpvOp.TypeFunction:
            info.kind = .Function

        default:
            try .unsupportedOp(cast(u32, opcode))
        }

        if .completePointer(id, info)
        {
            return
        }

        .addType(id, info)
    }

    // Defines a constant of the module.
    mtd declareConstant(at, len: u32, opcode: SpvOp) fail
    {
        let typeId = .word(at, 1)
        let id     = .word(at, 2)
        let type   = .ids[typeId].type
        let words  = .typeOf(type).words
        let slot   = .alloc(words)
        .ids[id].kind    = .Value
        .ids[id].type    = type
        .ids[id].slot    = slot
        .ids[id].isConst = true
        switch opcode
        {
        case SpvOp.ConstantTrue, SpvOp.SpecConstantTrue:
            .mod.template[slot] = 1
            .ids[id].constant   = true
            .ids[id].cv         = 1

        case SpvOp.ConstantFalse, SpvOp.SpecConstantFalse:
            .ids[id].constant = true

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

            .ids[id].constant = true
            .ids[id].cv       = .mod.template[slot]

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
            try .unsupportedOp(cast(u32, opcode))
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
        let storage = .word(at, 3)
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
            w1 = .allocVariable(words)
            if len > 4 and not inFunction
            {
                .copyTemplate(w1, .slotOf(.word(at, 4)), words)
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
            if resource.kind == .Buffer and not resource.arrayed
            {
                w0 = SpaceBuffer | (index << 4)
            }
            else
            {
                w0 = SpaceDesc | (index << 4)
            }

        default:
            var message = String.from("unsupported storage class ")
            message += Format.toString("%", storage)
            fail rejection(message)
        }

        .ids[id].ptrW0           = w0
        .ids[id].ptrW1           = w1
        .mod.template[pslot]     = w0
        .mod.template[pslot + 1] = w1
    }

    // Decodes the declarations that precede the functions.
    mtd declareModuleScope(count: u32) fail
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
                fail reject("invalid SPIR-V instruction length")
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
            let cap = .word(at, 1)
            switch cap
            {
            case 61, 62, 63, 64, 65, 66, 67, 68, 6026:
                .mod.tangled = true

            case 3, 4, 5, 6, 4429, 4430, 4436, 5345:
                var message = String.from("unsupported SPIR-V capability ")
                message += Format.toString("%", cap)
                fail rejection(message)

            default:
                break
            }

        case SpvOp.MemoryModel:
            .physical = .word(at, 1) == PhysicalAddressing
            if .word(at, 1) != 0 and not .physical
            {
                fail reject("only the Logical and PhysicalStorageBuffer64 addressing models are supported")
            }

        case SpvOp.EntryPoint:
            var decl: EntryDecl
            let model = .word(at, 1)
            switch model
            {
            case 0:
                decl.stage = .Vertex

            case 4:
                decl.stage = .Fragment

            case 5:
                decl.stage = .Compute

            case 5364:
                decl.stage = .Task

            case 5365:
                decl.stage = .Mesh

            case 3:

                // Its capability is accepted: it is also the one of a fragment shader that reads
                // `gl_PrimitiveID` or `gl_Layer`.
                fail reject("unsupported SPIR-V execution model Geometry (geometry shaders are not executed)")

            default:
                var message = String.from("unsupported execution model ")
                message += Format.toString("%", model)
                fail rejection(message)
            }

            decl.function = .word(at, 2)
            let used = .readString(at + 3, at + len, ref decl.name)
            for i in at + 3 + used until at + len
            {
                decl.interfaceIds.add(.words[i])
            }

            decl.localSize = [1, 1, 1]
            .entries.add(#move decl)

        case SpvOp.ExecutionMode:
            let target = .word(at, 1)
            for ref entry in .entries where entry.function == target
            {
                switch .word(at, 2)
                {
                case 17:
                    entry.localSize = [.word(at, 3), .word(at, 4), .word(at, 5)]

                case 7:
                    entry.originUpperLeft = true

                case 9:
                    entry.earlyFragmentTests = true

                case 12, 14, 15:
                    entry.depthReplacing = true

                case 4460, 4463:
                    if .word(at, 3) != 32
                    {
                        fail reject("unsupported float control (16 and 64-bit floats keep subnormals and round to nearest even)")
                    }

                default:
                    .meshMode(ref entry.mesh, at)
                }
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
            try .unsupportedOp(cast(u32, opcode))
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
        while true
        {
            let first  = .words[pos]
            let len    = first >> 16
            let opcode = first & 0xFFFF
            if opcode == cast(u32, SpvOp.FunctionEnd)
            {
                break
            }

            if len == 0
            {
                fail reject("invalid SPIR-V instruction length")
            }

            switch cast(SpvOp, opcode)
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
