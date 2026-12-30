#global public

using Core, Pixel

// Provides syntax highlighting for Swag source code.
struct RichEditLexerSwag
{
    public
    {
        // Identifies a syntax style emitted by the Swag lexer.
        #[Swag.Incomplete]
        enum Style: RichEditStyleRef
        {
            Default          // Text no other style claims.
            Comment          // Line and block comments.
            Keyword          // Keywords, modifiers, and constants such as `true`.
            Control          // Control-flow keywords such as `if` and `for`.
            Intrinsic        // Intrinsics and special operator functions.
            Builtin          // Compiler builtin functions such as `Swag.sqrt` and `Swag.memcpy`.
            Function         // Function calls and compiler functions.
            Preprocessor     // Compiler directives, compiler globals, and attributes.
            CharEscape       // Compiler constants such as `#os` and `#file`.
            Type             // Built-in type names.
            Class            // User-defined type names.
            String           // String literals.
            Character        // Character literals.
            Numeric          // Numeric literals.
            Error            // Malformed tokens.
            Namespace        // The built-in `Swag` namespace.
        }
    }

    // Identifies the lexical state carried between lines.
    #[Swag.Incomplete]
    enum State: s32
    {
        Default                // Text with no more specific lexical state.
        LineComment            // Text in a line comment.
        Comment                // Text in a block comment.
        Keyword                // A language keyword outside the control-flow group.
        Declaration            // A declaration keyword such as `struct`, `func`, or `let`.
        Control                // A control-flow keyword or operator such as `if`, `return`, or `and`.
        Intrinsic              // A compiler intrinsic or special operator function.
        Namespace              // Built-in `Swag` namespace.
        Builtin                // Compiler builtin function.
        Compiler               // A compiler constant such as `#os` or `#file`.
        CompilerFunction       // A compiler-provided function.
        CompilerGlobal         // A compiler-provided global value.
        CompilerStatement      // A compiler directive or statement.
        Modifier               // A declaration modifier such as `#test`.
        FunctionCall           // The name of a function call.
        FunctionSpecOp         // The name of a special operator function.
        Type                   // A built-in type name.
        StorageModifier        // An access or storage keyword such as `public` or `readonly`.
        UserType               // The name of a user-defined type.
        Constant               // A built-in constant such as `true`, `false`, or `null`.
        String                 // A quoted string literal.
        RawString              // A raw string literal.
        Character              // A character literal.
        Numeric                // A decimal integer literal.
        NumericHex             // A hexadecimal integer literal.
        NumericBin             // A binary integer literal.
        NumericFrac            // A fractional numeric literal.
        Attribute              // An attribute name.
        Error                  // A token the lexer marks as invalid.
        MultilineString        // An escaped triple-quoted string.
        MultilineRawString     // A raw triple-quoted string.
    }

    mapStyles: [State] Style

    mapWords: HashTable!{string, State}
}

impl RichEditLexerSwag
{
    // Initializes the Swag vocabulary before lexing lines without an editor.
    mtd initialize()
    {
        using RichEditLexerSwag.Style
        .mapStyles[State.LineComment]        = Comment
        .mapStyles[State.Comment]            = Comment
        .mapStyles[State.Keyword]            = Keyword
        .mapStyles[State.Control]            = Control
        .mapStyles[State.Declaration]        = Keyword
        .mapStyles[State.Intrinsic]          = Intrinsic
        .mapStyles[State.Namespace]          = Namespace
        .mapStyles[State.Builtin]            = Builtin
        .mapStyles[State.CompilerFunction]   = Function
        .mapStyles[State.CompilerGlobal]     = Preprocessor
        .mapStyles[State.CompilerStatement]  = Preprocessor
        .mapStyles[State.Compiler]           = CharEscape
        .mapStyles[State.Modifier]           = Keyword
        .mapStyles[State.FunctionSpecOp]     = Intrinsic
        .mapStyles[State.Type]               = Type
        .mapStyles[State.StorageModifier]    = Keyword
        .mapStyles[State.UserType]           = Class
        .mapStyles[State.FunctionCall]       = Function
        .mapStyles[State.Constant]           = Keyword
        .mapStyles[State.String]             = String
        .mapStyles[State.RawString]          = String
        .mapStyles[State.MultilineString]    = String
        .mapStyles[State.MultilineRawString] = String
        .mapStyles[State.Character]          = Character
        .mapStyles[State.Numeric]            = Numeric
        .mapStyles[State.NumericFrac]        = Numeric
        .mapStyles[State.NumericHex]         = Numeric
        .mapStyles[State.NumericBin]         = Numeric
        .mapStyles[State.Attribute]          = Preprocessor
        .mapStyles[State.Error]              = Error

        // Keep compiler spellings aligned with the syntax tables of the compiler module.
        .addWords(.Control, [
            "if", "else", "for", "while", "parallel", "switch", "defer", "scope", "where", "break",
            "fallthrough", "unreachable", "return", "case", "continue", "default", "and", "or", "orelse",
            "not", "to", "until", "in", "as", "is", "do"])

        .addWords(.Keyword, [
            "using", "with", "cast", "assume", "try", "catch", "expect", "unwrap", "fail", "discard", "destructure",
            "late", "tls", "groupshared", "global", "ref", "deref", "maybe", "export", "generated", "location", "link", "version"])

        .addWords(.Declaration, [
            "enum", "struct", "union", "impl", "interface", "func", "mtd", "namespace", "alias", "attr",
            "var", "let", "const"])

        .addWords(.StorageModifier, [
            "public", "private", "internal", "readonly"])

        .addWords(.Constant, [
            "true", "false", "null"])

        .addWords(.Type, [
            "me", "_", "any", "void", "rune", "f32", "f64", "s8", "s16", "s32", "s64", "u8", "u16", "u32",
            "u64", "bool", "string", "cstring", "typeinfo"])

        .addWords(.Modifier, [
            "#prom", "#wrap", "#nodrop", "#copy", "#move", "#relocate", "#fwd", "#complete", "#fail",
            "#nofail", "#bit", "#unconst", "#raw", "#simd"])

        .addWords(.CompilerFunction, [
            "#run", "#test", "#init", "#drop", "#main", "#premain"])

        .addWords(.CompilerGlobal, ["#global"])

        .addWords(.CompilerStatement, [
            "#load", "#assert", "#print", "#error", "#warning", "#foreignlib", "#import", "#inject",
            "#static"])

        .addWords(.Compiler, [
            "#cfg", "#command", "#os", "#arch", "#cpu", "#gpu", "#module", "#file", "#line", "#scopename",
            "#curlocation", "#callerlocation", "#swcversion", "#swcrevision", "#swcbuildnum", "#swagos"])

        .addWords(.Intrinsic, [
            "#include", "#code", "#type", "#uniq0", "#uniq1", "#uniq2", "#uniq3", "#uniq4", "#uniq5",
            "#uniq6", "#uniq7", "#uniq8", "#uniq9", "#defined", "#offsetof", "#alignof", "#sizeof",
            "#typeof", "#kindof", "#stringof", "#nameof", "#fullnameof", "#isconstexpr", "#location",
            "#decltype", "#returntype", "#hastag", "#gettag", "#runes", "#safety", "#sanity",
            "Swag.stringCmp", "Swag.typeCmp", "Swag.getContext", "Swag.compiler", "Swag.setContext",
            "Swag.print", "Swag.compilerError", "Swag.compilerWarning", "Swag.breakpoint", "Swag.assert",
            "Swag.require", "Swag.prove", "Swag.check", "Swag.panic", "Swag.safetyPanic", "Swag.init", "Swag.drop",
            "Swag.postMove", "Swag.postCopy", "Swag.kindOf", "Swag.makeSlice", "Swag.makeString",
            "Swag.makeAny", "Swag.makeInterface", "Swag.tableOf", "Swag.shaderOf", "Swag.__shaderLink", "Swag.args", "Swag.jit",
            "Swag.runtimeFlags", "Swag.processInfo", "Swag.modules",
            "Swag.vecDotAddPairs", "Swag.vecCross", "Swag.vecDot", "Swag.vecLength", "Swag.vecNormalized"])

        .addWords(.Builtin, [
            "Swag.byteSwap", "Swag.countOnes", "Swag.trailingZeros", "Swag.leadingZeros", "Swag.rol",
            "Swag.ror", "Swag.min", "Swag.max", "Swag.sqrt", "Swag.sin", "Swag.cos", "Swag.tan",
            "Swag.sinh", "Swag.cosh", "Swag.tanh", "Swag.asin", "Swag.acos", "Swag.atan", "Swag.atan2",
            "Swag.log", "Swag.log2", "Swag.log10", "Swag.floor", "Swag.ceil", "Swag.trunc", "Swag.round",
            "Swag.abs", "Swag.exp", "Swag.exp2", "Swag.pow", "Swag.mulAdd", "Swag.fusedMulAdd", "Swag.mulWide", "Swag.memcpy",
            "Swag.memmove", "Swag.memset", "Swag.memcmp", "Swag.prefetch", "Swag.__x64CpuId",
            "Swag.__x64ReadXcr0", "Swag.atomicAdd", "Swag.atomicAnd", "Swag.atomicOr", "Swag.atomicXor",
            "Swag.atomicExchange", "Swag.atomicCompareExchange", "Swag.atomicLoad", "Swag.atomicStore",
            "Swag.vecSplat", "Swag.vecSplatWide", "Swag.vecHalfLo", "Swag.vecHalfHi", "Swag.vecJoin", "Swag.vecSatAdd", "Swag.vecSatSub", "Swag.vecNarrowSatU", "Swag.vecNarrowSatS",
            "Swag.vecInterleaveLo", "Swag.vecInterleaveHi", "Swag.vecWidenLo", "Swag.vecWidenHi",
            "Swag.vecAvgRound", "Swag.vecMultiplyAdd52Low", "Swag.vecMultiplyAdd52High",
            "Swag.vecCarrylessMul", "Swag.vecCarrylessMul2XorPair", "Swag.vecCarrylessMul2XorQuad",
            "Swag.vecCarrylessProductSum16", "Swag.vecWeightedByteSums", "Swag.vecSha1Schedule1",
            "Swag.vecSha1Schedule2", "Swag.vecSha1NextE", "Swag.vecSha1Rounds4", "Swag.vecSha256Schedule1",
            "Swag.vecSha256Schedule2", "Swag.vecSha256Rounds2", "Swag.vecAesEncryptRound",
            "Swag.vecAesEncryptLastRound", "Swag.vecAesDecryptRound", "Swag.vecAesDecryptLastRound",
            "Swag.vecAesInverseMixColumns", "Swag.vecMulAddPairs", "Swag.vecMulAddPairsSat",
            "Swag.vecSumAbsDiff", "Swag.vecMulHigh", "Swag.vecMulRoundQ15", "Swag.vecReduceAdd", "Swag.vecReduceMin",
            "Swag.vecReduceMax", "Swag.vecReduceAnd", "Swag.vecReduceOr", "Swag.vecReduceXor",
            "Swag.vecTruncToS32", "Swag.vecGather", "Swag.vecPermute", "Swag.vecShuffle",
            "Swag.vecShuffle2", "Swag.vecAlign", "Swag.vecSelect", "Swag.vecMask", "Swag.vecAny",
            "Swag.vecAll", "Swag.vecRotateRight"])

        .addWords(.FunctionSpecOp, [
            "opSlice", "opBinary", "opBinaryRight", "opUnary", "opAssign", "opIndexAssign", "opIndexSet",
            "opCast", "opCount", "opData", "opVisit", "opInit", "opEquals", "opCompare", "opPostCopy",
            "opPostMove", "opDrop", "opSet", "opSetLiteral", "opIndex", "opIndexPtr"])
    }

    // Contrast every syntax color is guaranteed to reach against the editor's ground, which
    // is the WCAG ratio for body text: code is read for longer than any label of the
    // interface, so it does not get a lower bar.
    private const SyntaxContrast = 4.5_f32

    // Returns `argb` moved until it is readable on `ground`, keeping its hue.
    //
    // The hues below belong to the language, not to the theme: a reader who has learned that
    // green is a comment keeps that knowledge when the interface turns white. What the theme
    // decides is how far each hue has to travel to stay legible, and on a dark ground these
    // values already clear the bar, so the familiar palette is left exactly as it is.
    private func onGround(argb: u32, ground: Color)->Color
    {
        var result = Color.fromArgb(argb)
        result.ensureContrast(ground, SyntaxContrast)
        return result
    }

    // Returns the syntax foreground colors indexed by [[Gui.RichEditLexerSwag.Style]].
    // Styled tokens are adjusted for contrast against `ground`. Style zero uses `text`.
    func syntaxColors(ground, text: Color)->[Style.count] Color
    {
        using RichEditLexerSwag.Style
        var result: #returntype
        result[cast(u64, Default)]      = text
        result[cast(u64, Comment)]      = onGround(0xFF7AA86A, ground)
        result[cast(u64, Keyword)]      = onGround(0xFF74AAE0, ground)
        result[cast(u64, Control)]      = onGround(0xFFC48FD0, ground)
        result[cast(u64, Intrinsic)]    = onGround(0xFFCBB45C, ground)
        result[cast(u64, Namespace)]    = onGround(0xFF94A3B8, ground)
        result[cast(u64, Builtin)]      = onGround(0xFFE8A06A, ground)
        result[cast(u64, Function)]     = onGround(0xFFE8A06A, ground)
        result[cast(u64, Preprocessor)] = onGround(0xFF9A9AA6, ground)
        result[cast(u64, CharEscape)]   = onGround(0xFFCBB45C, ground)
        result[cast(u64, Type)]         = onGround(0xFFE0B464, ground)
        result[cast(u64, Class)]        = onGround(0xFF56C2B3, ground)
        result[cast(u64, String)]       = onGround(0xFFE0937C, ground)
        result[cast(u64, Character)]    = onGround(0xFFE0937C, ground)
        result[cast(u64, Numeric)]      = onGround(0xFF9EC98F, ground)
        result[cast(u64, Error)]        = onGround(0xFFFF6666, ground)
        return result
    }
}

impl IRichEditLexer for RichEditLexerSwag
{
    mtd impl setup(_: *RichEditCtrl)
    {
        .initialize()
    }

    mtd impl setupTheme(ed: *RichEditCtrl)
    {
        let colors = syntaxColors(ed.themeColors().richEdit_Bk, ed.themeColors().richEdit_Text)
        for color, style in colors where style != cast(u64, RichEditLexerSwag.Style.Default)
        {
            ed.styles[style].colFg = color
        }
    }

    mtd impl insertRune(ed: *RichEditCtrl, ch: rune)->bool
    {
        // Smart return
        if ch == '\n'
        {
            let cp          = ed.selectionStart()
            let line        = unwrap ed.lines[cp.lineIndex]
            var str: String = "\n"

            if cp.charPosInLine
            {
                var cpt = 0_u64
                while cpt < line.chars.count and Unicode.isSpace(line.chars[cpt])
                {
                    str += line.chars[cpt]
                    cpt += 1
                }

                if cpt < line.chars.count and line.chars[cpt] == '{'
                {
                    str += '\t'_rune
                }
            }

            ed.pushUndo()
            ed.insertText(str)
            ed.popUndo()
            ed.ensureCaretIsVisible()
            return true
        }

        return false
    }

    mtd impl compute(linePrev: maybe *RichEditLine, line: *RichEditLine, lineNext: maybe *RichEditLine)
    {
        let previous = linePrev ? linePrev.lexerState() : 0
        var state    = cast(State, previous & StateMask)
        var rawNext  = (previous & RawNextFlag) != 0
        var depth    = linePrev ? linePrev.lexerCptCmt : 0
        var seek     = 0_u64
        while seek < line.length()
        {
            let first = seek
            let c     = sourceRune(line, seek)
            let next  = sourceRune(line, seek + 1)
            switch state
            {
            case .Comment:
                if c == '/' and next == '*'
                {
                    depth += 1
                    seek  += 2
                }
                else if c == '*' and next == '/'
                {
                    depth -= 1
                    seek  += 2
                    if depth == 0
                    {
                        state = .Default
                    }
                }
                else
                {
                    seek += 1
                }

                .paint(line, first, seek, .Comment)

            case .MultilineString, .MultilineRawString:
                let quoted = quotedEnd(line, seek, '"', triple: true, raw: state == .MultilineRawString)
                .paint(line, first, quoted.end, state)
                seek = quoted.end
                if quoted.closed
                {
                    seek  = .paintQuotedSuffix(line, seek, state)
                    state = .Default
                }

            case .Attribute:
                if c == '"' or c == '\''
                {
                    let quoted  = quotedEnd(line, seek + 1, c)
                    let literal = c == '"' ? State.String : State.Character
                    seek = quoted.end
                    .paint(line, first, seek, literal)
                    if quoted.closed
                    {
                        seek = .paintQuotedSuffix(line, seek, literal)
                    }
                }
                else if matchesSwagNamespace(line, seek) and
                        (seek == 0 or not isSwagWordRune(sourceRune(line, seek - 1)))
                {
                    .paint(line, seek, seek + 4, .Namespace)
                    .paint(line, seek + 4, seek + 5, .Default)
                    seek += 5
                }
                else
                {
                    seek += 1
                    .paint(line, first, seek, .Attribute)
                    if c == '['
                    {
                        depth += 1
                    }
                    else if c == ']'
                    {
                        depth -= 1
                        if depth == 0
                        {
                            state = .Default
                        }
                    }
                }

            default:
                if Unicode.isSpace(c)
                {
                    seek += 1
                    .paint(line, first, seek, .Default)
                    continue
                }

                if c == '/' and next == '/'
                {
                    .paint(line, first, line.length(), .LineComment)
                    seek = line.length()
                    continue
                }

                if c == '/' and next == '*'
                {
                    depth = 1
                    state = .Comment
                    seek  += 2
                    .paint(line, first, seek, .Comment)
                    continue
                }

                let raw = rawNext
                rawNext = false
                if c == '#' and next == '['
                {
                    state = .Attribute
                    depth = 1
                    seek  += 2
                    .paint(line, first, seek, state)
                }
                else if c == '"' or c == '\''
                {
                    let triple  = c == '"' and next == '"' and sourceRune(line, seek + 2) == '"'
                    let quoted  = quotedEnd(line, seek + (triple ? 3 : 1), c, triple, raw and c == '"')
                    let literal = c == '"' ? State.String : State.Character
                    seek = quoted.end
                    .paint(line, first, seek, literal)
                    if quoted.closed
                    {
                        seek = .paintQuotedSuffix(line, seek, literal)
                    }
                    else if triple
                    {
                        state = raw ? .MultilineRawString : .MultilineString
                    }
                }
                else if isDecimalDigit(c)
                {
                    seek = numberEnd(line, seek)
                    .paint(line, first, seek, .Numeric)
                }
                else if Unicode.isLetter(c) or c == '_' or c == '#'
                {
                    var word: String
                    if c == '#'
                    {
                        word += c
                        seek += 1
                    }

                    while isSwagWordRune(sourceRune(line, seek)) or
                          (word == "Swag" and sourceRune(line, seek) == '.')
                    {
                        word += sourceRune(line, seek)
                        seek += 1
                    }

                    let token = .wordState(word, sourceRune(line, seek))
                    rawNext = word == "#raw"
                    if word.startsWith("Swag.")
                    {
                        .paint(line, first, first + 4, .Namespace)
                        .paint(line, first + 4, first + 5, .Default)
                        .paint(line, first + 5, seek, token)
                    }
                    else
                    {
                        .paint(line, first, seek, token)
                    }
                }
                else
                {
                    seek += 1
                    .paint(line, first, seek, .Default)
                }
            }
        }

        let stateChanged = line.setLexerState(cast(s32, state) | (rawNext ? RawNextFlag : 0))
        let depthChanged = line.lexerCptCmt != depth
        line.lexerCptCmt = depth
        if (stateChanged or depthChanged) and lineNext
        {
            lineNext.markStyleDirty()
        }
    }
}

private impl RichEditLexerSwag
{
    const RawNextFlag = 1_s32 << 8
    const StateMask   = RawNextFlag - 1

    mtd addWords(state: State, words: [..] const string)
    {
        for word in words
        {
            .mapWords.add(word, state)
        }
    }

    mtd paint(line: *RichEditLine, first, end: u64, state: State)
    {
        for index in first until end
        {
            line.setStyleAt(index, cast(RichEditStyleRef, .mapStyles[state]))
        }
    }

    // The marker keeps the literal's style, as in a number. The suffix is a type
    // name or an identifier, with the same style it uses after a numeric literal.
    mtd paintQuotedSuffix(line: *RichEditLine, marker: u64, literal: State)->u64
    {
        let next = sourceRune(line, marker + 1)
        if sourceRune(line, marker) != '_' or (not Unicode.isLetter(next) and next != '_')
        {
            return marker
        }

        var seek = marker + 1
        var word: String
        while isSwagWordRune(sourceRune(line, seek))
        {
            word += sourceRune(line, seek)
            seek += 1
        }

        .paint(line, marker, marker + 1, literal)
        .paint(line, marker + 1, seek, .wordState(word, 0))
        return seek
    }

    mtd wordState(word: string, next: rune)->State
    {
        if let entry = .mapWords.tryFind(word)
        {
            return entry.value
        }

        let name = Utf8.startsWith(word, "Swag.") ? Tokenize.eatCount(word, 5) : word
        if name.count and Latin1.isUpper(name[0])
        {
            return .UserType
        }

        return name.count and next == '(' and (Latin1.isLetter(name[0]) or name[0] == '_') ? .FunctionCall : .Default
    }
}

private func sourceRune(line: *RichEditLine, index: u64)->rune => index < line.length() ? line.runeAt(index) : 0
private func isSwagWordRune(value: rune)->bool => Unicode.isLetterOrDigit(value) or value == '_'
private func isDecimalDigit(value: rune)->bool => value >= '0' and value <= '9'

private func matchesSwagNamespace(line: *RichEditLine, at: u64)->bool
{
    return sourceRune(line, at) == 'S' and
           sourceRune(line, at + 1) == 'w' and
           sourceRune(line, at + 2) == 'a' and
           sourceRune(line, at + 3) == 'g' and
           sourceRune(line, at + 4) == '.'
}

// Scans a quoted run including its closing delimiter, if it appears on this line.
private func quotedEnd(line: *RichEditLine, start: u64, quote: rune, triple = false, raw = false)->struct {end: u64, closed: bool}
{
    var seek = start
    while seek < line.length()
    {
        let c = line.runeAt(seek)
        if c == '\\' and not raw
        {
            seek = Math.min(seek + 2, line.length())
            continue
        }

        if c == quote and (not triple or (sourceRune(line, seek + 1) == quote and sourceRune(line, seek + 2) == quote))
        {
            return {seek + (triple ? 3 : 1), true}
        }

        seek += 1
    }

    return {seek, false}
}

private func numberEnd(line: *RichEditLine, first: u64)->u64
{
    var seek   = first + 1
    let prefix = Unicode.toLower(sourceRune(line, seek))
    if line.runeAt(first) == '0' and (prefix == 'x' or prefix == 'b')
    {
        seek += 1
        while seek < line.length()
        {
            let c = line.runeAt(seek)
            if c != '_' and (prefix == 'x' ? not (Unicode.isLatin1(c) and Latin1.isHexDigit(cast(u8, c))) : c != '0' and c != '1')
            {
                break
            }

            seek += 1
        }

        return seek
    }

    while isDecimalDigit(sourceRune(line, seek)) or sourceRune(line, seek) == '_'
    {
        seek += 1
    }

    if sourceRune(line, seek) == '.' and isDecimalDigit(sourceRune(line, seek + 1))
    {
        seek += 1
        while isDecimalDigit(sourceRune(line, seek)) or sourceRune(line, seek) == '_'
        {
            seek += 1
        }
    }

    if Unicode.toLower(sourceRune(line, seek)) == 'e'
    {
        seek += 1
        let sign = sourceRune(line, seek)
        if sign == '+' or sign == '-'
        {
            seek += 1
        }

        while isDecimalDigit(sourceRune(line, seek)) or sourceRune(line, seek) == '_'
        {
            seek += 1
        }
    }

    return seek
}
