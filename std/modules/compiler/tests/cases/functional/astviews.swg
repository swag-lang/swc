#global #[Swag.StrictSafety]
#global private

func textOfNode(source: *const SourceFile, unit: *const SyntaxUnit, node: NodeId)->string
{
    let token = unit.tree.node(node).token
    return source.slice(unit.tokens.items[token].start, unit.tokens.lengthOf(token))
}

#test
{
    let source = SourceFile.fromText("typed.swg", "func matches!{T}(x: T)->bool => 1 + 2 == 3 and x in (4, 5)")
    var unit: SyntaxUnit
    unit.parse(ref source)
    Swag.require(not unit.diagnostics.hasErrors())

    let tree = ref unit.tree
    let declarations = tree.listOf(tree.root, cast(u32, Slot.File.Children))
    let declaration = tree.functionDecl(declarations[0])
    Swag.require(source.slice(unit.tokens.items[declaration.name].start, unit.tokens.lengthOf(declaration.name)) == "matches")
    Swag.require(declaration.genericParams.count == 1 and declaration.constraints.count == 0)
    Swag.require(tree.kindOf(declaration.params) == .FunctionParamList)
    Swag.require(tree.kindOf(declaration.returnType) == .BuiltinType)

    let {left: comparison, right: membership} = tree.logicalExpr(declaration.body)
    let {left: addition, right: limit} = tree.relationalExpr(comparison)
    let binary = tree.binaryExpr(addition)
    #assert(#defined(binary.left) and not #defined(binary.items))
    #assert(#sizeof(SyntaxNode) == 16)
    Swag.require(textOfNode(ref source, ref unit, binary.left) == "1")
    Swag.require(textOfNode(ref source, ref unit, binary.right) == "2")
    Swag.require(textOfNode(ref source, ref unit, limit) == "3")

    let {value, items} = tree.membershipExpr(membership)
    Swag.require(textOfNode(ref source, ref unit, value) == "x")
    Swag.require(items.count == 2)
    Swag.require(textOfNode(ref source, ref unit, items[0]) == "4")
    Swag.require(textOfNode(ref source, ref unit, items[1]) == "5")
}

#[Swag.Safety(.Assert, false)]
#test
{
    let source = SourceFile.fromText("wrong.swg", "const value = 1 == 2")
    var unit: SyntaxUnit
    unit.parse(ref source)
    Swag.require(not unit.diagnostics.hasErrors())

    let tree = ref unit.tree
    let declaration = tree.listOf(tree.root, cast(u32, Slot.File.Children))[0]
    let comparison  = tree.slot(declaration, cast(u32, Slot.SingleVarDecl.Init))
    Swag.require(tree.kindOf(comparison) == .RelationalExpr)
    let rejected = Swag.catchPanic(func|tree, comparison|() { discard tree.binaryExpr(comparison) })
    Swag.require(rejected.raised)
}
