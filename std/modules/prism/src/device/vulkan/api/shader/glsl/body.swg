#global internal
#global namespace Vulkan.Shader.Glsl

using Core

enum OperandKind: u8
{
    Void      // The result of a call without value.
    Value     // `id` is the value.
    Place     // `id` is a pointer that `indices` lead on from, read and written on demand.
}

// The result of an expression, before it is loaded.
//
// A place gathers the indices of a chain of `.member` and `[index]`, so one access chain reaches
// the end of it, and a pending swizzle, so a write to `v.xz` stores what it must. One component of
// a vector is an index like the others: a place whose `swizzleCount` is zero has an address.
struct Operand
{
    kind:         OperandKind
    swizzleCount: u8     // Components selected, zero without a swizzle.
    access:       AccessFlags
    swizzle:      [4] u8
    storage:      SpvStorage
    type:         TypeId     // Type of the value with the swizzle applied. It has no explicit layout.
    memoryType:   TypeId     // Type the pointer reaches before the swizzle, layout included.
    id:           Ref
    firstIndex:   u32     // Indices of a place, in [[Body.indices]].
    indexCount:   u32
    line:         u32
}

// The tokens and declarations a body reads. Nothing in it changes while bodies compile.
struct Unit
{
    late source:  *const Source
    late stream:  *TokenStream
    late globals: *Scope
    late module:  *ShaderModule
}

// Where `break` and `continue` go.
struct JumpTargets
{
    breakLabel:    Ref
    continueLabel: Ref
    breaks:        bool     // A reachable `break` was compiled.
    continues:     bool     // A reachable `continue` was compiled.
}

// A constant array copied to a variable of the function, so an index that is not constant reaches it.
struct ConstantPlace
{
    constant: Ref
    variable: Ref
}

// Compiles one function body, or one initializer at global scope, to a [[FunctionIr]].
//
// The parser emits instructions as it reads the tokens; there is no syntax tree. Each thread has
// a body of its own and reuses its storage from one function to the next.
//
// Code that no path reaches is parsed and checked like the rest. Its instructions are written
// after `deadCode` and dropped when a reachable block opens.
struct Body
{
    late unit:      *Unit
    late types:     *TypeTable     // The overlay of the body, or the table of the module at global scope.
    late constants: *ConstantTable
    late code:      *FunctionIr
    late tokens:    [*] const Token     // The tokens of the unit.
    at:             u32     // Index of the current token.
    indices:        Array!{Ref}

    // The local names. `heads` holds, by [[NameId]], the place in `locals` of the innermost one plus one.
    locals: Array!{Declaration}
    heads:  Array!{u32}

    // One bit by [[NameId]]: the function may write a variable of that name, or take its address.
    // The other names hold their value and need no variable.
    written: Array!{u64}

    arguments:      Array!{Operand}     // Arguments of the calls being parsed.
    constantPlaces: Array!{ConstantPlace}
    jumps:          JumpTargets
    returnType:     TypeId
    precise:        bool                   // Float operations are decorated `NoContraction`.
    isGlobal:       bool                   // Declarations are read, not a function body.
    depth:          u32                    // How deep the parser is in its own recursion, against `MaxDepth`.
    inSwitch:       bool                   // The statement is directly in a `switch`, where other labels can follow.
    hasReturn:      bool                   // A `return` with a value was compiled.
    scopeBegin:     u32                    // Place in `locals` of the first name of the innermost scope.
    operands:       Array!{Ref}            // Ids of the arguments of the calls being compiled.
    cases:          Array!{SwitchCase}     // Labels of the `switch` statements being compiled.
    chains:         Array!{IfLink}         // The `else if` chains being compiled.
    preciseRoots:   Array!{Ref}            // The values and variables declared `precise`.
    outParameters:  Array!{Ref}            // The pointers of the `out` parameters.
    scratch:        ParserStorage

    block:           Ref      // Label of the current block.
    dead:            bool     // No path reaches the current instruction.
    deadCode:        u64      // Sizes of the function where its dead code begins.
    deadDecorations: u64
    deadCalls:       u64
}

impl Body
{
    // Binds the body to the tables it works on. `code` can change from one function to the next.
    mtd bind(unit: *Unit, types: *TypeTable, constants: *ConstantTable, code: *FunctionIr)
        where .code keeps code
        where .constants keeps constants
        where .tokens keeps unit
        where .types keeps types
        where .unit keeps unit
    {
        .unit      = unit
        .types     = types
        .constants = constants
        .code      = code
        .tokens    = unit.stream.tokens.storage()
        .reset()
    }

    // Counts one more level of recursion, that weighs `weight`. The parser takes at most 600 KB of
    // stack, which the smallest thread that compiles has.
    #[Swag.Inline]
    mtd enter(weight: u32) fail
    {
        const MaxDepth = 512_u32
        .depth += weight
        if .depth > MaxDepth
        {
            fail .error(.line(), "expression or statement nested too deeply")
        }
    }

    // Forgets what the previous function left, even unfinished by an error.
    private mtd reset()
    {
        .scopeBegin = 0
        .closeScope(0)
        .arguments.clear()
        .operands.clear()
        .indices.clear()
        .constantPlaces.clear()
        .cases.clear()
        .chains.clear()
        .preciseRoots.clear()
        .outParameters.clear()
        .jumps     = {}
        .dead      = false
        .inSwitch  = false
        .hasReturn = false
        .depth     = 0
    }

    #[Swag.Inline]
    {
        mtd const kind()->TokenKind => .tokens[.at].kind
        mtd const kindAt(offset: u32)->TokenKind => .tokens[.at + offset].kind
        mtd const tokenValue()->u32 => .tokens[.at].value
        mtd const line()->u32       => .tokens[.at].line
        mtd advance() { .at += 1; }

        // Skips the current token when it is of `kind`.
        mtd accept(kind: TokenKind)->bool
        {
            if .tokens[.at].kind != kind
            {
                return false
            }

            .at += 1
            return true
        }

        // Returns whether the current token is the keyword `word`.
        mtd const isKeyword(word: Word)->bool
        {
            return .tokens[.at].kind == .Keyword and .tokens[.at].value == cast(u32, word)
        }

        // Skips the keyword `word`.
        mtd acceptKeyword(word: Word)->bool
        {
            if not .isKeyword(word)
            {
                return false
            }

            .at += 1
            return true
        }

        // Skips the current token, which must be of `kind`.
        mtd expectToken(kind: TokenKind) fail
        {
            if .tokens[.at].kind != kind
            {
                fail .unexpected(kind)
            }

            .at += 1
        }
    }

    // Returns the error of a line of the shader.
    mtd const error(line: u32, text: string)->CompileError => shaderError(.unit.source, line, text)

    // Returns the error of a name: `'name' : text`.
    mtd const nameError(line: u32, name: NameId, text: string)->CompileError
    {
        return .error(line, Format.toString("'%' : %", .unit.stream.names.text(name), text))
    }

    // Returns the error of a token found where `wanted` must stand.
    mtd const unexpected(wanted: TokenKind)->CompileError
    {
        return .error(.line(),
                      Format.toString("syntax error, unexpected %, expecting %", .tokenText(), tokenKindText(wanted)))
    }

    // Returns the error of a token that cannot stand where it is.
    mtd const unexpected()->CompileError
    {
        if .kind() == .Keyword and unsupportedExtension(.unit.stream.names.text(.tokenValue())).count
        {
            return .unknownName(.line(), .tokenValue())
        }

        return .error(.line(), Format.toString("syntax error, unexpected %", .tokenText()))
    }

    private mtd const tokenText()->String
    {
        switch .kind()
        {
        case .Identifier, .Keyword, .TypeName: return Format.toString("'%'", .unit.stream.names.text(.tokenValue()))
        default: return tokenKindText(.kind())
        }
    }

    // Instructions.
    #[Swag.Inline]
    {
        // Appends an instruction with a result and returns its id.
        mtd emit(op: SpvOp, type: TypeId, a: u32)->Ref
            where ends any FunctionIr.code.words
        {
            let id = .code.newId()
            .code.code.add(op, type, id, a)
            return id
        }

        mtd emit(op: SpvOp, type: TypeId, a, b: u32)->Ref
            where ends any FunctionIr.code.words
        {
            let id = .code.newId()
            .code.code.add(op, type, id, a, b)
            return id
        }

        mtd emit(op: SpvOp, type: TypeId, a, b, c: u32)->Ref
            where ends any FunctionIr.code.words
        {
            let id = .code.newId()
            .code.code.add(op, type, id, a, b, c)
            return id
        }

        mtd emit(op: SpvOp, type: TypeId, operands: [..] const u32)->Ref
            where ends any FunctionIr.code.words
        {
            let id = .code.newId()
            .code.code.addList(op, [type, id], operands)
            return id
        }

        // Appends an instruction without a result.
        mtd emitVoid(op: SpvOp)
            where ends any FunctionIr.code.words
        {
            .code.code.add(op)
        }

        mtd emitVoid(op: SpvOp, operands: [..] const u32)
            where ends any FunctionIr.code.words
        {
            .code.code.addList(op, operands, [])
        }

        mtd decorate(target: Ref, kind: SpvDecoration)
            where ends any FunctionIr.decorations
        {
            .code.decorations.add({target: target, kind: kind})
        }

        // Returns `value` of an `int` constant.
        mtd index(value: u32)->Ref
            where ends any ConstantTable.constants
            where ends any ConstantTable.parts => .constants.s32Constant(cast #bit (s32, value))
    }

    // Appends a float operation, which `precise` keeps from being contracted.
    mtd emitArithmetic(op: SpvOp, type: TypeId, a, b: u32)->Ref
        where ends any FunctionIr.code.words
        where ends any FunctionIr.decorations
    {
        let id = .emit(op, type, a, b)
        if .precise and isFloating(scalarOf(type))
        {
            .decorate(id, .NoContraction)
        }

        return id
    }

    // Blocks.

    // Ends the current block with `op`. What follows is dead until [[openBlock]].
    mtd terminate(op: SpvOp, operands: [..] const u32)
        where ends any FunctionIr.code.words
    {
        .emitVoid(op, operands)
        .markDead()
    }

    mtd branch(label: Ref)
        where ends any FunctionIr.code.words
    {
        .terminate(.Branch, [label])
    }

    // Opens the block `label`. The previous one has ended. A block that no path reaches holds
    // `OpUnreachable`: it exists because a merge instruction names it.
    //
    // Nothing happens inside of dead code: the caller passes `inLiveCode` as false when the
    // statement the block belongs to is dead itself.
    mtd openBlock(label: Ref, inLiveCode, reachable: bool)
        where ends any FunctionIr.calls
        where ends any FunctionIr.code.words
        where ends any FunctionIr.decorations
    {
        if not inLiveCode
        {
            return
        }

        Swag.assert(.dead)
        .dropDeadCode()
        .code.code.add(.Label, label)
        .block = label
        .dead  = false

        if not reachable
        {
            .terminate(.Unreachable, [])
        }
    }

    // Removes the instructions that no path reaches.
    mtd dropDeadCode()
        where ends any FunctionIr.calls
        where ends any FunctionIr.code.words
        where ends any FunctionIr.decorations
    {
        if .dead
        {
            .code.code.words.resize(.deadCode)
            .code.decorations.resize(.deadDecorations)
            .code.calls.resize(.deadCalls)
        }
    }

    // Declares that no path reaches what follows.
    mtd markDead()
    {
        if .dead
        {
            return
        }

        .dead            = true
        .deadCode        = .code.code.words.count
        .deadDecorations = .code.decorations.count
        .deadCalls       = .code.calls.count
    }

    // Adds a variable of storage `Function` and returns its pointer. `name` can be zero.
    mtd newVariable(type: TypeId, name: NameId = 0, initializer: Ref = NoRef)->Ref
        where ends any FunctionIr.names
        where ends any FunctionIr.variables.words
        where ends any TypeTable.types
    {
        let id      = .code.newId()
        let pointer = .types.pointer(.Function, type)
        if initializer != NoRef
        {
            .code.variables.add(.Variable, pointer, id, cast(u32, SpvStorage.Function), initializer)
        }
        else
        {
            .code.variables.add(.Variable, pointer, id, cast(u32, SpvStorage.Function))
        }

        if name
        {
            .code.names.add({id: id, name: name})
        }

        return id
    }

    // Operands.
    #[Swag.Inline]
    {
        // Returns the last arguments pushed, from place `first` on. There can be none.
        mtd argumentsFrom(first: u64)->[..] Operand
        {
            return Swag.makeSlice(.arguments.storage() + first, .arguments.count - first)
        }

        mtd indicesFrom(first: u64)->[..] Ref
        {
            return Swag.makeSlice(.indices.storage() + first, .indices.count - first)
        }

        mtd value(type: TypeId, id: Ref, line: u32)->Operand
        {
            return {kind: .Value, type: type, memoryType: type, id: id, line: line}
        }

        // Returns the place a pointer to `type` reaches.
        mtd place(storage: SpvStorage, type, memoryType: TypeId, id: Ref, line: u32)->Operand
        {
            return {
                kind: .Place,
                storage: storage,
                type: type,
                memoryType: memoryType,
                id: id,
                firstIndex: cast(u32, .indices.count),
                line: line}
        }

        mtd noValue(line: u32)->Operand => {kind: .Void, type: TypeVoid, memoryType: TypeVoid, line: line}
    }

    // Leads a place on by one index: the place then reaches an element, a member, a column or a component.
    mtd addIndex(place: *Operand, index: Ref, type, memoryType: TypeId)
        where ends .indices
    {
        .indices.resize(place.firstIndex + place.indexCount)
        .indices.add(index)
        place.indexCount += 1
        place.type       = type
        place.memoryType = memoryType
    }

    // Returns the pointer a place without a swizzle names.
    mtd pointerTo(place: Operand)->Ref fail
        where ends any FunctionIr.code.words
        where ends any FunctionIr.decorations
        where ends any TypeTable.types
    {
        if place.kind != .Place or place.swizzleCount
        {
            fail .error(place.line, "l-value required")
        }

        return .address(place)
    }

    // Returns the pointer a place names, before its swizzle.
    mtd address(place: Operand)->Ref
        where ends any FunctionIr.code.words
        where ends any FunctionIr.decorations
        where ends any TypeTable.types
    {
        if not place.indexCount
        {
            return place.id
        }

        let id   = .code.newId()
        let type = .types.pointer(place.storage, place.memoryType)
        .code.code.addList(.AccessChain,
                           [type, id, place.id],
                           .indices.toSlice()[place.firstIndex until place.firstIndex + place.indexCount])

        if place.access & .NonUniform
        {
            .decorate(id, .NonUniform)
        }

        return id
    }

    // Returns the value of an operand, read from memory when it is a place.
    mtd load(operand: Operand)->Ref fail
    {
        if operand.kind == .Value
        {
            return operand.id
        }

        if operand.kind == .Void
        {
            fail .error(operand.line, "a void expression has no value")
        }

        if operand.access & .WriteOnly and .types.get(operand.type).kind != .Image
        {
            fail .error(operand.line, "can't read from writeonly object")
        }

        let kind = .types.get(operand.type).kind
        if kind == .RuntimeArray
        {
            fail .error(operand.line, "an array without a size has no value")
        }

        let pointer = .address(operand)
        var id      = .emit(.Load, operand.memoryType, pointer)
        if operand.access & .NonUniform
        {
            .decorate(id, .NonUniform)
        }

        if not operand.swizzleCount
        {
            return operand.type == operand.memoryType ? id : .fromMemory(id, operand.type, operand.memoryType)
        }

        let scalar = scalarOf(operand.type)
        let whole  = TypeTable.vectorType(scalar, rowsOf(operand.memoryType))
        if whole != operand.memoryType
        {
            id = .fromMemory(id, whole, operand.memoryType)
        }

        return .shuffle(id, operand.type, operand.swizzle, operand.swizzleCount)
    }

    // Returns an operand as a value that later writes do not change.
    mtd loaded(operand: Operand)->Operand fail
    {
        if operand.kind == .Value
        {
            return operand
        }

        // What the qualifiers of an image forbid still holds for the image itself.
        var result = .value(operand.type, try .load(operand), operand.line)
        result.access = operand.access & (AccessFlags.NonUniform | .ReadOnly | .WriteOnly)
        return result
    }

    // Returns the components of a vector a swizzle of two or more selects.
    mtd shuffle(id: Ref, type: TypeId, swizzle: [4] u8, count: u32)->Ref
        where ends any FunctionIr.code.words
    {
        let result = .code.newId()
        let at     = .code.code.begin(.VectorShuffle, 5 + count)
        at[0] = type
        at[1] = result
        at[2] = id
        at[3] = id
        for i in count
        {
            at[4 + i] = swizzle[i]
        }

        return result
    }

    // Writes a value, already of the type of the place.
    mtd store(place: Operand, value: Operand) fail
    {
        let id = try .load(value)
        try .storeId(place, id)
    }

    mtd storeId(place: Operand, value: Ref) fail
    {
        try .checkWritable(place)
        if not place.swizzleCount
        {
            let stored = place.type == place.memoryType ? value : .toMemory(value, place.type, place.memoryType)
            .emitVoid(.Store, [.address(place), stored])
            return
        }

        // A swizzle of every component reorders a vector; the others write each component apart.
        let scalar = scalarOf(place.type)
        let rows   = rowsOf(place.memoryType)
        if place.swizzleCount == rows and place.type == place.memoryType
        {
            var inverse: [4] u8
            for i in rows
            {
                inverse[place.swizzle[i]] = cast(u8, i)
            }

            .emitVoid(.Store, [.address(place), .shuffle(value, place.type, inverse, rows)])
            return
        }

        let component       = TypeTable.scalarType(scalar)
        let memoryComponent = TypeTable.scalarType(scalarOf(place.memoryType))
        for i in place.swizzleCount
        {
            var part = place
            part.swizzleCount = 0
            .addIndex(ref part, .index(place.swizzle[i]), component, memoryComponent)

            let id     = .emit(.CompositeExtract, component, value, i)
            let stored = component == memoryComponent ? id : .toMemory(id, component, memoryComponent)
            .emitVoid(.Store, [.address(part), stored])
        }
    }

    // Fails when an expression cannot be assigned.
    mtd const checkWritable(place: Operand) fail
    {
        if place.kind != .Place
        {
            fail .error(place.line, "l-value required")
        }

        if place.access & .ReadOnly
        {
            fail .error(place.line, "l-value required (can't modify a read-only variable)")
        }

        // `v.xx = ` would write one component twice.
        var seen = 0_u32
        for i in place.swizzleCount
        {
            let bit = 1_u32 << place.swizzle[i]
            if seen & bit
            {
                fail .error(place.line, "l-value of swizzle cannot have duplicate components")
            }

            seen |= bit
        }
    }

    // Converts a value read from a block to its plain type: a block holds a bool as a `uint` and
    // its structs and arrays carry offsets and strides.
    private mtd fromMemory(id: Ref, type, memoryType: TypeId)->Ref
    {
        if type == memoryType
        {
            return id
        }

        if isNumeric(type)
        {
            return .emit(.INotEqual, type, id, .splat(memoryType, 0))
        }

        if not .holdsBool(type)
        {
            return .emit(.CopyLogical, type, id)
        }

        return .rebuild(id, type, memoryType, false)
    }

    // Converts a plain value to the type it has in a block.
    private mtd toMemory(id: Ref, type, memoryType: TypeId)->Ref
    {
        if type == memoryType
        {
            return id
        }

        if isNumeric(type)
        {
            return .emit(.Select, memoryType, id, .splat(memoryType, 1), .splat(memoryType, 0))
        }

        if not .holdsBool(type)
        {
            return .emit(.CopyLogical, memoryType, id)
        }

        return .rebuild(id, type, memoryType, true)
    }

    // Converts an aggregate that holds bools part by part.
    private mtd rebuild(id: Ref, type, memoryType: TypeId, toBlock: bool)->Ref
    {
        let count  = .types.get(type).length
        let result = .code.newId()
        var parts: Array!{Ref}
        parts.reserve(count)

        for i in count
        {
            let part       = .partType(type, i)
            let memoryPart = .partType(memoryType, i)
            let extracted  = .emit(.CompositeExtract, toBlock ? part : memoryPart, id, i)
            parts.add(toBlock ? .toMemory(extracted, part, memoryPart) : .fromMemory(extracted, part, memoryPart))
        }

        .code.code.addList(.CompositeConstruct, [toBlock ? memoryType : type, result], parts.toSlice())
        return result
    }

    private mtd const holdsBool(type: TypeId)->bool
    {
        if isNumeric(type)
        {
            return scalarOf(type) == .Bool
        }

        let info = .types.get(type)
        switch info.kind
        {
        case .Array, .RuntimeArray:
            return .holdsBool(info.element)

        case .Struct:
            for i in info.length
            {
                if .holdsBool(.types.member(type, i).type)
                {
                    return true
                }
            }

            return false

        default:
            return false
        }
    }

    // Returns the type of constituent `index` of a vector, matrix, array or struct.
    mtd const partType(type: TypeId, index: u32)->TypeId
    {
        let info = .types.get(type)
        switch info.kind
        {
        case .Struct: return .types.member(type, index).type
        case .Vector: return TypeTable.scalarType(info.scalar)
        case .Matrix: return TypeTable.vectorType(info.scalar, info.rows)
        default:      return info.element
        }
    }

    // Returns how many constituents a composite value of `type` has.
    mtd const partCount(type: TypeId)->u32
    {
        let info = .types.get(type)
        switch info.kind
        {
        case .Vector: return info.rows
        case .Matrix: return info.columns
        default:      return info.length
        }
    }

    // Returns the constant whose components are all `value`, of an integer type.
    mtd splat(type: TypeId, value: u32)->Ref
        where ends any ConstantTable.constants
        where ends any ConstantTable.parts
    {
        let part = .constants.scalar(TypeTable.scalarType(scalarOf(type)), value, 0)
        let rows = rowsOf(type)
        if rows == 1
        {
            return part
        }

        let parts: [4] Ref = [part, part, part, part]
        return .constants.composite(type, parts[0 until rows])
    }
}

// Returns how a diagnostic names a kind of token.
func tokenKindText(kind: TokenKind)->string
{
    const Texts: [?] string = [
        "end of file", "identifier", "keyword", "type name",
        "integer constant", "unsigned integer constant", "float constant", "boolean constant",
        "double constant", "int64 constant", "uint64 constant", "int16 constant", "uint16 constant",
        "float16 constant", "string literal",
        "'('", "')'", "'['", "']'", "'{'", "'}'", "'.'", "','", "':'", "';'", "'?'", "'~'", "'!'",
        "'+'", "'-'", "'*'", "'/'", "'%'", "'<<'", "'>>'", "'<'", "'>'", "'<='", "'>='", "'=='", "'!='",
        "'&'", "'^'", "'|'", "'&&'", "'^^'", "'||'",
        "'='", "'+='", "'-='", "'*='", "'/='", "'%='", "'<<='", "'>>='", "'&='", "'^='", "'|='",
        "'++'", "'--'",
        "end of line", "'#'", "'##'", "macro parameter", "end of macro argument", "character"]

    #assert(Texts.count == TokenKind.count)
    return Texts[cast(u32, kind)]
}
