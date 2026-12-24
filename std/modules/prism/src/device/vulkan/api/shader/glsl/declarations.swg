#global internal
#global namespace Vulkan.Shader.Glsl

using Core, Math

// What the qualifiers of a block make of it.
private struct BlockInterface
{
    storage:  SpvStorage
    rules:    LayoutRules     // `None` for a block without offsets.
    rowMajor: bool            // Default of the matrices of the block.
}

impl Scope
{
    // Empties the scope of a shader of `nameCount` names.
    mtd reset(nameCount: u64)
        where ends .heads
    {
        .entries.clear()
        .functions.clear()
        .parameters.clear()
        .heads.resize(nameCount)
        Memory.clear(.heads.storage(), nameCount * #sizeof(u32))
    }

    // Adds a declaration in front of those of the same name.
    mtd add(declaration: Declaration)
        where ends .entries
    {
        let head = ref .heads[declaration.name]
        .entries.add(declaration)
        .entries.backPtr().next = deref head
        deref head = cast(u32, .entries.count)
    }

    // Returns the latest declaration of `name`.
    mtd latest(name: NameId)->maybe *Declaration
    {
        return .heads[name] ? ref .entries[.heads[name] - 1] : null
    }
}

impl Body
{
    // Declares a name of the shader at global scope.
    mtd declareGlobal(declaration: Declaration, line: u32) fail
        where ends any Scope.entries
    {
        let previous = .unit.globals.latest(declaration.name)
        if previous and (previous.kind != .Function or declaration.kind != .Function)
        {
            fail .nameError(line, declaration.name, "redefinition")
        }

        try .checkName(declaration.name, line)
        .unit.globals.add(declaration)
    }

    // Refuses the names that the language keeps.
    mtd checkName(name: NameId, line: u32) fail
    {
        let text = .unit.stream.names.text(name)
        if text.count > 2 and text[0] == 'g' and text[1] == 'l' and text[2] == '_'
        {
            fail .nameError(line, name, "identifiers starting with \"gl_\" are reserved")
        }
    }

    // Stores the value of the global variables that have one. The entry function calls it first.
    mtd emitGlobalInitializers() fail
        where ends any FunctionIr.code.words
    {
        let resume = .at
        defer .at = resume
        for initializer in .unit.module.initializers
        {
            .at = initializer.token
            .markLine()
            let line = .line()
            var value: Operand
            if initializer.value != NoRef
            {
                value = .value(initializer.type, initializer.value, line)
            }
            else
            {
                value = try .parseInitializer(initializer.type)
            }

            try .store(.place(.Private, initializer.type, initializer.type, initializer.target, line), value)
        }
    }

    // Reads the whole shader but the bodies of its functions, which it only delimits.
    mtd parseDeclarations() fail
        where ends any TypeTable.types
    {
        .at       = 0
        .isGlobal = true
        .scratch.locations.clear()
        defer .isGlobal = false
        while .kind() != .EndOfFile
        {
            if .at >= .unit.stream.invariantFrom and .unit.module.firstInvariant == Unassigned
            {
                .unit.module.firstInvariant = cast(u32, .unit.module.globals.count)
            }

            try .parseGlobal()
        }

        try .finishDeclarations()
    }

    // Reads one declaration at global scope.
    private mtd parseGlobal() fail
    {
        if .accept(.Semicolon)
        {
            return
        }

        if .acceptKeyword(.K_precision)
        {
            try .parsePrecision()
            return
        }

        let qualifiers = try .parseQualifiers()
        if not qualifiers.isEmpty
        {
            if .accept(.Semicolon)
            {
                try .checkRules(qualifiers)
                .applyDefaults(qualifiers)
                return
            }

            if .kind() == .Identifier
            {
                if .kindAt(1) == .LeftBrace
                {
                    try .parseBlock(qualifiers)
                    return
                }

                if .kindAt(1) == .Semicolon or .kindAt(1) == .Comma
                {
                    try .requalify(qualifiers)
                    return
                }
            }
        }

        let type = try .parseType()
        if .accept(.Semicolon)
        {
            return
        }

        if .kind() == .Identifier and .kindAt(1) == .LeftParen
        {
            try .parseFunction(type)
            return
        }

        try .parseVariables(qualifiers, type)
    }

    // Refuses the layouts of a uniform block that need an extension.
    private mtd checkRules(qualifiers: Qualifiers) fail
    {
        let isUniform = qualifiers.storage == .Uniform and not qualifiers.isPushConstant
        let isExtra   = qualifiers.rules == .Std430 or qualifiers.rules == .Scalar
        if isUniform and isExtra and not (.unit.stream.extensions & .ScalarBlockLayout)
        {
            fail .error(qualifiers.line, "this layout of a uniform block requires the extension GL_EXT_scalar_block_layout")
        }
    }

    // Applies `layout(...) in;` and its peers, which qualify the stage or the blocks that follow.
    private mtd applyDefaults(qualifiers: Qualifiers)
    {
        const Orders = MemberFlags.RowMajor | .ColumnMajor
        let layout = ref .unit.module.layout
        switch qualifiers.storage
        {
        case .In:
            if qualifiers.primitive != .None
            {
                layout.inputPrimitive = qualifiers.primitive
            }

            if .unit.module.stage == .Compute or
               .unit.module.stage == .Task or
               .unit.module.stage == .Mesh
            {
                .declareWorkGroupSize()
            }

        case .Out:
            if qualifiers.primitive != .None
            {
                layout.outputPrimitive = qualifiers.primitive
            }

        case .Uniform:
            if qualifiers.rules != .None
            {
                layout.uniformRules = qualifiers.rules
            }

            if qualifiers.flags & Orders
            {
                layout.uniformRowMajor = qualifiers.flags & .RowMajor != 0
            }

        case .Buffer:
            if qualifiers.rules != .None
            {
                layout.bufferRules = qualifiers.rules
            }

            if qualifiers.flags & Orders
            {
                layout.bufferRowMajor = qualifiers.flags & .RowMajor != 0
            }

        default:
            break
        }
    }

    // Reads `invariant name, name;` and adds the qualifiers to variables that exist.
    private mtd requalify(qualifiers: Qualifiers) fail
    {
        while true
        {
            let name = .tokenValue()
            if .kind() != .Identifier
            {
                fail .unexpected(.Identifier)
            }

            let declaration = .unit.globals.latest(name)
            if not declaration
            {
                fail .unknownName(.line(), name)
            }

            .qualify(declaration, qualifiers)
            .advance()
            if not .accept(.Comma)
            {
                break
            }
        }

        try .expectToken(.Semicolon)
    }

    private mtd qualify(declaration: *Declaration, qualifiers: Qualifiers)
    {
        declaration.access |= accessOf(qualifiers.flags)
        if qualifiers.isPrecise
        {
            declaration.access |= .Precise
        }

        switch declaration.kind
        {
        case .Variable:
            let variable = .unit.module.globalAt(declaration.id)
            variable.flags |= qualifiers.flags
            if qualifiers.location != Unassigned
            {
                variable.location = qualifiers.location
            }

        case .BlockMember:
            .blockMember(declaration).flags |= qualifiers.flags

        default:
            break
        }
    }

    // Returns the member of a nameless block that `declaration` names.
    private mtd blockMember(declaration: *const Declaration)->*TypeMember
    {
        let block = .unit.module.globalAt(declaration.id).type
        return ref .types.members[.types.get(block).first + declaration.index]
    }

    // Reads the variables that follow their type, and their initializers.
    private mtd parseVariables(qualifiers: Qualifiers, base: TypeId) fail
    {
        while true
        {
            let name = .tokenValue()
            let line = .line()
            if .kind() != .Identifier
            {
                fail .unexpected(.Identifier)
            }

            .advance()
            let type = try .parseArraySuffix(base)
            if type == TypeVoid
            {
                fail .nameError(line, name, "illegal use of type 'void'")
            }

            if isBuiltinVariable(name)
            {
                try .redeclareBuiltin(qualifiers, name, type, line)
            }
            else
            {
                switch qualifiers.storage
                {
                case .None, .Const: try .declarePrivate(qualifiers, name, type, line)
                case .Buffer:       fail .nameError(line, name, "buffers can be declared only as blocks")
                case .InOut:        fail .nameError(line, name, "not allowed at global scope")
                default:            try .declareInterface(qualifiers, name, type, line)
                }
            }

            if not .accept(.Comma)
            {
                break
            }
        }

        try .expectToken(.Semicolon)
    }

    // Declares a constant, or a variable no other stage sees, with its initializer.
    private mtd declarePrivate(qualifiers: Qualifiers, name: NameId, type: TypeId, line: u32) fail
    {
        var declaration = Declaration{kind: .Variable, storage: .Private, access: qualifiers.access(), name: name, type: type}
        let module      = .unit.module
        let start       = .at + 1
        if not .accept(.Equal)
        {
            if qualifiers.isConst()
            {
                fail .nameError(line, name, "variables with qualifier 'const' must be initialized")
            }

            if .types.isOpaque(type) and .types.get(type).kind != .RayQuery
            {
                fail .nameError(line, name, "sampler/image types can only be used in uniform variables or function parameters")
            }

            declaration.id    = module.addVariable(name, .Private, type)
            declaration.order = .at
            try .declareGlobal(declaration, line)
            return
        }

        if .types.isOpaque(type)
        {
            fail .nameError(line, name, "only uniforms can hold an opaque type")
        }

        let value = try .parseInitializer(type)
        .code.reset()
        .indices.clear()
        let isKnown = value.kind == .Value and isConstant(value.id)
        declaration.type  = value.type
        declaration.order = .at
        if qualifiers.constantId != Unassigned
        {
            if not isKnown or not isScalarType(type)
            {
                fail .nameError(line, name, "can only be applied to a scalar with a constant initializer")
            }

            let initial = .constants.get(value.id)
            declaration.kind = .Constant
            declaration.id   = .constants.specialization(type, qualifiers.constantId, initial.low, initial.high)
            module.names.add({id: declaration.id, name: name})
        }
        else if qualifiers.isConst() and isKnown
        {
            declaration.kind = .Constant
            declaration.id   = value.id
        }
        else if qualifiers.isConst()
        {
            fail .nameError(line, name, "global const initializers must be constant")
        }
        else
        {
            declaration.id = module.addVariable(name, .Private, value.type)
            module.initializers.add({
                target: declaration.id,
                type: value.type,
                value: isKnown ? value.id : NoRef,
                token: start})
        }

        try .declareGlobal(declaration, line)
    }

    // Declares a variable the pipeline, another stage or another invocation shares.
    private mtd declareInterface(qualifiers: Qualifiers, name: NameId, declaredType: TypeId, line: u32) fail
    {
        let module = .unit.module
        let stage  = module.stage
        var type   = declaredType
        var access = qualifiers.access()
        var storage: SpvStorage
        if .kind() == .Equal
        {
            fail .nameError(line, name, "cannot initialize this type of qualifier")
        }

        switch qualifiers.storage
        {
        case .In, .Out:
            storage = qualifiers.storage == .In ? .Input : .Output
            if stage == .Compute or .types.isOpaque(type)
            {
                fail .nameError(line, name, "not allowed as a stage input or output")
            }

            try .checkInterfaceType(storage, name, type, line)
            if stage == .Fragment and
               storage == .Input and
               not (qualifiers.flags & .Flat) and
               .needsFlat(type)
            {
                fail .nameError(line, name, "must be qualified as flat in")
            }

            if qualifiers.location == Unassigned and not .mapsLocations()
            {
                fail .nameError(line, name, "SPIR-V requires location for user input/output")
            }

            try .claimLocations(storage, qualifiers, type, line)

        case .Uniform:
            storage = .UniformConstant
            access  = accessOf(qualifiers.flags)
            if not .types.isOpaque(type)
            {
                fail .nameError(line, name, "non-opaque uniforms outside a block are not allowed when using GLSL for Vulkan")
            }

            type = try .formattedImage(qualifiers, name, type, line)
            if qualifiers.binding == Unassigned and
               not .mapsBindings() and
               .types.get(type).kind != .Struct
            {
                fail .nameError(line, name, "sampler/texture/image requires layout(binding=X)")
            }

        case .Shared:
            storage = .Workgroup
            if stage != .Compute and stage != .Task and stage != .Mesh
            {
                fail .nameError(line, name, "'shared' is not supported in this stage")
            }

        default:
            storage = .TaskPayloadWorkgroupEXT
            if stage == .Mesh
            {
                access |= .ReadOnly
            }
        }

        let id       = module.addVariable(name, storage, type)
        let variable = module.globalAt(id)
        variable.flags = qualifiers.flags
        .place(variable, qualifiers)
        try .declareGlobal({
            kind: .Variable,
            storage: storage,
            access: access,
            name: name,
            type: type,
            id: id,
            order: .at},
                           line)
    }

    // Refuses the types that the inputs and the outputs of a stage cannot have.
    private mtd const checkInterfaceType(storage: SpvStorage, name: NameId, type: TypeId, line: u32) fail
    {
        let described = .types.get(type)
        let stage     = .unit.module.stage
        switch described.kind
        {
        case .Array, .RuntimeArray:
            try .checkInterfaceType(storage, name, described.element, line)

        case .Scalar, .Vector:
            if described.scalar == .Bool
            {
                fail .nameError(line, name, "a stage input or output cannot be bool")
            }

        case .Matrix:
            if stage == .Fragment and storage == .Output
            {
                fail .nameError(line, name, "a fragment output cannot be a matrix")
            }

        case .Struct:
            if (stage == .Fragment and storage == .Output) or (stage == .Vertex and storage == .Input)
            {
                fail .nameError(line, name, "cannot be a structure")
            }

            for index in described.length
            {
                let member = .types.member(type, index)
                try .checkInterfaceType(storage, member.name, member.type, line)
            }

        default:
            break
        }
    }

    // Records the locations that a declaration states, and refuses those another one has.
    private mtd claimLocations(storage: SpvStorage, qualifiers: Qualifiers, declared: TypeId, line: u32) fail
    {
        if qualifiers.location == Unassigned
        {
            return
        }

        const MaxFragmentOutputs = 8_u32     // `gl_MaxDrawBuffers`.
        let stage = .unit.module.stage
        if stage == .Fragment and storage == .Output and qualifiers.location >= MaxFragmentOutputs
        {
            fail .error(line, "'location' : too large for fragment output")
        }

        // The array over the vertices takes no location.
        var type      = declared
        var isArrayed = stage == .TessellationControl
        if storage == .Input and (stage == .Geometry or stage == .TessellationEvaluation)
        {
            isArrayed = true
        }

        if storage == .Output and stage == .Mesh
        {
            isArrayed = true
        }

        isArrayed = isArrayed and not (qualifiers.flags & .Patch) and .types.get(type).kind == .Array
        if isArrayed or .types.get(type).kind == .RuntimeArray
        {
            type = .types.get(type).element
        }

        var element = type
        while .types.get(element).kind == .Array
        {
            element = .types.get(element).element
        }

        var components = 15_u32
        if isScalarOrVector(element) and scalarBits(scalarOf(element)) != 64
        {
            let first = qualifiers.component == Unassigned ? 0 : qualifiers.component & 3
            components = ((1_u32 << rowsOf(element)) - 1) << first
        }

        let blendIndex = qualifiers.blendIndex == Unassigned ? 0 : qualifiers.blendIndex
        let first      = qualifiers.location
        let end        = first + .types.locationCount(type)
        for other in .scratch.locations where other.storage == storage and other.blendIndex == blendIndex
        {
            if other.first < end and first < other.end and other.components & components != 0
            {
                let shared = Math.max(first, other.first)
                fail .error(line, Format.toString("'location' : overlapping use of location %", shared))
            }
        }

        .scratch.locations.add({storage, blendIndex, first, end, components})
    }

    // Returns the image type `type` with the format of the qualifiers.
    private mtd formattedImage(qualifiers: Qualifiers, name: NameId, type: TypeId, line: u32)->TypeId fail
    {
        let described = deref .types.get(type)
        switch described.kind
        {
        case .RuntimeArray:
            return .types.runtimeArray(try .formattedImage(qualifiers, name, described.element, line))

        case .Array:
            let element = try .formattedImage(qualifiers, name, described.element, line)
            return .types.array(element, described.length, described.lengthRef)

        case .Image:
            if described.image.sampled != 2 or described.image.dim == .SubpassData
            {
                return type
            }

            if qualifiers.format == .Unknown and qualifiers.flags & .WriteOnly == 0
            {
                fail .nameError(line, name, "image variables not declared 'writeonly' and without a format layout qualifier are not allowed")
            }

            if qualifiers.format != .Unknown and scalarClass(described.scalar) != formatClass(qualifiers.format)
            {
                fail .nameError(line, name, "the format of the image does not apply to its type")
            }

            return .types.withFormat(type, qualifiers.format)

        default:
            return type
        }
    }

    // Copies the numbers that place a variable in the interface of its stage.
    private mtd place(variable: *Global, qualifiers: Qualifiers)
    {
        variable.set             = qualifiers.set
        variable.binding         = qualifiers.binding
        variable.location        = qualifiers.location
        variable.component       = qualifiers.component
        variable.blendIndex      = qualifiers.blendIndex
        variable.inputAttachment = qualifiers.inputAttachment
    }

    private mtd const mapsLocations()->bool
    {
        return .unit.source.dialect == .Implicit or .unit.source.compileOptions.autoMapLocations
    }

    private mtd const mapsBindings()->bool
    {
        return .unit.source.dialect == .Implicit or .unit.source.compileOptions.autoBindUniforms
    }

    // Returns whether a fragment input of `type` cannot be interpolated.
    private mtd const needsFlat(type: TypeId)->bool
    {
        let described = .types.get(type)
        switch described.kind
        {
        case .Scalar, .Vector:
            return described.scalar != .Float and described.scalar != .Float16

        case .Array, .RuntimeArray:
            return .needsFlat(described.element)

        case .Struct:
            for index in described.length where .needsFlat(.types.member(type, index).type)
            {
                return true
            }

            return false

        default:
            return false
        }
    }

    // Returns what the qualifiers of the block `name` make of it.
    private mtd blockInterface(qualifiers: Qualifiers, name: NameId, line: u32)->BlockInterface fail
    {
        let stage  = .unit.module.stage
        let layout = ref .unit.module.layout
        var result = BlockInterface{rules: qualifiers.rules, rowMajor: qualifiers.flags & .RowMajor != 0}
        switch qualifiers.storage
        {
        case .In:
            result.storage = .Input
            if stage == .Vertex or stage == .Compute
            {
                fail .nameError(line, name, "an input block is not supported in this stage")
            }

        case .Out:
            result.storage = .Output
            if stage == .Fragment or stage == .Compute
            {
                fail .nameError(line, name, "an output block is not supported in this stage")
            }

        case .Uniform:
            try .checkRules(qualifiers)
            result.storage = qualifiers.isPushConstant ? .PushConstant : .Uniform
            if qualifiers.flags & (MemberFlags.RowMajor | .ColumnMajor) == 0
            {
                result.rowMajor = layout.uniformRowMajor
            }

            if result.rules == .None
            {
                result.rules = qualifiers.isPushConstant ? .Std430 : layout.uniformRules
            }

        case .Buffer:
            result.storage = .StorageBuffer
            if qualifiers.flags & (MemberFlags.RowMajor | .ColumnMajor) == 0
            {
                result.rowMajor = layout.bufferRowMajor
            }

            if result.rules == .None
            {
                result.rules = layout.bufferRules
            }

        case .TaskPayload:
            result.storage = .TaskPayloadWorkgroupEXT
            result.rules   = .None

        default:
            fail .nameError(line, name, "a block needs 'in', 'out', 'uniform' or 'buffer'")
        }

        if (result.storage == .Uniform or result.storage == .StorageBuffer) and
           qualifiers.binding == Unassigned and
           not .mapsBindings()
        {
            fail .nameError(line, name, "uniform/buffer blocks require layout(binding=X)")
        }

        if result.storage == .PushConstant
        {
            if qualifiers.binding != Unassigned or qualifiers.set != Unassigned
            {
                fail .nameError(line, name, "'set' and 'binding' cannot be used with push_constant")
            }

            if layout.hasPushConstants
            {
                fail .nameError(line, name, "only one push_constant block is allowed per stage")
            }

            layout.hasPushConstants = true
        }

        return result
    }

    // Reads a block after its qualifiers.
    private mtd parseBlock(qualifiers: Qualifiers) fail
    {
        let blockName = .tokenValue()
        let line      = .line()
        .advance()
        if isBuiltinVariable(blockName)
        {
            try .redeclareBuiltinBlock(blockName, qualifiers)
            return
        }

        let module    = .unit.module
        let outside   = try .blockInterface(qualifiers, blockName, line)
        let storage   = outside.storage
        let isLaidOut = storage == .Uniform or storage == .PushConstant or storage == .StorageBuffer

        let first  = .scratch.members.count
        var shared = qualifiers
        shared.flags &= ~(MemberFlags.RowMajor | .ColumnMajor)
        try .parseMembers(shared)
        let members       = .scratch.membersFrom(first)
        let ownsLocations = storage == .Input or storage == .Output ? .placeMembers(members, qualifiers.location) : false
        for ref member in members
        {
            if .types.isOpaque(member.type)
            {
                fail .nameError(line, member.name, "member of block cannot be or contain a sampler, image, or atomic_uint type")
            }

            if storage == .Uniform or storage == .PushConstant
            {
                member.flags &= ~MemoryFlags
            }
        }

        let plain = .types.structType(blockName, members, isBlock: true)
        .scratch.members.resize(first)
        let block     = isLaidOut ? .types.laidOut(plain, outside.rules, outside.rowMajor) : plain
        var type      = block
        var plainType = plain
        var name      = 0_u32
        if .kind() == .Identifier
        {
            name = .tokenValue()
            let start = .at + 1
            .advance()
            type = try .parseArraySuffix(block)
            if type != block
            {
                .at       = start
                plainType = try .parseArraySuffix(plain)
            }
        }

        try .expectToken(.Semicolon)
        let id       = module.addVariable(name, storage, type)
        let variable = module.globalAt(id)
        variable.isBlock = true
        .place(variable, qualifiers)
        if ownsLocations
        {
            variable.location = Unassigned
        }
        else if (storage == .Input or storage == .Output) and
                qualifiers.location == Unassigned and
                not .mapsLocations()
        {
            fail .nameError(line, blockName, "SPIR-V requires location for user input/output")
        }

        var access = qualifiers.access()
        if storage == .TaskPayloadWorkgroupEXT and module.stage == .Mesh
        {
            access |= .ReadOnly
        }

        if name
        {
            try .declareGlobal({
                kind: .Variable,
                storage: storage,
                access: access,
                name: name,
                type: plainType,
                id: id,
                order: .at},
                               line)
            return
        }

        for index in .types.get(plain).length
        {
            let member = deref .types.member(plain, index)
            try .declareGlobal({
                kind: .BlockMember,
                storage: storage,
                access: access | accessOf(member.flags),
                name: member.name,
                type: member.type,
                id: id,
                index: index,
                order: .at},
                               line)
        }
    }

    // Gives each member of an interface block its location when one states its own, and returns
    // whether that is the case. Otherwise the block has the location.
    private mtd const placeMembers(members: [..] TypeMember, blockLocation: u32)->bool
    {
        var isStated = false
        for member in members where member.location != Unassigned
        {
            isStated = true
        }

        if not isStated
        {
            return false
        }

        var next = blockLocation == Unassigned ? 0 : blockLocation
        for ref member in members
        {
            if member.location == Unassigned
            {
                member.location = next
            }

            next = member.location + .types.locationCount(member.type)
        }

        return true
    }

    // Reads a new declaration of a built-in variable: it can state its size and add qualifiers.
    private mtd redeclareBuiltin(qualifiers: Qualifiers, name: NameId, type: TypeId, line: u32) fail
    {
        let declaration = .unit.globals.latest(name)
        if not declaration
        {
            fail .nameError(line, name, "identifiers starting with \"gl_\" are reserved")
        }

        let isInput = .unit.module.stage == .Fragment and qualifiers.storage == .In
        if isInput and not (qualifiers.flags & .Flat) and .needsFlat(type)
        {
            fail .nameError(line, name, "must be qualified as flat in")
        }

        .qualify(declaration, qualifiers)
        if .types.get(declaration.type).kind != .RuntimeArray or .types.get(type).kind != .Array
        {
            return
        }

        declaration.type = type
        if declaration.kind == .BlockMember
        {
            .blockMember(declaration).type = type
        }
        else if declaration.kind == .Variable
        {
            .unit.module.retype(declaration.id, type)
        }
    }

    // Reads a new declaration of `gl_PerVertex` or one of its peers, which chooses the members of
    // the block and their sizes.
    private mtd redeclareBuiltinBlock(blockName: NameId, qualifiers: Qualifiers) fail
    {
        let line  = .line()
        let first = .scratch.members.count
        try .parseMembers(qualifiers)
        defer .scratch.members.resize(first)

        // This member needs `GL_EXT_fragment_shading_rate`, which is not supported. As in glslang, a
        // block can name it without the extension and it is left out. That loses nothing: any use
        // of the member is an error.
        const IgnoredMember = "gl_PrimitiveShadingRateEXT"
        var kept = first
        for index in first until .scratch.members.count
        {
            let member = deref ref .scratch.members[index]
            if .unit.stream.names.text(member.name) != IgnoredMember
            {
                .scratch.members[kept] = member
                kept += 1
            }
        }

        .scratch.members.resize(kept)
        let members = .scratch.membersFrom(first)
        let named   = .kind() == .Identifier
        let place   = .unit.globals.latest(named ? .tokenValue() : members[0].name)
        if not place or place.kind != (named ? DeclarationKind.Variable : DeclarationKind.BlockMember)
        {
            fail .nameError(line, blockName, "cannot redeclare this block")
        }

        let id     = place.id
        let module = .unit.module
        let old    = module.globalAt(id).type
        let block  = .types.get(old).kind == .Struct ? old : .types.get(old).element
        for ref member in members
        {
            var isKnown = false
            for index in .types.get(block).length
            {
                let original = .types.member(block, index)
                if original.name == member.name
                {
                    member.builtIn = original.builtIn
                    member.flags   |= original.flags
                    isKnown        = true
                }
            }

            if not isKnown
            {
                fail .unknownName(line, member.name, "not a member of this block")
            }
        }

        // The members the shader leaves out exist no more.
        if not named
        {
            for index in .types.get(block).length
            {
                .unit.globals.heads[.types.member(block, index).name] = 0
            }
        }

        var type = .types.structType(blockName, members, isBlock: true)
        if named
        {
            .advance()
            type = try .parseArraySuffix(type)
        }

        try .expectToken(.Semicolon)
        module.retype(id, type)
        if named
        {
            place.type = type
            return
        }

        let storage = module.globalAt(id).storage
        var access: AccessFlags
        if storage == .Input
        {
            access = .ReadOnly
        }

        for member, index in members
        {
            .unit.globals.add({
                kind: .BlockMember,
                storage: storage,
                access: access,
                name: member.name,
                type: member.type,
                id: id,
                index: cast(u32, index)})
        }
    }

    // Reads the header of a function, then skips its body.
    private mtd parseFunction(returnType: TypeId) fail
    {
        let name = .tokenValue()
        let line = .line()
        .advance()
        .advance()

        let declared   = .unit.globals
        let module     = .unit.module
        let parameters = ref .scratch.parameters
        parameters.clear()
        try .parseParameters()
        try .expectToken(.RightParen)

        // A prototype and its definition are one function.
        var place    = Swag.U32.Max
        let previous = declared.latest(name)
        if previous and previous.kind != .Function
        {
            fail .nameError(line, name, "redefinition")
        }

        var next = declared.heads[name]
        while next
        {
            let candidate = ref declared.functions[declared.entries[next - 1].index]
            if .hasParameters(candidate, parameters.toSlice())
            {
                place = declared.entries[next - 1].index
                if candidate.returnType != returnType
                {
                    fail .nameError(line, name, "overloaded functions must have the same return type")
                }
            }

            next = declared.entries[next - 1].next
        }

        if place == Swag.U32.Max
        {
            place = try .addFunction(name, returnType, line)
        }

        if .accept(.Semicolon)
        {
            return
        }

        if .kind() != .LeftBrace
        {
            fail .unexpected(.LeftBrace)
        }

        let symbol = ref declared.functions[place]
        if symbol.bodyBegin
        {
            fail .nameError(line, name, "function already has a body")
        }

        // The definition names the parameters.
        for parameter, index in deref parameters
        {
            declared.parameters[symbol.first + index] = parameter
        }

        symbol.bodyBegin = .at
        symbol.bodyEnd   = .tokenValue()
        .at = .tokenValue() + 1
        if .unit.stream.names.text(name) == .unit.source.entryPoint
        {
            if symbol.count
            {
                fail .nameError(line, name, "function cannot take any parameter(s)")
            }

            if returnType != TypeVoid
            {
                fail .nameError(line, name, "entry point cannot return a value")
            }

            module.layout.entry  = symbol.globalId
            module.entryFunction = symbol.function
        }
    }

    private mtd const hasParameters(symbol: *const FunctionSymbol, parameters: [..] const Parameter)->bool
    {
        if symbol.count != parameters.count
        {
            return false
        }

        for parameter, index in parameters where .unit.globals.parameters[symbol.first + index].type != parameter.type
        {
            return false
        }

        return true
    }

    // Reads the parameters of a function on `scratch.parameters`.
    private mtd parseParameters() fail
    {
        let parameters = ref .scratch.parameters
        if .kind() == .RightParen
        {
            return
        }

        if .kind() == .TypeName and wordOf(.tokenValue()) == .T_void and .kindAt(1) == .RightParen
        {
            .advance()
            return
        }

        while true
        {
            let qualifiers = try .parseQualifiers()
            var parameter: Parameter
            parameter.type = try .parseType()
            let line = .line()
            if .kind() == .Identifier
            {
                parameter.name = .tokenValue()
                .advance()
                parameter.type = try .parseArraySuffix(parameter.type)
            }

            if parameter.type == TypeVoid
            {
                fail .error(line, "illegal use of type 'void'")
            }

            parameter.access = accessOf(qualifiers.flags)
            switch qualifiers.storage
            {
            case .None, .In: parameter.mode = .In
            case .Const:     parameter.mode = .ConstIn
            case .Out:       parameter.mode = .Out
            case .InOut:     parameter.mode = .InOut
            default:         fail .error(line, "storage qualifier not allowed on a function parameter")
            }

            if .types.isOpaque(parameter.type)
            {
                parameter.mode = .Pointer
            }

            if qualifiers.isPrecise
            {
                parameter.access |= .Precise
            }

            parameters.add(parameter)
            if not .accept(.Comma)
            {
                break
            }
        }
    }

    // Adds the function of the parameters read last, and returns its place in [[Scope.functions]].
    private mtd addFunction(name: NameId, returnType: TypeId, line: u32)->u32 fail
    {
        let declared = .unit.globals
        let module   = .unit.module
        let types    = ref .scratch.types
        types.clear()
        for parameter in .scratch.parameters
        {
            switch parameter.mode
            {
            case .In, .ConstIn:
                types.add(parameter.type)

            case .Out, .InOut:
                types.add(.types.pointer(.Function, parameter.type))

            case .Pointer:
                let isQuery = .types.get(parameter.type).kind == .RayQuery
                types.add(.types.pointer(isQuery ? .Function : .UniformConstant, parameter.type))
            }
        }

        let function = module.addFunction()
        let place    = cast(u32, declared.functions.count)
        let id       = module.addGlobal({kind: .Function, name: name, index: function})
        declared.functions.add({
            name: name,
            returnType: returnType,
            first: cast(u32, declared.parameters.count),
            count: cast(u32, types.count),
            function: function,
            globalId: id,
            order: .at})
        declared.parameters.add(.scratch.parameters.toSlice())
        with ref module.functions[function]
        {
            .name       = name
            .globalId   = id
            .returnType = returnType
            .type       = me.types.function(returnType, types.toSlice())
        }

        try .declareGlobal({kind: .Function, name: name, type: returnType, id: id, index: place, order: .at}, line)
        return place
    }

    // Completes what depends on the layout of the whole stage.
    private mtd finishDeclarations() fail
    {
        let module = .unit.module
        if module.layout.entry == NoRef
        {
            fail .error(.line(), "Missing entry point: Each stage requires one entry point")
        }

        if module.stage == .Mesh
        {
            try checkPrimitiveIndices(.unit)
        }

        .sizeStageArrays()
        try .addExecutionModes()
    }

    // Gives a size to the unsized arrays that hold one element for each vertex or primitive.
    private mtd sizeStageArrays()
    {
        const MaxPatchVertices = 32_u32
        let module = .unit.module
        let layout = ref module.layout
        for index in module.globals.count
        {
            let variable = deref ref module.globals[index]
            if variable.kind != .Variable or
               .types.get(variable.type).kind != .RuntimeArray or
               variable.flags & .Patch
            {
                continue
            }

            var length = 0_u32
            if variable.storage == .Input
            {
                switch module.stage
                {
                case .Geometry: length = primitiveVertices(layout.inputPrimitive)
                case .TessellationControl, .TessellationEvaluation: length = MaxPatchVertices
                default:        break
                }
            }
            else if variable.storage == .Output
            {
                switch module.stage
                {
                case .TessellationControl: length = layout.vertices
                case .Mesh: length = .isPerPrimitive(variable) ? layout.primitives : layout.vertices
                default:    break
                }
            }

            if not length
            {
                continue
            }

            let type = .types.array(.types.get(variable.type).element, length)
            let id   = RefGlobal | cast(u32, index)
            module.retype(id, type)
            for ref declaration in .unit.globals.entries where declaration.id == id and declaration.kind == .Variable
            {
                declaration.type = type
            }
        }
    }

    private mtd const isPerPrimitive(variable: Global)->bool
    {
        let element = .types.get(variable.type).element
        if .types.get(element).kind == .Struct and .types.member(element, 0).flags & .PerPrimitive
        {
            return true
        }

        return variable.flags & .PerPrimitive != 0 or
               variable.builtIn == cast(u32, SpvBuiltIn.PrimitivePointIndicesEXT) or
               variable.builtIn == cast(u32, SpvBuiltIn.PrimitiveLineIndicesEXT) or
               variable.builtIn == cast(u32, SpvBuiltIn.PrimitiveTriangleIndicesEXT)
    }

    // Returns the constant of the local size along `axis`.
    private mtd localSize(axis: u32)->Ref
    {
        let layout = ref .unit.module.layout
        let specId = layout.localSizeIds[axis]
        return specId != Unassigned
               ? .constants.specialization(TypeUInt, specId, layout.localSize[axis])
               : .constants.u32Constant(layout.localSize[axis])
    }

    private mtd declareWorkGroupSize()
    {
        let name = cast(u32, Word.V_gl_WorkGroupSize)
        let size = .unit.globals.latest(name)
        if size and size.kind == .Constant
        {
            // The value is known from the first `layout(...) in;` on; only the last one is written.
            if size.id == NoRef
            {
                size.order = .at
            }

            size.id = .constants.composite(TypeTable.vectorType(.UInt, 3), [.localSize(0), .localSize(1), .localSize(2)])
            if .unit.module.names.count and .unit.module.names.back().id == size.id
            {
                return
            }

            .unit.module.names.add({id: size.id, name: name})
            .unit.module.decorations.add({
                target: size.id,
                kind: SpvDecoration.BuiltIn,
                operand: cast(u32, SpvBuiltIn.WorkgroupSize),
                hasOperand: true})
        }
    }

    // Adds the execution modes that the layout of the stage states.
    private mtd addExecutionModes() fail
    {
        let module = .unit.module
        let layout = ref module.layout
        let modes  = ref module.executionModes
        let entry  = layout.entry

        func mode(modes: *WordBuffer, entry: Ref, value: SpvExecutionMode)
        {
            modes.add(.ExecutionMode, entry, cast(u32, value))
        }

        func mode(modes: *WordBuffer, entry: Ref, value: SpvExecutionMode, operand: u32)
        {
            modes.add(.ExecutionMode, entry, cast(u32, value), operand)
        }

        if module.stage == .Compute or module.stage == .Task or module.stage == .Mesh
        {
            // glslang states the size of the mesh stages by ids, whether a specialization changes it or not.
            let hasIds = layout.localSizeIds[0] & layout.localSizeIds[1] & layout.localSizeIds[2] != Unassigned
            if hasIds or module.stage != .Compute
            {
                modes.addList(.ExecutionModeId,
                              [entry, cast(u32, SpvExecutionMode.LocalSizeId)],
                              [.localSize(0), .localSize(1), .localSize(2)])
            }
            else
            {
                modes.addList(.ExecutionMode,
                              [entry, cast(u32, SpvExecutionMode.LocalSize)],
                              [layout.localSize[0], layout.localSize[1], layout.localSize[2]])
            }
        }

        switch module.stage
        {
        case .Vertex, .Compute, .Task:
            break

        case .TessellationControl:
            if not layout.hasVertices
            {
                fail .error(.line(), "At least one shader must specify an output layout(vertices=...)")
            }

            mode(modes, entry, .OutputVertices, layout.vertices)

        case .TessellationEvaluation:
            switch layout.inputPrimitive
            {
            case .L_triangles: mode(modes, entry, .Triangles)
            case .L_quads:     mode(modes, entry, .Quads)
            case .L_isolines:  mode(modes, entry, .Isolines)
            default:           fail .error(.line(), "At least one shader must specify an input layout primitive")
            }

            switch layout.spacing
            {
            case .L_fractional_even_spacing: mode(modes, entry, .SpacingFractionalEven)
            case .L_fractional_odd_spacing:  mode(modes, entry, .SpacingFractionalOdd)
            default: mode(modes, entry, .SpacingEqual)
            }

            mode(modes, entry, layout.vertexOrder == .L_cw ? .VertexOrderCw : .VertexOrderCcw)
            if layout.pointMode
            {
                mode(modes, entry, .PointMode)
            }

        case .Geometry:
            switch layout.inputPrimitive
            {
            case .L_points:              mode(modes, entry, .InputPoints)
            case .L_lines:               mode(modes, entry, .InputLines)
            case .L_lines_adjacency:     mode(modes, entry, .InputLinesAdjacency)
            case .L_triangles:           mode(modes, entry, .Triangles)
            case .L_triangles_adjacency: mode(modes, entry, .InputTrianglesAdjacency)
            default:                     fail .error(.line(), "At least one shader must specify an input layout primitive")
            }

            mode(modes, entry, .Invocations, layout.invocations)
            switch layout.outputPrimitive
            {
            case .L_points:         mode(modes, entry, .OutputPoints)
            case .L_line_strip:     mode(modes, entry, .OutputLineStrip)
            case .L_triangle_strip: mode(modes, entry, .OutputTriangleStrip)
            default:                fail .error(.line(), "At least one shader must specify an output layout primitive")
            }

            if not layout.hasVertices
            {
                fail .error(.line(), "At least one shader must specify a layout(max_vertices = value)")
            }

            mode(modes, entry, .OutputVertices, layout.vertices)

        case .Fragment:
            mode(modes, entry, layout.pixelCenterInteger ? .PixelCenterInteger : .OriginUpperLeft)
            if layout.pixelCenterInteger
            {
                mode(modes, entry, .OriginUpperLeft)
            }

            if layout.earlyFragmentTests
            {
                mode(modes, entry, .EarlyFragmentTests)
            }

            if layout.postDepthCoverage
            {
                mode(modes, entry, .PostDepthCoverage)
            }

        case .Mesh:
            mode(modes, entry, .OutputVertices, layout.vertices)
            mode(modes, entry, .OutputPrimitivesEXT, layout.primitives)
            switch layout.outputPrimitive
            {
            case .L_points:    mode(modes, entry, .OutputPoints)
            case .L_lines:     mode(modes, entry, .OutputLinesEXT)
            case .L_triangles: mode(modes, entry, .OutputTrianglesEXT)
            default:           fail .error(.line(), "At least one shader must specify an output layout primitive")
            }
        }
    }
}

#[Swag.Inline]
private func isBuiltinVariable(name: NameId)->bool
{
    return name >= cast(u32, Word.V_gl_VertexIndex) and name < cast(u32, Word.C_gl_RayFlagsNoneEXT)
}

// Returns the vertices of the input primitive of a geometry shader.
private func primitiveVertices(primitive: Word)->u32
{
    switch primitive
    {
    case .L_points:              return 1
    case .L_lines:               return 2
    case .L_triangles:           return 3
    case .L_lines_adjacency:     return 4
    case .L_triangles_adjacency: return 6
    default:                     return 0
    }
}

// The qualifiers of the memory of a buffer, which mean nothing for a block nobody writes.
private const MemoryFlags = MemberFlags.Coherent | .Volatile | .Restrict | .ReadOnly | .WriteOnly

private enum NumberClass: u8
{
    Float
    Signed
    Unsigned
}

private func scalarClass(scalar: Scalar)->NumberClass
{
    switch scalar
    {
    case .Int, .Int8, .Int16, .Int64:     return .Signed
    case .UInt, .UInt8, .UInt16, .UInt64: return .Unsigned
    default: return .Float
    }
}

private func formatClass(format: SpvImageFormat)->NumberClass
{
    switch format
    {
    case .Rgba32i, .Rgba16i, .Rgba8i, .R32i, .Rg32i, .Rg16i, .Rg8i, .R16i, .R8i, .R64i: return .Signed

    case .Rgba32ui, .Rgba16ui, .Rgba8ui, .R32ui, .Rgb10a2ui,
         .Rg32ui, .Rg16ui, .Rg8ui, .R16ui, .R8ui, .R64ui:
        return .Unsigned

    default: return .Float
    }
}
