#global private

using Core

private func textOf(source: *const SourceFile, unit: *const SyntaxUnit, token: TokenId)->string
{
    return source.slice(unit.tokens.items[token].start, unit.tokens.lengthOf(token))
}

// Writes a node as `(Kind child child)`, a name or a literal as its source.
private func write(out: *String, source: *const SourceFile, unit: *const SyntaxUnit, node: NodeId)
{
    let item = unit.tree.node(node)
    if item.kind == .Identifier or
       item.kind == .IntegerLiteral or
       item.kind == .StringLiteral or
       item.kind == .BuiltinType
    {
        deref out += textOf(source, unit, item.token)
        return
    }

    deref out += "("
    let kind = Format.toString("%", item.kind)
    deref out += kind.toString()["AstKind.".count until kind.count]
    var children: Array!{NodeId}
    unit.tree.children(node, ref children)
    for child in children
    {
        deref out += " "
        write(out, source, unit, child)
    }

    deref out += ")"
}

// Returns the declarations of `text`, which must parse without error.
private func shape(text: string)->String
{
    let source = SourceFile.fromText("test.swg", text)
    var unit: SyntaxUnit
    unit.parse(ref source)
    Swag.require(not unit.diagnostics.hasErrors())
    var result: String
    for child in unit.tree.listOf(unit.tree.root, 2)
    {
        write(ref result, ref source, ref unit, child)
    }

    return result
}

private func expression(text: string)->String
{
    const Prefix = "(SingleVarDecl ".count
    let full = shape(Format.toString("const x = %", text))
    return String.from(full.toString()[Prefix until full.count - 1])
}

// Returns the names of the errors of `text`, notes left out.
private func errors(text: string)->String
{
    let source = SourceFile.fromText("test.swg", text)
    var unit: SyntaxUnit
    unit.parse(ref source)
    var result: String
    for ref item in unit.diagnostics.items where item.severity == .Error
    {
        if not result.isEmpty()
        {
            result += " "
        }

        result += item.id.name()
    }

    return result
}

#test
{
    // Multiplication binds tighter than addition, which binds tighter than a comparison.
    Swag.require(expression("a + b * c") == "(BinaryExpr a (BinaryExpr b c))")
    Swag.require(expression("a - b - c") == "(BinaryExpr (BinaryExpr a b) c)")
    Swag.require(expression("a + b < c and d or e") == "(LogicalExpr (LogicalExpr (RelationalExpr (BinaryExpr a b) c) d) e)")
    Swag.require(expression("-a * b") == "(BinaryExpr (UnaryExpr a) b)")
}

#test
{
    // The conditional forms bind to the right.
    Swag.require(expression("a ? b : c ? d : e") == "(ConditionalExpr a b (ConditionalExpr c d e))")
    Swag.require(expression("a orelse b orelse c") == "(NullCoalescingExpr a (NullCoalescingExpr b c))")
}

#test
{
    // A call, an index and a member read apply to what is glued before them.
    Swag.require(expression("a.b(1)[2]") == "(IndexExpr (CallExpr (MemberAccessExpr a b) 1) 2)")
    Swag.require(expression("a[1, 2]") == "(IndexListExpr a 1 2)")
    Swag.require(expression("a[1,]") == expression("a[1]"))
    Swag.require(expression("a[1, 2,]") == expression("a[1, 2]"))
    Swag.require(expression("cast(s32, a,)") == expression("cast(s32, a)"))
    Swag.require(shape("const A = 1, const B = true,") == shape("const A = 1\nconst B = true"))
    Swag.require(expression("a?.b.c") == "(OptionalChainExpr (MemberAccessExpr (MemberAccessExpr a b) c))")
    Swag.require(expression("make!{s32}(1)") == "(CallExpr (GenericArgListExpr make s32) 1)")
}

#test
{
    let named = expression("f(a: 1)")
    Swag.require(expression("f(a:1)") == named)
    Swag.require(expression("f(a :1)") == named)
    Swag.require(expression("f(a : 1)") == named)
    Swag.require(expression("f(c ? a : b, b : 2)") == "(CallExpr f (ConditionalExpr c a b) (NamedArgument 2))")
}

#test
{
    // A type constructor applies to all that follows it.
    Swag.require(shape("var x: [4] *const T") == "(SingleVarDecl (ArrayType 4 (QualifiedType (ValuePointerType (NamedType T)))))")
    Swag.require(shape("var x: maybe [..] u8") == "(SingleVarDecl (QualifiedType (SliceType u8)))")
    Swag.require(shape("var x: func(s32)->bool") == "(SingleVarDecl (LambdaType (LambdaParam s32) bool))")
}

#test
{
    let text     = """
        func f(a: s32)->s32
        {
        if a < 0 { return 1 }
        return a
        }
        """
    let expected = "(FunctionDecl (FunctionParamList (SingleVarDecl s32)) s32 (EmbeddedBlock (IfStmt (RelationalExpr a 0) (EmbeddedBlock (ReturnStmt 1))) (ReturnStmt a)))"
    Swag.require(shape(text) == expected)
}

#test
{
    Swag.require(expression("a is not T") == "(UnaryExpr (IsTypeExpr a T))")
    Swag.require(errors("const x = a is not T == b") == "parser_err_chained_comparison")
    Swag.require(errors("const x = a orelse b is not T") == "parser_err_orelse_before_operator")
    Swag.require(errors("func f() { if a is not T as b {} }") == "parser_err_type_pattern_binding_position")
}

#test
{
    Swag.require(shape("func f()->T{ return {1} }") == shape("func f()->T { return {1} }"))
    Swag.require(expression("func()->T{ return {1} }") == expression("func()->T { return {1} }"))
}

#test
{
    Swag.require(shape("func f(x, y: s32, z: s32 = 3,) {}") == shape("func f(x, y: s32, z: s32 = 3) {}"))
    Swag.require(shape("var a: [2,] s32") == shape("var a: [2] s32"))
    Swag.require(shape("var a: [2, 3,] s32") == shape("var a: [2, 3] s32"))
    Swag.require(shape("interface I { mtd a(), mtd b(), }") == shape("interface I { mtd a()\n mtd b() }"))

    const WithCommas = "struct S { x: s32, const K = 1, using base: Base, public y: s32, #[Example] z: u8, }"
    const WithLines  = "struct S { x: s32\nconst K = 1\nusing base: Base\npublic y: s32\n#[Example] z: u8 }"
    Swag.require(shape(WithCommas) == shape(WithLines))
}

#test
{
    // The value of `if value is T as name` becomes a declaration.
    let text = "func f() { if a is T as b { } }"
    Swag.require(shape(text) == "(FunctionDecl (FunctionParamList) (EmbeddedBlock (IfVarDecl (SingleVarDecl (IsTypeExpr a T)) (EmbeddedBlock))))")
}

#test
{
    Swag.require(errors("var a: s32 = )") == "parser_err_unexpected_token")
    Swag.require(errors("func f() { if a = 1 { } }") == "parser_err_assign_in_condition")
    Swag.require(errors("func f() { switch a { } }") == "parser_err_switch_missing_case")
    Swag.require(errors("var a: s32? = 1") == "parser_err_nullable_suffix")
}

#test
{
    // One error does not hide the next declaration.
    let source = SourceFile.fromText("test.swg", "var a = ]\nvar b = 1\n")
    var unit: SyntaxUnit
    unit.parse(ref source)
    Swag.require(unit.diagnostics.errorCount == 1)
    let items = unit.tree.listOf(unit.tree.root, 2)
    Swag.require(textOf(ref source, ref unit, unit.tree.slot(items[items.count - 1], 0)) == "b")
}

#test
{
    // Any prefix of a source parses to its end, whatever it cuts.
    let text = "struct S!{T} where T == s32 { a: [2] T = [1, 2], b: func(s32)->s32 }\nfunc f(x: s32 = 4) fail { for i in 0 to 3 { catch g(ref x) as e { switch x { case 1, 2: break\n    default: break } } } }\n"
    for length in text.count
    {
        let source = SourceFile.fromText("test.swg", text[0 until length])
        var unit: SyntaxUnit
        unit.parse(ref source)
        Swag.require(unit.tree.root != 0)
    }
}

#test
{
    // A unit is reusable, and an excluded source has no tree.
    var unit: SyntaxUnit
    let first  = SourceFile.fromText("a.swg", "var a = 1")
    let second = SourceFile.fromText("b.swg", "#global if false\nvar b = 1")
    unit.parse(ref first)
    let count = unit.tree.nodes.count
    unit.parse(ref second)
    unit.parse(ref first)
    Swag.require(unit.tree.nodes.count == count and not unit.diagnostics.hasErrors())
}

// Returns `count` times `unit`.
private func repeat(unit: string, count: u64)->String
{
    var result: String
    for count
    {
        result += unit
    }

    return result
}

#test
{
    // Endless nesting ends with one error, on any construct a source can nest.
    let units: [?] string = ["(", "not (", "[", "f(", "a orelse ", "a ? ", "func()=>", "cast(u8, ", "{a: "]
    for unit in units
    {
        Swag.require(errors(Format.toString("var x = %", repeat(unit, 20_000))) == "parser_err_nesting_too_deep")
    }

    Swag.require(errors(Format.toString("var x: %", repeat("*", 20_000))) == "parser_err_nesting_too_deep")
    Swag.require(errors(repeat("namespace A { ", 20_000)) == "parser_err_nesting_too_deep")
    Swag.require(errors(Format.toString("func f() { %", repeat("scope { ", 20_000))) == "parser_err_nesting_too_deep")
    Swag.require(errors(Format.toString("func f() { %", repeat("if a { } else ", 20_000))) == "parser_err_nesting_too_deep")
    Swag.require(errors(repeat("struct A { ", 20_000)) == "parser_err_nesting_too_deep")
}

#test
{
    // The tree of a chain is as deep as the chain is long, so its length is bounded too.
    let links: [?] string = ["a + ", "a and ", "a.", "a[0].", "a().", "a is s32 and "]
    for link in links
    {
        Swag.require(errors(Format.toString("var x = %a", repeat(link, 3000))).isEmpty())
        Swag.require(errors(Format.toString("var x = %a", repeat(link, 20_000))) == "parser_err_chain_too_long")
    }

    // The chains of the operands do not add up when they are not one in the other.
    let sum = Format.toString("%a", repeat("a + ", 4000))
    Swag.require(errors(Format.toString("var x = f(%, %)", sum, sum)).isEmpty())
    Swag.require(errors(Format.toString("var x = [%, %]", sum, sum)).isEmpty())
    Swag.require(errors(Format.toString("var x = (%a) * a", repeat("(a + a) + ", 4000))).isEmpty())
}

#test
{
    // Each function with a `#fwd` parameter is in the tree twice, with all that it holds.
    func nested(count: u64)->String
    {
        return Format.toString("% %", repeat("func f(x: #fwd V) { ", count), repeat("} ", count))
    }

    Swag.require(errors(nested(6)).isEmpty())
    Swag.require(errors(nested(200)) == "parser_err_nested_forwards")
}

#test
{
    // A host chooses the limits.
    func errorOf(text: string, options: ParseOptions)->String
    {
        let source = SourceFile.fromText("test.swg", text)
        var unit: SyntaxUnit
        unit.parse(ref source, parseOptions: options)
        Swag.require(unit.diagnostics.items.count == 1)
        return unit.diagnostics.items[0].message
    }

    let nesting = errorOf("var x = ((((((1))))))", {maxNesting: 8})
    Swag.require(nesting.startsWith("source nests too deeply here; it accepts 8 levels"))
    let chain = errorOf("var x = a + b + c + d", {maxLinks: 2})
    Swag.require(chain.startsWith("expression chain accepts 2 operators, accesses and calls"))
    let forward = errorOf("func f(x: #fwd V) { func g(x: #fwd V) { } }", {maxForwards: 1})
    Swag.require(forward.startsWith("functions with a '#fwd' parameter accept a depth of 1"))
}

#test
{
    // A message counts the arguments it expects and those it found.
    let source = SourceFile.fromText("test.swg", "#assert(true, false)")
    var unit: SyntaxUnit
    unit.parse(ref source)
    Swag.require(unit.diagnostics.items[0].message == "'#assert' accepts 1 argument, found 2")
}

#test
{
    // The words of a clause are ordinary names in a condition.
    Swag.require(shape("func f(v: *T) where ends .x where lends v to g where v keeps v { }").toString() ==
                 "(FunctionDecl (FunctionParamList (SingleVarDecl (ValuePointerType (NamedType T)))) (ClauseDecl (AutoMemberAccessExpr x)) (ClauseDecl v g) (ClauseDecl v v) (EmbeddedBlock))")
    Swag.require(shape("func f() where ends any T where ends tls where result from a or b.c { }").toString() ==
                 "(FunctionDecl (FunctionParamList) (ClauseDecl (NamedType T)) (ClauseDecl) (ClauseDecl a (MemberAccessExpr b c)) (EmbeddedBlock))")
    Swag.require(shape("func f(v: *T) where result keeps v.x where result from v { }").toString() ==
                 "(FunctionDecl (FunctionParamList (SingleVarDecl (ValuePointerType (NamedType T)))) (ClauseDecl (MemberAccessExpr v x)) (ClauseDecl v) (EmbeddedBlock))")
    Swag.require(shape("func f(v, w: T) where v.y apart from w, x where apart { }").toString() ==
                 "(FunctionDecl (FunctionParamList (MultiVarDecl (NamedType T))) (ClauseDecl (MemberAccessExpr v y) w x) (ConstraintExpr apart) (EmbeddedBlock))")
    Swag.require(errors("func f(v: T) where v apart w { }") == "parser_err_clause_needs_word")
    Swag.require(shape("func f() where never touches disk where result == 1 where on(1) where locks.x { }").toString() ==
                 "(FunctionDecl (FunctionParamList) (ClauseDecl touches disk) (ConstraintExpr (RelationalExpr result 1)) (ConstraintExpr (CallExpr on 1)) (ConstraintExpr (MemberAccessExpr locks x)) (EmbeddedBlock))")
    Swag.require(errors("func f(v: *T) where result v { }") == "parser_err_clause_needs_word")
    Swag.require(shape("func f(v: *T) where lends v { }").toString() ==
                 "(FunctionDecl (FunctionParamList (SingleVarDecl (ValuePointerType (NamedType T)))) (ClauseDecl v) (EmbeddedBlock))")

    // Only a function has clauses.
    Swag.require(not errors("struct S where ends any T { x: s32 }").isEmpty())
}
