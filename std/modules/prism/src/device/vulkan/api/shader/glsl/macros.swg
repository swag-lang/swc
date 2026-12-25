#global internal
#global namespace Vulkan.Shader.Glsl

using Core, Swag

enum MacroKind: u8
{
    Object
    Function
    Line
    File
    Version
}

// One definition. Its body is a run of [[PreprocessorStorage.bodies]].
struct Macro
{
    kind:       MacroKind
    busy:       bool     // Being expanded: its name does not expand inside.
    isPlain:    bool     // Its body holds nothing to expand, so an expansion is a copy.
    parameters: u32      // How many it takes.
    first:      u32      // The names of the parameters are the tokens before it.
    end:        u32
    name:       NameId
}

enum InputKind: u8
{
    Macro        // The body of `macro`, whose arguments start at `firstArgument`.
    Argument     // An argument of a macro, in [[PreprocessorStorage.scratch]].
    Marker       // The end of an argument being expanded.
    Single       // `token`.
}

// A source of tokens an expansion reads before the text.
struct Input
{
    kind:          InputKind
    beforePaste:   bool     // The token just read is on the left of `##`.
    pastes:        bool     // The last token of the argument is on the left of `##`.
    isExpanded:    bool     // The argument is already expanded.
    at:            u32      // Next token.
    end:           u32
    macro:         u32
    firstArgument: u32
    token:         Token
}

// An argument of a call, as written and expanded, in [[PreprocessorStorage.scratch]].
struct Argument
{
    first, end: u32
    expandedFirst, expandedEnd: u32
    expands:    bool     // Something in it can change.
}

// What [[preprocess]] keeps from one shader to the next to allocate nothing.
struct PreprocessorStorage
{
    text:      Array!{u8}
    macros:    Array!{Macro}
    bodies:    Array!{Token}
    inputs:    Array!{Input}     // The last one is read first.
    arguments: Array!{Argument}
    scratch:   Array!{Token}     // Arguments of the calls in progress.
    pending:   Array!{Token}     // Arguments being expanded.
}

// The text of a shader starts with the values of the predefined macros, spelled as their tokens say.
const PredefinedValues = "1 100 "

// Places of the predefined macros, which every shader starts with.
private enum PredefinedMacro: u32
{
    None
    One        // `GL_*`
    Vulkan     // `VULKAN`
    Line
    File
    Version
}

// Calls inside arguments of calls, each a level of recursion.
private const MaxCallDepth = 200

// Tokens a call can hold, a bound for definitions that double at each level.
private const MaxArgumentTokens = 1_u64 << 21

enum Expansion
{
    None        // The name stays.
    Started     // The next tokens replace it.
}

// Reads tokens through the definitions of a shader.
//
// This follows glslang where it departs from C: an argument is expanded on its own, a name being
// expanded is left alone, a call can close after the end of the definition that opened it, and `##`
// works on names and operators.
struct MacroExpander
{
    using lexer: Lexer
    storage:     *PreprocessorStorage
    callDepth:   u32
    fileNumber:  u32     // Value of `__FILE__`.
}

impl PreprocessorStorage
{
    // Forgets the shader before, whose names are still in `names`, and defines the predefined
    // macros.
    mtd reset(names: *NameTable, stage: Stage)
        where ends .bodies
        where ends .macros
        where ends names.entries
        where ends names.slots
    {
        for ref macro in .macros where macro.name < names.entries.count
        {
            names.entries[macro.name].macro = 0
        }

        names.reset()
        .text.count      = 0
        .macros.count    = 0
        .bodies.count    = 0
        .inputs.count    = 0
        .arguments.count = 0
        .scratch.count   = 0
        .pending.count   = 0

        // In the order of [[PredefinedMacro]]. The values are spelled in [[PredefinedValues]].
        .bodies.add(Token{kind: .IntLiteral, value: 1, line: 0})
        .bodies.add(Token{kind: .IntLiteral, value: 100, line: 2})
        .macros.add(Macro{kind: .Object})
        .macros.add(Macro{kind: .Object, isPlain: true, first: 0, end: 1})
        .macros.add(Macro{kind: .Object, isPlain: true, first: 1, end: 2})
        .macros.add(Macro{kind: .Line})
        .macros.add(Macro{kind: .File})
        .macros.add(Macro{kind: .Version})

        let entries = .nameEntries(names)
        for ref extension, index in ExtensionTable where extension.hasMacro
        {
            entries[FirstExtensionName + index].macro = cast(u32, PredefinedMacro.One)
        }

        entries[cast(u32, DirectiveName.LineMacro)].macro                         = cast(u32, PredefinedMacro.Line)
        entries[cast(u32, DirectiveName.FileMacro)].macro                         = cast(u32, PredefinedMacro.File)
        entries[cast(u32, DirectiveName.VersionMacro)].macro                      = cast(u32, PredefinedMacro.Version)
        entries[cast(u32, DirectiveName.VULKAN)].macro                            = cast(u32, PredefinedMacro.Vulkan)
        entries[cast(u32, DirectiveName.GL_core_profile)].macro                   = cast(u32, PredefinedMacro.One)
        entries[cast(u32, DirectiveName.GL_FRAGMENT_PRECISION_HIGH)].macro        = cast(u32, PredefinedMacro.One)
        entries[cast(u32, DirectiveName.GL_NV_geometry_shader_passthrough)].macro = cast(u32, PredefinedMacro.One)
        entries[cast(u32, stageMacro(stage))].macro                               = cast(u32, PredefinedMacro.One)
    }

    private mtd nameEntries(names: *NameTable)->[*] NameEntry => names.entries.storage()
}

private func stageMacro(stage: Stage)->DirectiveName
{
    switch stage
    {
    case .Vertex:                 return .GL_VERTEX_SHADER
    case .TessellationControl:    return .GL_TESSELLATION_CONTROL_SHADER
    case .TessellationEvaluation: return .GL_TESSELLATION_EVALUATION_SHADER
    case .Geometry:               return .GL_GEOMETRY_SHADER
    case .Fragment:               return .GL_FRAGMENT_SHADER
    case .Compute:                return .GL_COMPUTE_SHADER
    case .Task:                   return .GL_TASK_SHADER_NV
    case .Mesh:                   return .GL_MESH_SHADER_NV
    }
}

impl MacroExpander
{
    // Returns the macro a name stands for, or zero.
    #[Swag.Inline]
    mtd const macroOf(name: NameId)->u32 => .stream.names.entries.buffer![name].macro

    // Returns whether `#ifdef` and `defined` see `name`.
    mtd const isDefined(name: NameId)->bool
    {
        let macro = .macroOf(name)
        return macro != 0 and .storage.macros[macro].kind <= .Function
    }

    // Returns the next token of the innermost input, or of the text once they are all read.
    mtd scan()->Token fail
    {
        while .storage.inputs.count
        {
            let input = .storage.inputs.backPtr()
            switch input.kind
            {
            case .Macro:
                let macro = ref .storage.macros[input.macro]
                input.beforePaste = false
                if input.at == input.end
                {
                    macro.busy = false
                    .storage.inputs.count -= 1
                    continue
                }

                let token = .storage.bodies[input.at]
                input.at += 1
                input.beforePaste = input.at < input.end and .storage.bodies[input.at].kind == .Paste
                if token.kind != .Parameter
                {
                    return token
                }

                // An argument next to `##` stays as written.
                let afterPaste = input.at - 1 > macro.first and .storage.bodies[input.at - 2].kind == .Paste
                let asWritten  = afterPaste or input.beforePaste
                let argument   = ref .storage.arguments[input.firstArgument + token.value]
                .storage.inputs.add(Input{
                    kind: .Argument,
                    pastes: input.beforePaste,
                    isExpanded: not asWritten,
                    at: asWritten ? argument.first : argument.expandedFirst,
                    end: asWritten ? argument.end : argument.expandedEnd})

            case .Argument:
                if input.at == input.end
                {
                    .storage.inputs.count -= 1
                    continue
                }

                var token = .storage.scratch[input.at]
                input.at    += 1
                token.flags &= .Spaced
                if input.isExpanded and token.kind == .Identifier
                {
                    // glslang forgets the space before a name it has tried to expand, so an outer
                    // `##` takes the name too.
                    token.flags &= ~.Spaced

                    // The name of a function macro that ends an argument can still be called.
                    let macro = .macroOf(token.value)
                    if input.at != input.end or not macro or .storage.macros[macro].kind != .Function
                    {
                        token.flags |= .Expanded
                    }
                }

                return token

            case .Marker:
                return {kind: .Marker}

            case .Single:
                let token = input.token
                .storage.inputs.count -= 1
                return token
            }
        }

        return try .lexer.next()
    }

    // Replaces the name in `token` by its definition, if it has one that applies here.
    //
    // A call can span several lines when `acrossLines`, which a directive does not allow.
    mtd expand(token: *Token, acrossLines: bool)->Expansion fail
        where ends any PreprocessorStorage.arguments
        where ends any PreprocessorStorage.inputs
        where ends any PreprocessorStorage.scratch
    {
        let place = .macroOf(token.value)
        if not place or token.flags & .Expanded
        {
            return .None
        }

        let macro = .storage.macros[place]
        switch macro.kind
        {
        case .Line:

            // An argument remembers the line it was written on.
            .push({kind: .IntLiteral, value: token.line ? token.line : .line})
            return .Started

        case .File:
            .push({kind: .IntLiteral, value: .fileNumber})
            return .Started

        case .Version:
            .push({kind: .IntLiteral, value: .stream.version})
            return .Started

        case .Function:
            if macro.busy
            {
                token.flags |= .Expanded
                return .None
            }

            if not try .openCall(acrossLines)
            {
                return .None
            }

            let first = try .readArguments(macro, acrossLines)
            .storage.macros[place].busy = true
            .storage.inputs.add(Input{
                kind: .Macro,
                at: macro.first,
                end: macro.end,
                macro: place,
                firstArgument: first})
            return .Started

        case .Object:
            if macro.busy
            {
                token.flags |= .Expanded
                return .None
            }

            .storage.macros[place].busy = true
            .storage.inputs.add(Input{kind: .Macro, at: macro.first, end: macro.end, macro: place})
            return .Started
        }
    }

    // Joins `token` with what follows it when that is `##`.
    mtd paste(first: Token)->Token fail
        where ends any TokenStream.names.entries
        where ends any TokenStream.names.slots
    {
        if first.kind == .Paste
        {
            fail .error("'##' has nothing on its left")
        }

        var token = first
        while .isBeforePaste()
        {
            discard try .scan()
            if .isAtMacroEnd()
            {
                fail .error("'##' has nothing on its right")
            }

            var text: String
            text.append(try .leftText(token))

            // `3A` is two tokens without space between them, and one operand.
            while true
            {
                let right = try .scan()
                if right.kind == .Marker
                {
                    fail .error("'##' has nothing on its right")
                }

                if right.kind == .Newline
                {
                    // An empty argument is on the right, and nothing after it on the line.
                    .at   -= 1
                    .line -= 1
                    break
                }

                text.append(try .rightText(right, token.kind == .Identifier))
                if text.count > MaxNameLength
                {
                    fail .error("the name '##' makes is too long")
                }

                if token.kind != .Identifier or not .continuesOperand()
                {
                    break
                }
            }

            if token.kind == .Identifier
            {
                let name = .stream.names.findText(.stream.names.texts.copy(text))
                token = {kind: .Identifier, flags: token.flags & .Spaced, value: name}
                continue
            }

            // The zeros keep the reader inside the text.
            let length = text.count
            text.append("\0\0")
            let {kind, length: read} = readOperator(text.toString().buffer)
            if read != length
            {
                fail .error(Format.toString("'##' makes '%', which is not a token", text[0 until length]))
            }

            token = {kind: kind, flags: token.flags & .Spaced}
        }

        return token
    }

    #[Swag.Inline]
    mtd push(token: Token)
        where ends any PreprocessorStorage.inputs
    {
        .storage.inputs.add(Input{kind: .Single, token: token})
    }
}

private impl MacroExpander
{
    // Removes the inputs that have no token left.
    mtd dropFinished()
    {
        while .storage.inputs.count
        {
            let input = .storage.inputs.backPtr()
            if input.kind > .Argument or input.at != input.end
            {
                return
            }

            if input.kind == .Macro
            {
                .storage.macros[input.macro].busy = false
            }

            .storage.inputs.count -= 1
        }
    }

    // Reads the parenthesis that opens a call. Reads nothing when something else follows.
    mtd openCall(acrossLines: bool)->bool fail
    {
        while true
        {
            .dropFinished()
            if not .storage.inputs.count
            {
                break
            }

            if .storage.inputs.backPtr().kind == .Marker
            {
                return false
            }

            let token = try .scan()
            if token.kind == .Newline and acrossLines
            {
                continue
            }

            if token.kind != .LeftParen
            {
                .push(token)
            }

            return token.kind == .LeftParen
        }

        // Look at the text without leaving a trace.
        let at   = .at
        let line = .line
        var next = try .lexer.next()
        while next.kind == .Newline and acrossLines
        {
            next = try .lexer.next()
        }

        if next.kind == .LeftParen
        {
            return true
        }

        .at   = at
        .line = line
        return false
    }

    // Reads the arguments of a call to `macro` and its closing parenthesis, and expands them.
    // Returns the place of the first one.
    mtd readArguments(macro: Macro, acrossLines: bool)->u32 fail
    {
        let storage = .storage
        if not storage.inputs.count and not .callDepth
        {
            storage.scratch.count   = 0
            storage.arguments.count = 0
        }

        let name  = .stream.names.text(macro.name)
        let first = cast(u32, storage.arguments.count)
        for macro.parameters
        {
            storage.arguments.add({})
        }

        var index:    u32
        var nesting:  u32     // Open parentheses.
        var argument: Argument
        argument.first = cast(u32, storage.scratch.count)
        while true
        {
            var token = try .scan()
            switch token.kind
            {
            case .EndOfFile, .Marker:
                fail .error(Format.toString("the call of the macro '%' has no closing parenthesis", name))

            case .Newline:
                if not acrossLines
                {
                    fail .error(Format.toString("the call of the macro '%' continues on the next line", name))
                }

                continue

            case .Hash:
                fail .error(Format.toString("'#' has no meaning in the call of the macro '%'", name))

            default:
                break
            }

            if not nesting
            {
                let isEnd = token.kind == .RightParen
                if isEnd or token.kind == .Comma
                {
                    argument.end = cast(u32, storage.scratch.count)
                    if index < macro.parameters
                    {
                        storage.arguments[first + index] = argument
                    }

                    if isEnd
                    {
                        break
                    }

                    index    += 1
                    argument = {first: argument.end}
                    if index < macro.parameters
                    {
                        continue
                    }
                }

                if index >= macro.parameters
                {
                    fail .error(Format.toString("the call of the macro '%' has more than % arguments", name, macro.parameters))
                }
            }

            switch token.kind
            {
            case .LeftParen:
                nesting += 1

            case .RightParen:
                nesting -= 1

            case .Paste:
                argument.expands = true

            case .Identifier:
                if .macroOf(token.value)
                {
                    argument.expands = true
                    if token.value == cast(u32, DirectiveName.LineMacro)
                    {
                        token.line = .line
                    }
                }

            default:
                break
            }

            try .checkArgumentCount(storage.scratch.count)
            storage.scratch.add(token)
        }

        // One empty argument is an argument only when there are others, as in glslang.
        let isMissing = macro.parameters == 1 and argument.first == argument.end
        if isMissing or (macro.parameters and index + 1 != macro.parameters)
        {
            fail .error(Format.toString("the call of the macro '%' has fewer than % arguments", name, macro.parameters))
        }

        for place in first until first + macro.parameters
        {
            try .expandArgument(place, acrossLines)
        }

        return first
    }

    mtd expandArgument(place: u32, acrossLines: bool) fail
    {
        let storage  = .storage
        let argument = storage.arguments[place]
        if not argument.expands
        {
            storage.arguments[place].expandedFirst = argument.first
            storage.arguments[place].expandedEnd   = argument.end
            return
        }

        if .callDepth == MaxCallDepth
        {
            fail .error("the calls of macros are nested too deeply")
        }

        // Nested calls use `pending` and `scratch` too, so the tokens reach `scratch` only at the end.
        let pendingStart = storage.pending.count
        .callDepth += 1
        storage.inputs.add(Input{kind: .Marker})
        storage.inputs.add(Input{kind: .Argument, at: argument.first, end: argument.end})
        while true
        {
            var token = try .paste(try .scan())
            if token.kind == .Identifier and try .expand(ref token, acrossLines) == .Started
            {
                continue
            }

            if token.kind == .Marker
            {
                break
            }

            if token.kind == .EndOfFile
            {
                fail .error("the argument of a macro is not complete")
            }

            try .checkArgumentCount(storage.pending.count)
            storage.pending.add(token)
        }

        storage.inputs.count -= 1
        .callDepth -= 1

        let expandedFirst = storage.scratch.count
        storage.scratch.add(range(storage.pending, pendingStart, storage.pending.count))
        storage.pending.count = pendingStart
        storage.arguments[place].expandedFirst = cast(u32, expandedFirst)
        storage.arguments[place].expandedEnd   = cast(u32, storage.scratch.count)
        try .checkArgumentCount(storage.scratch.count)
    }

    mtd checkArgumentCount(count: u64) fail
    {
        if count > MaxArgumentTokens
        {
            fail .error("the arguments of macros expand to too many tokens")
        }
    }

    // Returns whether `##` follows the token just read.
    mtd const isBeforePaste()->bool
    {
        if not .storage.inputs.count
        {
            return false
        }

        let input = .storage.inputs.backPtr()
        switch input.kind
        {
        case .Macro:    return input.beforePaste
        case .Argument: return input.at == input.end ? input.pastes : .storage.scratch[input.at].kind == .Paste
        default:        return false
        }
    }

    // Returns whether the definition being read ends here.
    mtd const isAtMacroEnd()->bool
    {
        if not .storage.inputs.count
        {
            return true
        }

        let input = .storage.inputs.backPtr()
        return input.kind == .Macro and input.at == input.end
    }

    // Returns whether the next token touches the one just read and joins the same operand of `##`.
    mtd const continuesOperand()->bool
    {
        if not .storage.inputs.count
        {
            return false
        }

        let input = .storage.inputs.backPtr()
        if input.kind > .Argument or input.at == input.end
        {
            return false
        }

        let token = input.kind == .Macro ? .storage.bodies[input.at] : .storage.scratch[input.at]
        return not (token.flags & .Spaced) and (token.kind == .Identifier or token.kind == .Parameter or isLiteral(token.kind))
    }

    mtd leftText(token: Token)->string fail
    {
        if token.kind == .Identifier
        {
            return .stream.names.text(token.value)
        }

        let text = operatorText(token.kind)
        if not text.count
        {
            fail .error("'##' joins a name or an operator, and has something else on its left")
        }

        return text
    }

    mtd rightText(token: Token, afterName: bool)->string fail
    {
        if not afterName
        {
            let text = operatorText(token.kind)
            if not text.count
            {
                fail .error("'##' joins an operator, and has something else on its right")
            }

            return text
        }

        if token.kind == .Identifier or token.kind == .StringLiteral
        {
            return .stream.names.text(token.value)
        }

        // glslang drops a punctuation after a name.
        return isLiteral(token.kind) ? try .literalText(token) : ""
    }
}

#[Swag.Inline]
func isLiteral(kind: TokenKind)->bool => kind >= .IntLiteral and kind <= .StringLiteral

// Returns the tokens from `first` to `end`, excluded. There may be none.
func range(tokens: *const Array!{Token}, first, end: u64)->[..] const Token
{
    return first == end ? [] : tokens.toSlice()[first until end]
}

// Returns the text of an operator `##` can join, or nothing.
private func operatorText(kind: TokenKind)->string
{
    switch kind
    {
    case .Tilde:      return "~"
    case .Bang:       return "!"
    case .Plus:       return "+"
    case .Minus:      return "-"
    case .Star:       return "*"
    case .Slash:      return "/"
    case .Percent:    return "%"
    case .LeftShift:  return "<<"
    case .RightShift: return ">>"
    case .Less:       return "<"
    case .Greater:    return ">"
    case .Ampersand:  return "&"
    case .Caret:      return "^"
    case .Pipe:       return "|"
    case .AndAnd:     return "&&"
    case .XorXor:     return "^^"
    case .OrOr:       return "||"
    case .Equal:      return "="
    default:          return ""
    }
}
