#global internal
#global namespace Vulkan.Shader.Glsl

using Core, Math

// Where a declaration puts what it declares.
enum StorageQualifier: u8
{
    None
    Const
    In
    Out
    InOut
    Uniform
    Buffer
    Shared
    TaskPayload
}

// The qualifiers that precede a type, a block or a `;`. A number the shader does not state is
// [[Unassigned]].
struct Qualifiers
{
    storage:         StorageQualifier
    rules:           LayoutRules
    isPushConstant:  bool
    isPrecise:       bool
    isNonUniform:    bool
    isEmpty:         bool = true     // Not one qualifier was there.
    flags:           MemberFlags
    format:          SpvImageFormat
    primitive:       Word     // Layout word of the primitives of a stage, or `None`.
    line:            u32
    set:             u32  = Unassigned
    binding:         u32  = Unassigned
    location:        u32  = Unassigned
    component:       u32  = Unassigned
    blendIndex:      u32  = Unassigned
    offset:          u32  = Unassigned
    alignment:       u32  = Unassigned
    constantId:      u32  = Unassigned
    inputAttachment: u32  = Unassigned
}

impl Qualifiers
{
    #[Swag.Inline]
    mtd const isConst()->bool => .storage == .Const

    // Returns what the qualifiers let an expression do.
    mtd const access()->AccessFlags
    {
        var result = accessOf(.flags)
        if .storage == .Const or .storage == .Uniform or .storage == .In
        {
            result |= .ReadOnly
        }

        if .isPrecise
        {
            result |= .Precise
        }

        if .isNonUniform
        {
            result |= .NonUniform
        }

        return result
    }
}

private struct FlagAccess
{
    member: MemberFlags
    access: AccessFlags
}

// Returns what member qualifiers let an expression do.
func accessOf(flags: MemberFlags)->AccessFlags
{
    const Pairs: [?] FlagAccess = [
        {.ReadOnly,  .ReadOnly},
        {.WriteOnly, .WriteOnly},
        {.Coherent,  .Coherent},
        {.Volatile,  .Volatile},
        {.Restrict,  .Restrict}]

    var result: AccessFlags
    for pair in Pairs where flags & pair.member != 0
    {
        result |= pair.access
    }

    return result
}

// Storage the parser of types reuses. Nested structs stack their members in one array.
struct ParserStorage
{
    members:    Array!{TypeMember}
    parameters: Array!{Parameter}
    types:      Array!{TypeId}
    locations:  Array!{LocationRange}     // The locations the shader states.
}

// Locations of an input or an output that the shader states.
struct LocationRange
{
    storage:    SpvStorage
    blendIndex: u32
    first:      u32
    end:        u32
    components: u32     // One bit for each component.
}

impl ParserStorage
{
    // Returns the members stacked from place `first` on.
    mtd membersFrom(first: u64)->[..] TypeMember
    {
        return Swag.makeSlice(.members.storage() + first, .members.count - first)
    }
}

// The layout words: those that take a value, those that stand alone, and the image formats, which
// follow [[SpvImageFormat]].
private const FirstNumberedLayout = cast(u32, Word.L_location)
private const FirstPlainLayout    = cast(u32, Word.L_std140)
private const FirstFormatLayout   = cast(u32, Word.L_rgba32f)
private const EndLayout           = cast(u32, Word.L_r64i) + 1

// The value of `gl_MaxComputeWorkGroupSize`.
private const MaxWorkGroupSize: [3] u32 = [1024, 1024, 64]

impl Body
{
    // Returns whether the current token starts a type.
    mtd const isTypeStart()->bool
    {
        switch .kind()
        {
        case .TypeName:
            return true

        case .Keyword:
            return wordOf(.tokenValue()) == .K_struct

        case .Identifier:
            let declaration = .find(.tokenValue())
            return declaration != null and declaration.kind == .Struct

        default:
            return false
        }
    }

    // Reads what follows `precision`. Every number of a Vulkan shader has the same.
    mtd parsePrecision() fail
        where ends any TypeTable.types
    {
        let precision = wordOf(.tokenValue())
        if .kind() != .Keyword or (precision != .K_lowp and precision != .K_mediump and precision != .K_highp)
        {
            fail .unexpected()
        }

        .advance()
        discard try .parseType()
        try .expectToken(.Semicolon)
    }

    // Returns whether the current token is a qualifier.
    #[Swag.Inline]
    mtd const isQualifierStart()->bool
    {
        return .kind() == .Keyword and
               QualifierWords[.tokenValue() >> 6] & (1_u64 << (.tokenValue() & 63)) != 0 and
               (.tokenValue() != cast(u32, Word.K_nonuniformEXT) or .kindAt(1) != .LeftParen)
    }

    // Reads the qualifiers before a declaration, none included.
    mtd parseQualifiers()->Qualifiers fail
    {
        var result: #returntype
        result.line = .line()
        while .isQualifierStart()
        {
            let word = wordOf(.tokenValue())
            result.isEmpty = false
            .advance()
            switch word
            {
            case .K_layout:
                try .parseLayout(ref result)

            case .K_const:
                try .setStorage(ref result, .Const)

            case .K_in:
                try .setStorage(ref result, .In)

            case .K_out:
                try .setStorage(ref result, .Out)

            case .K_inout:
                try .setStorage(ref result, .InOut)

            case .K_uniform:
                try .setStorage(ref result, .Uniform)

            case .K_buffer:
                try .setStorage(ref result, .Buffer)

            case .K_shared:
                try .setStorage(ref result, .Shared)

            case .K_taskPayloadSharedEXT:
                try .setStorage(ref result, .TaskPayload)

            case .K_centroid:
                result.flags |= .Centroid

            case .K_sample:
                result.flags |= .Sample

            case .K_patch:
                result.flags |= .Patch

            case .K_flat:
                result.flags |= .Flat

            case .K_noperspective:
                result.flags |= .NoPerspective

            case .K_invariant:
                result.flags |= .Invariant

            case .K_perprimitiveEXT:
                result.flags |= .PerPrimitive

            case .K_restrict:
                result.flags |= .Restrict

            case .K_readonly:
                result.flags |= .ReadOnly

            case .K_writeonly:
                result.flags |= .WriteOnly

            case .K_volatile:
                result.flags |= MemberFlags.Volatile | .Coherent

            case .K_precise:
                result.isPrecise = true

            case .K_nonuniformEXT:
                result.isNonUniform = true

            case .K_coherent, .K_devicecoherent, .K_queuefamilycoherent,
                 .K_workgroupcoherent, .K_subgroupcoherent:
                result.flags |= .Coherent

            default:
                break     // `smooth` is the default, and precisions have no effect.
            }
        }

        return result
    }

    private mtd setStorage(qualifiers: *Qualifiers, storage: StorageQualifier) fail
    {
        // `const in` is an `in` parameter that the function does not write.
        if qualifiers.storage == .Const and storage == .In
        {
            return
        }

        if qualifiers.storage != .None
        {
            fail .error(qualifiers.line, "too many storage qualifiers")
        }

        qualifiers.storage = storage
    }

    // Reads what follows `layout`. Layouts of the whole stage go to [[ShaderModule.layout]].
    private mtd parseLayout(qualifiers: *Qualifiers) fail
    {
        try .expectToken(.LeftParen)
        while true
        {
            let word = .tokenValue()
            let line = .line()
            if .kind() == .Keyword and wordOf(word) == .K_shared
            {
                .advance()
            }
            else if .kind() != .Identifier
            {
                fail .unexpected(.Identifier)
            }
            else if word >= FirstNumberedLayout and word < FirstPlainLayout
            {
                .advance()
                try .expectToken(.Equal)
                try .setNumberedLayout(qualifiers, word, line)
            }
            else if word >= FirstPlainLayout and word < FirstFormatLayout
            {
                .advance()
                .setPlainLayout(qualifiers, word)
            }
            else if word >= FirstFormatLayout and word < EndLayout
            {
                .advance()
                qualifiers.format = imageFormatOf(word - FirstFormatLayout + 1)
            }
            else
            {
                fail .unknownName(line, word, "there is no such layout identifier for this stage taking an assigned value")
            }

            if not .accept(.Comma)
            {
                break
            }
        }

        try .expectToken(.RightParen)
    }

    // Returns whether the stage has the layout `word`.
    private mtd const isStageLayout(word: Word)->bool
    {
        let stage = .unit.module.stage
        switch word
        {
        case .L_local_size_x, .L_local_size_y, .L_local_size_z,
             .L_local_size_x_id, .L_local_size_y_id, .L_local_size_z_id:
            return stage == .Compute or stage == .Task or stage == .Mesh

        case .L_vertices:       return stage == .TessellationControl
        case .L_max_vertices:   return stage == .Geometry or stage == .Mesh
        case .L_max_primitives: return stage == .Mesh
        case .L_invocations:    return stage == .Geometry
        default: return true
        }
    }

    // Reads the value of the layout `word`, a constant expression.
    private mtd setNumberedLayout(qualifiers: *Qualifiers, word, line: u32) fail
    {
        let value  = try .parseConstantInt()
        let layout = ref .unit.module.layout
        if not .isStageLayout(wordOf(word))
        {
            fail .unknownName(line, word, "there is no such layout identifier for this stage taking an assigned value")
        }

        switch wordOf(word)
        {
        case .L_location:
            qualifiers.location = value

        case .L_component:
            qualifiers.component = value

        case .L_index:
            qualifiers.blendIndex = value

        case .L_binding:
            qualifiers.binding = value

        case .L_set:
            qualifiers.set = value

        case .L_offset:
            qualifiers.offset = value

        case .L_align:
            qualifiers.alignment = value

        case .L_constant_id:
            qualifiers.constantId = value

        case .L_input_attachment_index:
            qualifiers.inputAttachment = value

        case .L_local_size_x,
             .L_local_size_y,
             .L_local_size_z:
            let axis = word - cast(u32, Word.L_local_size_x)
            if not value
            {
                fail .nameError(line, word, "must be at least 1")
            }

            if value > MaxWorkGroupSize[axis]
            {
                fail .nameError(line, word, "too large; see gl_MaxComputeWorkGroupSize")
            }

            if layout.statedSizes & (1_u32 << axis) and layout.localSize[axis] != value
            {
                fail .nameError(line, word, "cannot change previously set size")
            }

            layout.statedSizes     |= 1_u32 << axis
            layout.localSize[axis] = value

        case .L_local_size_x_id,
             .L_local_size_y_id,
             .L_local_size_z_id:
            layout.localSizeIds[word - cast(u32, Word.L_local_size_x_id)] = value

        case .L_vertices, .L_max_vertices:
            layout.vertices    = value
            layout.hasVertices = true

        case .L_max_primitives:
            layout.primitives = value

        case .L_invocations:
            layout.invocations = value

        default:
            fail .nameError(line, word, "not supported: transform feedback and geometry streams")
        }
    }

    private mtd setPlainLayout(qualifiers: *Qualifiers, word: u32)
    {
        let layout = ref .unit.module.layout
        switch wordOf(word)
        {
        case .L_std140:
            qualifiers.rules = .Std140

        case .L_std430:
            qualifiers.rules = .Std430

        case .L_scalar:
            qualifiers.rules = .Scalar

        case .L_packed:
            break

        case .L_row_major:
            qualifiers.flags = (qualifiers.flags & ~MemberFlags.ColumnMajor) | .RowMajor

        case .L_column_major:
            qualifiers.flags = (qualifiers.flags & ~MemberFlags.RowMajor) | .ColumnMajor

        case .L_push_constant:
            qualifiers.isPushConstant = true

        case .L_early_fragment_tests:
            layout.earlyFragmentTests = true

        case .L_post_depth_coverage:
            layout.postDepthCoverage = true

        case .L_pixel_center_integer:
            layout.pixelCenterInteger = true

        case .L_origin_upper_left:
            break     // The origin of every Vulkan shader.

        case .L_depth_any,
             .L_depth_greater,
             .L_depth_less,
             .L_depth_unchanged:
            layout.depth = wordOf(word)

        case .L_equal_spacing,
             .L_fractional_even_spacing,
             .L_fractional_odd_spacing:
            layout.spacing = wordOf(word)

        case .L_cw, .L_ccw:
            layout.vertexOrder = wordOf(word)

        case .L_point_mode:
            layout.pointMode = true

        default:
            qualifiers.primitive = wordOf(word)
        }
    }

    // Reads a type and the array sizes that follow it, before the name it declares.
    mtd parseType()->TypeId fail
        where ends any TypeTable.types
    {
        var result: TypeId
        switch .kind()
        {
        case .TypeName:
            result = .types.wordType(.tokenValue())
            if not result
            {
                fail .nameError(.line(), .tokenValue(), "not a type of GLSL for Vulkan")
            }

            .advance()

        case .Keyword:
            if wordOf(.tokenValue()) != .K_struct
            {
                fail .unexpected()
            }

            .advance()
            result = try .parseStruct()

        case .Identifier:
            let declaration = .find(.tokenValue())
            if not declaration
            {
                fail .unknownName(.line(), .tokenValue())
            }

            if declaration.kind != .Struct
            {
                fail .unexpected()
            }

            result = declaration.type
            .advance()

        default:
            fail .unexpected()
        }

        return .kind() == .LeftBracket ? try .parseArraySuffix(result) : result
    }

    // Reads the array sizes that follow a type or a declared name, and returns the array of `type`
    // they make, or `type` itself. `[]` makes a [[TypeKind.RuntimeArray]].
    mtd parseArraySuffix(type: TypeId)->TypeId fail
    {
        if not .accept(.LeftBracket)
        {
            return type
        }

        const Weight = 4_u32
        try .enter(Weight)
        defer .depth -= Weight

        // The first size is the outermost: `float a[2][3]` holds two arrays of three.
        if .accept(.RightBracket)
        {
            return try .checkNesting(.types.runtimeArray(try .parseArraySuffix(type)))
        }

        let line   = .line()
        var length = 0_u32
        var sizeId = NoRef
        if .kind() == .IntLiteral and .kindAt(1) == .RightBracket
        {
            length = .tokenValue()
            .advance()
        }
        else
        {
            let size = try .parseConstant(TypeUInt)
            length = .constants.get(size).low
            if .constants.isSpecialization(size)
            {
                sizeId = size
                length = Math.max(length, 1_u32)
            }
        }

        try .expectToken(.RightBracket)
        if length == 0 or length > cast(u32, Swag.S32.Max)
        {
            fail .error(line, "array size must be a positive integer")
        }

        return try .checkNesting(.types.array(try .parseArraySuffix(type), length, sizeId))
    }

    // Returns `type`, unless it nests more arrays and structs than the recursion over types allows.
    private mtd checkNesting(type: TypeId)->TypeId fail
    {
        const MaxNesting = 128_u32
        if .types.get(type).nesting > MaxNesting
        {
            fail .error(.line(), "type nested too deeply")
        }

        return type
    }

    // Reads a struct after its keyword, and declares its name when it has one.
    private mtd parseStruct()->TypeId fail
    {
        const Weight = 4_u32
        try .enter(Weight)
        defer .depth -= Weight

        var name = 0_u32
        let line = .line()
        if .kind() == .Identifier
        {
            name = .tokenValue()
            .advance()
        }

        let first = .scratch.members.count
        let noDefaults: Qualifiers
        try .parseMembers(noDefaults)
        let type = try .checkNesting(.types.structType(name, .scratch.membersFrom(first)))
        .scratch.members.resize(first)
        if name
        {
            let declaration = Declaration{kind: .Struct, name: name, type: type, order: .at}
            if .isGlobal
            {
                try .declareGlobal(declaration, line)
            }
            else
            {
                try .declareLocal(declaration)
            }
        }

        return type
    }

    // Reads the members of a struct or a block between braces, and stacks them on
    // `scratch.members`. A block passes its qualifiers, which its members share.
    mtd parseMembers(shared: Qualifiers) fail
        where ends .scratch.members
        where ends any TypeTable.types
    {
        try .expectToken(.LeftBrace)
        if .kind() == .RightBrace
        {
            fail .unexpected()
        }

        let first = .scratch.members.count
        while not .accept(.RightBrace)
        {
            let qualifiers = try .parseQualifiers()
            let base       = try .parseType()
            while true
            {
                if .kind() != .Identifier
                {
                    fail .unexpected(.Identifier)
                }

                let name = .tokenValue()
                let line = .line()
                .advance()
                for member in .scratch.membersFrom(first) where member.name == name
                {
                    fail .nameError(line, name, "duplicate member name")
                }

                var member: TypeMember
                member.name      = name
                member.type      = try .parseArraySuffix(base)
                member.flags     = joinFlags(shared.flags, qualifiers.flags)
                member.offset    = qualifiers.offset
                member.alignment = qualifiers.alignment != Unassigned ? qualifiers.alignment : 0
                member.location  = qualifiers.location
                member.component = qualifiers.component
                if member.type == TypeVoid
                {
                    fail .nameError(line, name, "illegal use of type 'void'")
                }

                .scratch.members.add(member)
                if not .accept(.Comma)
                {
                    break
                }
            }

            try .expectToken(.Semicolon)
        }
    }
}

#[Swag.Inline]
{
    // Returns the word of a [[NameId]] of the language.
    func wordOf(name: NameId)->Word => deref cast(*const Word, ref name)

    private func imageFormatOf(value: u32)->SpvImageFormat => deref cast(*const SpvImageFormat, ref value)
}

// Returns the qualifiers of a member of a block: its own matrix order wins.
private func joinFlags(shared, own: MemberFlags)->MemberFlags
{
    const Orders = MemberFlags.RowMajor | .ColumnMajor
    return own & Orders != 0 ? (shared & ~Orders) | own : shared | own
}

// One bit for each keyword that can precede a type.
private const QualifierWords = #run
{
    let words = [
        Word.K_layout, .K_const, .K_in, .K_out, .K_inout, .K_uniform, .K_buffer, .K_shared,
        .K_taskPayloadSharedEXT, .K_centroid, .K_sample, .K_patch, .K_flat, .K_smooth,
        .K_noperspective, .K_invariant, .K_precise, .K_perprimitiveEXT, .K_restrict, .K_readonly,
        .K_writeonly, .K_volatile, .K_coherent, .K_devicecoherent, .K_queuefamilycoherent,
        .K_workgroupcoherent, .K_subgroupcoherent, .K_nonprivate, .K_shadercallcoherent, .K_lowp,
        .K_mediump, .K_highp, .K_nonuniformEXT]
    var result: [2] u64
    for word in words
    {
        result[cast(u32, word) >> 6] |= 1_u64 << (cast(u32, word) & 63)
    }

    return result
}
