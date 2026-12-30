#global #[Swag.StrictSafety]
#global private

using Core

// Names, and the words that start with a hash.
#test
{
    requireToken("x", .Identifier)
    requireToken("_x", .Identifier)
    requireToken("x_1", .Identifier)
    requireToken("X9", .Identifier)
    requireToken("_9", .Identifier)
    requireToken("_", .KwdUnnamed)
    requireToken("#Mine", .SharpIdentifier)
    requireToken("#M", .SharpIdentifier)
    requireToken("#[", .SymAttrStart)
    requireKinds("a.b", [.Identifier, .SymDot, .Identifier])
}

// The longest symbol wins.
#test
{
    requireKinds("....", [.SymDotDotDot, .SymDot])
    requireKinds(".. .", [.SymDotDot, .SymDot])
    requireKinds("<<==", [.SymLowerLowerEqual, .SymEqual])
    requireKinds("<<<", [.SymLowerLower, .SymLess])
    requireKinds("<==>", [.SymLessEqual, .SymEqualGreater])
    requireKinds("<=>=", [.SymLessEqualGreater, .SymEqual])
    requireKinds(">>>=", [.SymGreaterGreater, .SymGreaterEqual])
    requireKinds("===", [.SymEqualEqual, .SymEqual])
    requireKinds("==>", [.SymEqualEqual, .SymGreater])
    requireKinds("-->", [.SymMinus, .SymMinusGreater])
    requireKinds("&&&", [.SymAmpersandAmpersand, .SymAmpersand])
    requireKinds("|||", [.SymPipePipe, .SymPipe])
    requireKinds("??.", [.SymQuestion, .SymQuestionDot])
    requireKinds("!==", [.SymBangEqual, .SymEqual])
    requireKinds("*/", [.SymAsterisk, .SymSlash])
    requireKinds("~^=", [.SymTilde, .SymCircumflexEqual])
}

// Positions and lengths point at the text of each token.
#test
{
    let lexed = lexText("  let name=10 // end")
    Swag.require(lexed.unit.tokens.items.count == 5)
    Swag.require(lexed.textOf(0) == "let")
    Swag.require(lexed.textOf(1) == "name")
    Swag.require(lexed.textOf(2) == "=")
    Swag.require(lexed.textOf(3) == "10")
    Swag.require(lexed.textOf(4) == "")
    Swag.require(lexed.unit.tokens.items[0].start == 2)
    Swag.require(lexed.unit.tokens.items[3].start == 11)
    Swag.require(lexed.unit.tokens.items[4].start == 20)
}

// The flags state what separates two tokens.
#test
{
    let lexed = lexText("a b\nc\t\r\n d/**/e/**/ f /**/g // x\nh/*\n*/i")
    let expected: [?] TokenFlags = [
        .Zero,                         // a
        .BlankBefore,                  // b
        .BlankBefore | .EolBefore,     // c
        .BlankBefore | .EolBefore,     // d
        .BlankBefore,                  // e, after a comment
        .BlankBefore,                  // f
        .BlankBefore,                  // g, after a comment
        .BlankBefore | .EolBefore,     // h
        .BlankBefore | .EolBefore,     // i, after a comment of two lines
        .Zero                          // end
        ]

    Swag.require(lexed.unit.tokens.items.count == expected.count)
    for flags, i in expected
    {
        Swag.require(lexed.flagsOf(i) == flags, Format.toString("token %: %", i, lexed.flagsOf(i)))
    }
}

// The end marker carries the flags of what precedes it.
#test
{
    Swag.require(lexText("").unit.tokens.items.count == 1)
    Swag.require(lexText("").flagsOf(0) == .Zero)
    Swag.require(lexText("a\n").flagsOf(1) == (.BlankBefore | .EolBefore))
    Swag.require(lexText("a // x").flagsOf(1) == .BlankBefore)
}

// A second source replaces the content of a unit, long tokens and errors included.
#test
{
    var text: String
    for _ in 70000
    {
        text.append("a")
    }

    let long  = SourceFile.fromText("long.swg", text)
    let wrong = SourceFile.fromText("wrong.swg", "0x")
    let short = SourceFile.fromText("short.swg", "b")
    var unit: SyntaxUnit
    unit.lex(ref long)
    Swag.require(unit.tokens.lengthOf(0) == 70000)
    unit.lex(ref wrong)
    Swag.require(unit.diagnostics.hasErrors())
    unit.lex(ref short)
    Swag.require(not unit.diagnostics.hasErrors() and unit.diagnostics.items.isEmpty())
    Swag.require(unit.tokens.items.count == 2 and unit.tokens.lengthOf(0) == 1)
}

// The runtime owns the names that start with two underscores.
#test
{
    let message = "identifier '__x' is reserved; [help] rename it without the '__' prefix, which belongs to compiler and runtime internals"
    requireDiagnostic("a __x", .LexErrReservedIdentifier, 2, 3, message)

    let allowed = lexText("__x", {allowReserved: true})
    Swag.require(allowed.unit.diagnostics.items.isEmpty())
    Swag.require(allowed.unit.tokens.items[0].kind == .Identifier)

    // The option reaches the parser, for a declaration and for its uses.
    let runtime = SourceFile.fromText("math.swg", "namespace __Math\n{\n    func half(x: f64)->f64 => x * 0.5\n}\n\nfunc use()->f64 => __Math.half(3)\n")
    var unit: SyntaxUnit
    unit.parse(ref runtime, {allowReserved: true})
    Swag.require(unit.diagnostics.items.isEmpty())
    unit.parse(ref runtime)
    Swag.require(unit.diagnostics.errorCount == 2)
}
