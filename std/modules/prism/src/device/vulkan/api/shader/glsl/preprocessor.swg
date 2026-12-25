#global internal
#global namespace Vulkan.Shader.Glsl

using Core, Core.Math, Swag

// Open `#if` groups glslang accepts.
private const MaxGroupDepth = 65

// Calls inside arguments of calls, each a level of recursion.
private const MaxCallDepth = 200

// Parentheses and unary operators of an `#if`, each a level of recursion.
private const MaxConditionDepth = 200

// Tokens of a shader, a bound for definitions that double at each level.
private const MaxTokenCount = 1_u64 << 22

private const MaxTextSize = 1_u64 << 28

// Empty tokens at the end of a stream, as far as a parser looks ahead.
private const EndTokenCount = 4

// An `#if` that is open.
struct Group
{
    line:    u32
    hasElse: bool
}

// Follows the directives of a shader, and writes the tokens of its active parts.
struct Preprocessor
{
    using expander: MacroExpander
    kinds:          [WordCount] TokenKind         // Of the words, under the extensions enabled so far.
    openBrace:      u32                           // Place of the innermost open brace plus one.
    lineStart:      u64                           // Tokens before the current line.
    groups:         [MaxGroupDepth + 1] Group     // By depth.
    current:        Token                         // Of the condition being evaluated.
}

// Turns the text of `source` into tokens, with its definitions applied.
//
// `stream` can be reused from one shader to the next, and a warm one allocates almost nothing.
func preprocess(source: *const Source, stream: *TokenStream) fail
    where ends stream.names.entries
    where ends stream.names.slots
    where ends stream.storage.bodies
    where ends stream.storage.macros
{
    if source.text.count > MaxTextSize
    {
        fail shaderError(source, 0, "the shader is too long")
    }

    stream.reset(source.stage)

    // The definitions become directives in front of the text, each followed by its own padding.
    let text = ref stream.storage.text
    text.add(PredefinedValues)
    for ref define in source.defines
    {
        text.add(DefineDirective)
        text.add(define.name)
        text.add(" ")
        text.add(define.value)
        addTextEnd(text)
    }

    text.add(source.text)
    addTextEnd(text)

    let start        = text.storage()
    var preprocessor = Preprocessor{
        expander: {
            lexer: {source, stream, start, start + PredefinedValues.count, start},
            storage: ref stream.storage},
        kinds: DefaultKinds}
    for ref define in source.defines
    {
        preprocessor.definition = define
        try preprocessor.readText(DefineDirective.count + define.name.count + 1 + define.value.count)
    }

    preprocessor.definition = null
    try preprocessor.readText(source.text.count)
    try preprocessor.finish()
}

private const DefineDirective = "#define "

// Ends a text the way the functions of `scan` expect it.
private func addTextEnd(text: *Array!{u8})
{
    text.add("\n")
    text.resize(text.count + TextPadding)
}

// The kind each word has while no extension is enabled.
private const DefaultKinds = #run
{
    var result: [WordCount] TokenKind
    for index in result.count
    {
        let word = cast(Word, cast(u32, index))
        result[index] = .Identifier
        if word >= .K_common and word <= .K_sampler3DRect
        {
            result[index] = .Unknown
        }
        else if word >= .K_attribute and word < .K_common
        {
            result[index] = .Keyword
        }
        else if word >= .T_void and word <= .T_atomic_uint
        {
            result[index] = .TypeName
        }
    }

    result[cast(u32, Word.K_true)]  = .BoolLiteral
    result[cast(u32, Word.K_false)] = .BoolLiteral
    for ref gated in GatedWordTable
    {
        for word in cast(u32, gated.first) to cast(u32, gated.last)
        {
            result[word] = .Identifier
        }
    }

    return result
}

private impl TokenStream
{
    // Empties the stream and keeps its storage.
    mtd reset(stage: Stage)
    {
        .storage.reset(ref .names, stage)
        .tokens.count  = 0
        .wide.count    = 0
        .changes.count = 0
        .files.count   = 0
        .invariantFrom = Swag.U32.Max
        .extensions    = .IncludeDirective
        .version       = 0
        for index in .words.count
        {
            .words[index] = 0
        }
    }
}

private impl Preprocessor
{
    // Gives the words of `flags` their meaning, or takes it back, after a change of extensions.
    mtd updateKinds(flags: Extensions)
    {
        for ref gated in GatedWordTable where gated.flags & flags
        {
            var isEnabled = cast(bool, gated.flags & .stream.extensions)
            if gated.first == .T_rayQueryEXT and .stream.version < 460
            {
                isEnabled = false
            }

            let kind = not isEnabled ? TokenKind.Identifier : gated.first >= .T_void ? TokenKind.TypeName : .Keyword
            for word in cast(u32, gated.first) to cast(u32, gated.last)
            {
                .kinds[word] = kind
            }
        }
    }

    // Reads the next text, of `count` characters, and moves after its padding.
    mtd readText(count: u64) fail
    {
        let start = .at
        .limit = start + count
        .line  = 1
        try .run()
        .at = start + count + 1 + TextPadding
    }

    // Reads the text up to its limit.
    mtd run() fail
    {
        .lineStart = .stream.tokens.count
        while true
        {
            var token: Token
            if .storage.inputs.count
            {
                token = try .paste(try .scan())
            }
            else
            {
                try .readPlain()
                token = try .lexer.next()
            }

            switch token.kind
            {
            case .Identifier:
                let place = .macroOf(token.value)
                if place and .storage.macros[place].isPlain
                {
                    let macro = .storage.macros[place]
                    for index in macro.first until macro.end
                    {
                        let part = .storage.bodies[index]
                        try .emit(part.kind, part.value)
                    }

                    continue
                }

                if place and try .expand(ref token, acrossLines: true) == .Started
                {
                    continue
                }

                try .emitName(token.value)

            case .Newline:
                .lineStart = .stream.tokens.count

            case .Hash:
                if .stream.tokens.count != .lineStart or .storage.inputs.count
                {
                    fail .error("a directive starts its line, and a token precedes this one")
                }

                .directiveLine = .line
                try .directive()
                .directiveLine = 0
                .lineStart     = .stream.tokens.count

            case .LeftBrace:

                // An open brace holds the place of the one around it until it closes.
                let outer = .openBrace
                .openBrace = cast(u32, .stream.tokens.count) + 1
                try .emit(.LeftBrace, outer)

            case .RightBrace:
                if not .openBrace
                {
                    fail .error("'}' closes no '{'")
                }

                let open = ref .stream.tokens[.openBrace - 1]
                .openBrace = open.value
                open.value = cast(u32, .stream.tokens.count)
                try .emit(.RightBrace, 0)

            case .EndOfFile:
                return

            case .StringLiteral:
                fail .error("a string has no use outside of a directive, and GL_EXT_debug_printf is not supported")

            case .Unknown, .Paste, .Marker, .Parameter:
                fail .error(Format.toString("the character '%' starts no token", cast(rune, token.value)))

            default:
                try .emit(token.kind, token.value)
            }
        }
    }

    // Adds the tokens of the text that mean the same everywhere, the bulk of a shader, and stops at
    // the first other one, which [[run]] reads.
    mtd readPlain() fail
    {
        let tokens = ref .stream.tokens
        while true
        {
            if tokens.count == tokens.capacity
            {
                try .growTokens()
            }

            let at     = .at
            let value  = at[0]
            var token  = Token{line: .line}
            var length = 1_u64
            switch CharClasses[value]
            {
            case .Letter:
                let block = Simd.load(at)
                length = Math.trailingZeros(~nameBytes(block))
                if length >= 16 or at[length] == '\\'
                {
                    return
                }

                let name = .stream.names.find(keepBytes(block, length), Swag.makeString(at, length))
                if .macroOf(name)
                {
                    return
                }

                token.kind  = .Identifier
                token.value = name
                if name < WordCount
                {
                    token.kind = .kinds[name]
                    if token.kind == .Unknown or token.kind == .BoolLiteral
                    {
                        return
                    }

                    .stream.words[name >> 6] |= 1_u64 << (name & 63)
                }

            case .Punctuation:
                token.kind = Punctuation[value]
                if token.kind == .LeftBrace or token.kind == .RightBrace or token.kind == .Hash
                {
                    return
                }

            case .Blank:
                if at[1] > ' ' and value != '\\'
                {
                    .at = at + 1
                    continue
                }

                if value == '\\' or value == '\r'
                {
                    return
                }

                .at = skipBlanks(at)
                continue

            case .LineFeed:
                .at        = at + 1
                .line      += 1
                .lineStart = tokens.count
                continue

            case .Dot:
                if CharClasses[at[1]] == .Digit
                {
                    return
                }

                token.kind = .Dot

            case .Digit:

                // One digit alone, the most common number.
                let next = CharClasses[at[1]]
                if next == .Letter or next == .Digit or next == .Dot or at[1] == '\\'
                {
                    return
                }

                token.kind  = .IntLiteral
                token.value = value - '0'

            case .Operator, .Slash:
                if at[1] == '\\' or (at[1] == at[0] and at[2] == '\\')
                {
                    return
                }

                if value == '/' and at[1] == '/'
                {
                    .skipLineComment()
                    continue
                }

                if value == '/' and at[1] == '*'
                {
                    return
                }

                let {kind, length: read} = readOperator(at)
                token.kind = kind
                length     = read

            default:
                return
            }

            // Most tokens are followed by one space.
            .at = at + length
            if .at[0] == ' '
            {
                .at += 1
            }

            tokens.buffer![tokens.count] = token
            tokens.count += 1
        }
    }

    // Checks what only the end of the shader tells and adds the last tokens.
    mtd finish() fail
    {
        if .depth
        {
            fail .missingEnd()
        }

        if .openBrace
        {
            .line = .stream.tokens[.openBrace - 1].line
            fail .error("'{' has no '}'")
        }

        if not .stream.version
        {
            fail .error("the shader starts with no '#version'")
        }

        for EndTokenCount
        {
            try .emit(.EndOfFile, 0)
        }
    }

    #[Swag.Inline]
    {
        mtd emit(kind: TokenKind, value: u32) fail
        {
            let tokens = ref .stream.tokens
            if tokens.count == tokens.capacity
            {
                try .growTokens()
            }

            tokens.buffer![tokens.count] = {kind: kind, value: value, line: .line}
            tokens.count += 1
        }

        // Adds a name that expands no further.
        mtd emitName(name: NameId) fail
        {
            if name >= WordCount
            {
                try .emit(.Identifier, name)
                return
            }

            .stream.words[name >> 6] |= 1_u64 << (name & 63)
            let kind = .kinds[name]
            if kind == .Unknown
            {
                fail .error(Format.toString("'%' is a reserved word", .stream.names.text(name)))
            }

            try .emit(kind, kind == .BoolLiteral ? cast(u32, name == cast(u32, Word.K_true)) : name)
        }
    }

    mtd growTokens() fail
    {
        if .stream.tokens.count >= MaxTokenCount
        {
            fail .error("the shader has too many tokens")
        }

        .stream.tokens.reserve(Math.max(.stream.tokens.capacity * 2, 4096))
    }

    // Follows the directive whose `#` has just been read, up to the end of its line.
    mtd directive() fail
    {
        let token = try .next()
        if token.kind == .Newline or token.kind == .EndOfFile
        {
            return
        }

        if token.kind != .Identifier
        {
            fail .error("'#' precedes no directive")
        }

        if not .definition and not .stream.version and token.value != cast(u32, DirectiveName.version)
        {
            fail .error("the shader starts with no '#version'")
        }

        switch cast(DirectiveName, token.value)
        {
        case .define:
            try .define()

        case .undef:
            try .undefine()

        case .ifdef:
            try .openGroup(try .definedName("#ifdef"))

        case .ifndef:
            try .openGroup(not try .definedName("#ifndef"))

        case .if_:
            try .openGroup(try .condition("#if"))

        case .else_, .elif:
            try .leaveGroup(token.value == cast(u32, .else_))

        case .endif:
            try .closeGroup()

        case .version:
            try .version()

        case .extension:
            try .extension()

        case .line:
            try .lineNumber()

        case .pragma:

            // Ignoring this one would leave out what the memory accesses have to say.
            let word = try .next()
            if word.kind == .Identifier and .stream.names.text(word.value) == "use_vulkan_memory_model"
            {
                fail .error("'#pragma use_vulkan_memory_model' is not supported")
            }

            if word.kind == .Newline or word.kind == .EndOfFile
            {
                return
            }

            if word.kind == .Identifier and .stream.names.text(word.value) == "STDGL"
            {
                try .standardPragma()
                return
            }

            try .skipLine()

        case .error:
            let start = skipBlanks(.at)
            var end   = lineEnd(start)
            if (end - 1)[0] == '\r'
            {
                end -= 1
            }

            fail .error(end > start ? Swag.makeString(start, end - start) : "the shader stops here")

        case .include:
            fail .error("'#include' is not expanded before the shader compiles")

        default:
            fail .error(Format.toString("'#%' is not a directive", .stream.names.text(token.value)))
        }
    }

    // Reads the end of the line of `directive`.
    mtd expectLineEnd(directive: string) fail
    {
        let token = try .next()
        if token.kind != .Newline and token.kind != .EndOfFile
        {
            fail .error(Format.toString("'%' ends before the end of its line", directive))
        }
    }

    // Reads the name of a macro.
    mtd macroName(directive: string)->NameId fail
    {
        let token = try .next()
        if token.kind != .Identifier
        {
            fail .error(Format.toString("'%' is not followed by the name of a macro", directive))
        }

        return token.value
    }

    mtd checkNotReserved(name: NameId) fail
    {
        let text = .stream.names.text(name)
        if not .definition and (Utf8.startsWith(text, "GL_") or name == cast(u32, DirectiveName.defined))
        {
            fail .error(Format.toString("the macro '%' belongs to the language", text))
        }
    }

    mtd define() fail
    {
        let name = try .macroName("#define")
        try .checkNotReserved(name)

        // The names of the parameters precede the body.
        let bodies = ref .storage.bodies
        let start  = bodies.count
        var macro  = Macro{kind: .Object, name: name}
        var token  = try .next()
        if token.kind == .LeftParen and not (token.flags & .Spaced)
        {
            macro.kind = .Function
            token      = try .next()
            while token.kind != .RightParen or bodies.count != start
            {
                if token.kind != .Identifier
                {
                    fail .error("a parameter of the macro is not a name")
                }

                for ref parameter in range(bodies, start, bodies.count) where parameter.value == token.value
                {
                    fail .error("two parameters of the macro have the same name")
                }

                bodies.add(Token{kind: .Identifier, value: token.value})
                token = try .next()
                if token.kind == .RightParen
                {
                    break
                }

                if token.kind != .Comma
                {
                    fail .error("the parameters of the macro have no closing parenthesis")
                }

                token = try .next()
            }

            token = try .next()
        }
        else if token.kind != .Newline and token.kind != .EndOfFile and not (token.flags & .Spaced)
        {
            // glslang warns and defines nothing.
            try .skipLine()
            return
        }

        macro.parameters = cast(u32, bodies.count - start)
        macro.first      = cast(u32, bodies.count)
        while token.kind != .Newline and token.kind != .EndOfFile
        {
            .addToBody(token, start, macro.first)
            token = try .next()
        }

        macro.end     = cast(u32, bodies.count)
        macro.isPlain = macro.kind == .Object and isPlain(range(bodies, macro.first, macro.end))

        let place = .macroOf(name)
        if place and .storage.macros[place].kind <= .Function
        {
            try .checkRedefinition(ref .storage.macros[place], ref macro)
            bodies.count = start
            return
        }

        if bodies.count > MaxTokenCount
        {
            fail .error("the definitions have too many tokens")
        }

        .setMacro(name, cast(u32, .storage.macros.count))
        .storage.macros.add(macro)
    }

    #[Swag.Inline]
    mtd setMacro(name: NameId, macro: u32) { .stream.names.entries[name].macro = macro; }

    // Adds a token to the macro whose parameters are the tokens from `start` to `first`.
    mtd addToBody(token: Token, start: u64, first: u32)
    {
        let bodies = ref .storage.bodies
        if token.kind == .Hash and
           not (token.flags & .Spaced) and
           bodies.count > first and
           bodies.back().kind == .Hash
        {
            bodies.backPtr().kind = .Paste
            return
        }

        if token.kind == .Identifier
        {
            for ref parameter, index in range(bodies, start, first) where parameter.value == token.value
            {
                bodies.add(Token{kind: .Parameter, flags: token.flags, value: cast(u32, index)})
                return
            }
        }

        bodies.add(token)
    }

    // A macro can be defined again only as it is.
    mtd checkRedefinition(old, new: *const Macro) fail
    {
        let bodies = ref .storage.bodies
        let count  = old.end - old.first
        var isSame = old.kind == new.kind and old.parameters == new.parameters and count == new.end - new.first
        if isSame
        {
            for index in count + old.parameters
            {
                let left  = bodies[old.first - old.parameters + index]
                let right = bodies[new.first - new.parameters + index]
                if left.kind != right.kind or (left.flags != right.flags and index != old.parameters)
                {
                    isSame = false
                }
                else if isLiteral(left.kind) and left.kind != .StringLiteral
                {
                    isSame = isSame and try .literalText(left) == try .literalText(right)
                }
                else if left.value != right.value
                {
                    isSame = false
                }
            }
        }

        if not isSame
        {
            fail .error(Format.toString("the macro '%' is already defined another way", .stream.names.text(new.name)))
        }
    }

    mtd undefine() fail
    {
        let name = try .macroName("#undef")
        try .checkNotReserved(name)
        try .expectLineEnd("#undef")
        if .isDefined(name)
        {
            .setMacro(name, 0)
        }
    }

    // Returns whether the name after `#ifdef` or `#ifndef` is defined.
    mtd definedName(directive: string)->bool fail
    {
        let name = try .macroName(directive)
        try .expectLineEnd(directive)
        return .isDefined(name)
    }

    mtd version() fail
    {
        if .stream.version or .stream.tokens.count
        {
            fail .error("'#version' does not come first")
        }

        let token = try .next()
        if token.kind != .IntLiteral or (token.value != 450 and token.value != 460)
        {
            fail .error("'#version' is neither 450 nor 460")
        }

        .stream.version = token.value
        let profile = try .next()
        if profile.kind == .Newline or profile.kind == .EndOfFile
        {
            return
        }

        if profile.kind != .Identifier or profile.value != cast(u32, DirectiveName.core)
        {
            fail .error("the profile of '#version' is not 'core'")
        }

        try .expectLineEnd("#version")
    }

    mtd extension() fail
    {
        let name      = try .next()
        let colon     = try .next()
        let behaviour = try .next()
        if name.kind != .Identifier or colon.kind != .Colon or behaviour.kind != .Identifier
        {
            fail .error("'#extension' is not followed by 'name : behavior'")
        }

        try .expectLineEnd("#extension")
        let isRequired = behaviour.value == cast(u32, DirectiveName.require)
        let isDisabled = behaviour.value == cast(u32, DirectiveName.disable)
        let isEnabled  = isRequired or behaviour.value == cast(u32, DirectiveName.enable)
        if not isEnabled and not isDisabled and behaviour.value != cast(u32, DirectiveName.warn)
        {
            fail .error("the behavior of '#extension' is none of 'require', 'enable', 'warn' and 'disable'")
        }

        if .stream.tokens.count
        {
            .stream.changes.add({at: cast(u32, .stream.tokens.count), before: .stream.extensions})
        }

        let text = .stream.names.text(name.value)
        if name.value == cast(u32, DirectiveName.all)
        {
            if isEnabled
            {
                fail .error("'#extension all' can only be 'warn' or 'disable'")
            }

            if isDisabled
            {
                let flags = .stream.extensions
                .stream.extensions = cast(Extensions, 0_u64)
                .updateKinds(flags)
            }

            return
        }

        if name.value < FirstExtensionName or name.value >= FirstDirectiveName
        {
            if isRequired
            {
                fail .error(Format.toString("the extension '%' is not supported", text))
            }

            return
        }

        let flags = ExtensionTable[name.value - FirstExtensionName].flags
        let stage = .source.stage
        if flags & .MeshShader and stage != .Task and stage != .Mesh and stage != .Fragment
        {
            fail .error(Format.toString("the extension '%' does not apply to this stage", text))
        }

        if isDisabled
        {
            .stream.extensions &= ~flags
        }
        else
        {
            .stream.extensions |= flags
        }

        .updateKinds(flags)
    }

    // `#pragma STDGL invariant(all)`, the only pragma the language defines under that name.
    mtd standardPragma() fail
    {
        let invariant = try .next()
        let opening   = try .next()
        let argument  = opening.kind == .LeftParen ? try .next() : opening
        let closing   = opening.kind == .LeftParen ? try .next() : opening
        let isKnown   = invariant.kind == .Identifier and
                        invariant.value == cast(u32, Word.K_invariant) and
                        argument.kind == .Identifier and
                        argument.value == cast(u32, DirectiveName.all) and
                        closing.kind == .RightParen
        if not isKnown
        {
            fail .error("'#pragma STDGL' is not followed by 'invariant(all)'")
        }

        try .expectLineEnd("#pragma")
        .stream.invariantFrom = Math.min(.stream.invariantFrom, cast(u32, .stream.tokens.count))
    }

    // `#line line [file]`: the next line takes this number.
    mtd lineNumber() fail
    {
        .current = try .scan()
        let line = try .evaluate(0, 0)
        if .current.kind == .StringLiteral
        {
            .stream.files.add({at: cast(u32, .stream.tokens.count), name: .current.value})
            .current = try .scan()
        }
        else if .current.kind != .Newline and .current.kind != .EndOfFile
        {
            .fileNumber = cast #bit (u32, try .evaluate(0, 0))
            if .stream.files.count
            {
                .stream.files.add({at: cast(u32, .stream.tokens.count), name: 0})
            }
        }

        if .current.kind != .Newline and .current.kind != .EndOfFile
        {
            fail .error("'#line' ends before the end of its line")
        }

        .line = cast #bit (u32, line)
    }
}

// Groups of `#if`.
private impl Preprocessor
{
    // Enters the group a directive opens and moves to its first part that is active.
    mtd openGroup(isActive: bool) fail
    {
        if .depth == MaxGroupDepth
        {
            fail .error("the '#if' groups are nested too deeply")
        }

        .depth += 1
        .groups[.depth] = {line: .directiveLine}
        if not isActive
        {
            try .skipGroup(toElse: true)
        }
    }

    // Leaves the active part of a group at its `#else` or `#elif`.
    mtd leaveGroup(isElse: bool) fail
    {
        try .checkElse(isElse)
        if isElse
        {
            try .expectLineEnd("#else")
        }
        else
        {
            try .skipLine()
        }

        try .skipGroup(toElse: false)
    }

    mtd closeGroup() fail
    {
        if not .depth
        {
            fail .error("'#endif' closes no '#if'")
        }

        .depth -= 1
        try .expectLineEnd("#endif")
    }

    mtd missingEnd()->CompileError
    {
        .directiveLine = .groups[.depth].line
        return .error("'#if' has no '#endif'")
    }

    // Checks that the group can have this part, and records it.
    mtd checkElse(isElse: bool) fail
    {
        let name = isElse ? "#else" : "#elif"
        if not .depth
        {
            fail .error(Format.toString("'%' belongs to no '#if'", name))
        }

        if .groups[.depth].hasElse
        {
            fail .error(Format.toString("'%' follows the '#else' of its group", name))
        }

        .groups[.depth].hasElse = isElse
    }

    // Skips to the end of the group, or to its next active part when `toElse`.
    mtd skipGroup(toElse: bool) fail
    {
        let outer = .depth
        while try .seekDirective()
        {
            .directiveLine = .line
            let token = try .next()
            if token.kind != .Identifier
            {
                continue
            }

            switch cast(DirectiveName, token.value)
            {
            case .if_, .ifdef, .ifndef:
                if .depth == MaxGroupDepth
                {
                    fail .error("the '#if' groups are nested too deeply")
                }

                .depth += 1
                .groups[.depth] = {line: .directiveLine}

            case .endif:
                try .closeGroup()
                if .depth < outer
                {
                    return
                }

            case .else_:
                try .checkElse(true)
                try .expectLineEnd("#else")
                if toElse and .depth == outer
                {
                    return
                }

            case .elif:
                try .checkElse(false)
                if toElse and .depth == outer and try .condition("#elif")
                {
                    return
                }

            default:
                break
            }
        }

        fail .missingEnd()
    }

    // Returns whether the condition on the rest of the line holds.
    mtd condition(directive: string)->bool fail
    {
        .current = try .scan()
        let value = try .evaluate(0, 0)
        if .current.kind != .Newline and .current.kind != .EndOfFile
        {
            fail .error(Format.toString("the condition of '%' ends before the end of its line", directive))
        }

        return value != 0
    }

    // Evaluates the operators that bind tighter than `precedence`, from the current token.
    mtd evaluate(precedence, nesting: u32)->s32 fail
    {
        if nesting == MaxConditionDepth
        {
            fail .error("the condition is nested too deeply")
        }

        try .expandCurrent()

        var value: s32
        let first = .current
        switch first.kind
        {
        case .Identifier:
            value = try .evaluateDefined()

        case .IntLiteral:
            value    = cast #bit (s32, first.value)
            .current = try .scan()

        case .LeftParen:
            .current = try .scan()
            value    = try .evaluate(0, nesting + 1)
            try .expectRightParen()

        case .Plus, .Minus, .Tilde, .Bang:
            .current = try .scan()
            value    = try .evaluate(UnaryPrecedence, nesting + 1)
            switch first.kind
            {
            case .Minus: value = 0 - #wrap value
            case .Tilde: value = ~value
            case .Bang:  value = value ? 0 : 1
            default:     break
            }

        default:
            fail .error("the condition lacks a value")
        }

        try .expandCurrent()
        while Precedences[cast(u32, .current.kind)] > precedence
        {
            let kind = .current.kind
            .current = try .scan()
            let right = try .evaluate(Precedences[cast(u32, kind)], nesting + 1)
            if right == 0 and (kind == .Slash or kind == .Percent)
            {
                fail .error("the condition divides by zero")
            }

            value = applyOperator(kind, value, right)
        }

        return value
    }

    mtd expectRightParen() fail
    {
        if .current.kind != .RightParen
        {
            fail .error("the condition lacks a closing parenthesis")
        }

        .current = try .scan()
    }

    // Reads `name` or `(name)` after `defined`, the current token.
    mtd evaluateDefined()->s32 fail
    {
        let inputs = ref .storage.inputs
        if inputs.count and inputs.backPtr().kind == .Macro
        {
            fail .error("'defined' comes from a macro")
        }

        .current = try .scan()
        let isNested = .current.kind == .LeftParen
        if isNested
        {
            .current = try .scan()
        }

        if .current.kind != .Identifier
        {
            fail .error("'defined' is not followed by a name")
        }

        let value = .isDefined(.current.value) ? 1_s32 : 0
        .current = try .scan()
        if isNested
        {
            try .expectRightParen()
        }

        return value
    }

    // Expands the current token until it is no macro. A name without definition is zero.
    mtd expandCurrent() fail
    {
        while .current.kind == .Identifier or .current.kind == .Paste
        {
            var token = try .paste(.current)
            .current = token
            if token.kind != .Identifier or token.value == cast(u32, DirectiveName.defined)
            {
                return
            }

            if not (token.flags & .Expanded) and not .macroOf(token.value)
            {
                .current = {kind: .IntLiteral}
                return
            }

            if try .expand(ref token, acrossLines: false) == .None
            {
                fail .error(Format.toString("'%' has no value in a condition", .stream.names.text(token.value)))
            }

            .current = try .scan()
        }
    }
}

// Returns whether the tokens of a definition are emitted as they are.
private func isPlain(body: [..] const Token)->bool
{
    for ref token in body
    {
        switch token.kind
        {
        case .Identifier, .Paste, .Hash, .LeftBrace, .RightBrace, .StringLiteral, .Unknown: return false
        default: break
        }
    }

    return true
}

private const UnaryPrecedence = 11_u32

// Precedence of the binary operators of a condition, zero for the other tokens.
private const Precedences = #run
{
    var result: [TokenKind.count] u8
    result[cast(u32, TokenKind.OrOr)]         = 1
    result[cast(u32, TokenKind.AndAnd)]       = 2
    result[cast(u32, TokenKind.Pipe)]         = 3
    result[cast(u32, TokenKind.Caret)]        = 4
    result[cast(u32, TokenKind.Ampersand)]    = 5
    result[cast(u32, TokenKind.EqualEqual)]   = 6
    result[cast(u32, TokenKind.BangEqual)]    = 6
    result[cast(u32, TokenKind.Greater)]      = 7
    result[cast(u32, TokenKind.GreaterEqual)] = 7
    result[cast(u32, TokenKind.Less)]         = 7
    result[cast(u32, TokenKind.LessEqual)]    = 7
    result[cast(u32, TokenKind.LeftShift)]    = 8
    result[cast(u32, TokenKind.RightShift)]   = 8
    result[cast(u32, TokenKind.Plus)]         = 9
    result[cast(u32, TokenKind.Minus)]        = 9
    result[cast(u32, TokenKind.Star)]         = 10
    result[cast(u32, TokenKind.Slash)]        = 10
    result[cast(u32, TokenKind.Percent)]      = 10
    return result
}

// Applies a binary operator as 32-bit integers wrap.
private func applyOperator(kind: TokenKind, left, right: s32)->s32
{
    let count = cast #bit (u32, right) & 31
    switch kind
    {
    case .OrOr:         return left != 0 or right != 0 ? 1 : 0
    case .AndAnd:       return left != 0 and right != 0 ? 1 : 0
    case .Pipe:         return left | right
    case .Caret:        return left ^ right
    case .Ampersand:    return left & right
    case .EqualEqual:   return left == right ? 1 : 0
    case .BangEqual:    return left != right ? 1 : 0
    case .Greater:      return left > right ? 1 : 0
    case .GreaterEqual: return left >= right ? 1 : 0
    case .Less:         return left < right ? 1 : 0
    case .LessEqual:    return left <= right ? 1 : 0
    case .LeftShift:    return cast #bit (s32, cast #bit (u32, left) << #wrap count)
    case .RightShift:   return left >> count
    case .Plus:         return left + #wrap right
    case .Minus:        return left - #wrap right
    case .Star:         return left * #wrap right
    case .Slash:        return right == -1 ? 0 - #wrap left : left / right
    case .Percent:      return right == -1 ? 0 : left % right
    default:            return 0
    }
}
