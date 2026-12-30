#global internal
#global namespace Doc

using Core

// Writes the names of types as the pages show them, with the complete name of each declaration.
//
// It works from the syntax alone. A type that depends on a compilation keeps the text of the source, and
// `isExact` then says so.
struct TypeWriter
{
    result:  *String
    reader:  *const DeclReader
    place:   DeclId     // Scope the names are looked up in
    isExact: bool
    depth:   u32     // Constants between the value and the first one
}

impl TypeWriter
{
    private const MaxDepth = 32_u32

    // Writes the type of a field or of a constant.
    mtd writeTypeOf(decl: *const Decl)
    {
        let tree = .reader.tree
        var type: NodeId
        var init: NodeId
        switch tree.kindOf(decl.node)
        {
        case .SingleVarDecl:
            type = Semantic.child(tree, decl.node, Slot.SingleVarDecl.Type)
            init = Semantic.child(tree, decl.node, Slot.SingleVarDecl.Init)

        case .MultiVarDecl:
            type = Semantic.child(tree, decl.node, Slot.MultiVarDecl.Type)
            init = Semantic.child(tree, decl.node, Slot.MultiVarDecl.Init)

        default:
            break
        }

        if type
        {
            .write(type, init)
        }
        else if init
        {
            .writeTypeOfValue(init)
        }
        else
        {
            .isExact = false
        }
    }

    // Writes a type. `init` is the value whose length an array without dimension takes, or zero.
    //
    // `isConst` says that a `const` applies to it. A type constructor writes it before its operand.
    mtd write(node: NodeId, init: NodeId = 0, isConst = false, inReturnType = false)
    {
        let tree = .reader.tree
        switch tree.kindOf(node)
        {
        case .BuiltinType:
            .writeConst(isConst)
            .result.append(.reader.table.textOf(.reader.file, tree.node(node).token))

        case .NamedType:
            .write(tree.slot(node, 0), init, isConst, inReturnType)

        case .Identifier, .MemberAccessExpr:
            .writeName(node, isConst, inReturnType)

        case .GenericArgListExpr:
            .writeConst(isConst)
            .writeGeneric(node)

        case .QualifiedType:
            let flags = tree.node(node).flags
            .result.append(flags & NodeFlag.TypeMaybe ? "maybe " : "")
            let first = .result.length
            .write(tree.slot(node, 0), init, isConst or flags & NodeFlag.TypeConst != 0, inReturnType)

            // An alias can already say it.
            if flags & NodeFlag.TypeMaybe and hasAt(deref .result, first, "maybe ")
            {
                .result.remove(first, 6)
            }

        case .ParenExpr:
            .write(tree.slot(node, 0), init, isConst, inReturnType)

        case .ValuePointerType:
            .result.append("*")
            .writeOperand(tree.slot(node, 0), isConst, inReturnType)

        case .BlockPointerType:
            .result.append("[*] ")
            .writeOperand(tree.slot(node, 0), isConst, inReturnType)

        case .MoveRefType:
            .result.append("#move ")
            .writeOperand(tree.slot(node, 0), isConst, inReturnType)

        case .SliceType:
            .result.append("[..] ")
            .writeOperand(tree.slot(node, 0), isConst, inReturnType)

        case .ArrayType:
            .writeArray(node, init, isConst, inReturnType)

        case .TypedVariadicType:
            .write(tree.slot(node, 0), inReturnType: inReturnType)
            .result.append("...")

        case .VariadicType:
            .result.append("...")

        case .LambdaType:
            .writeConst(isConst)
            .result.append(inReturnType ? "(" : "")
            .writeFunction(node)
            .result.append(inReturnType ? ")" : "")

        case .AnonymousStructDecl:
            .writeConst(isConst)
            .result.append("struct ")
            .writeAnonymous(Semantic.child(tree, node, Slot.AnonymousStructDecl.Body))

        case .AnonymousUnionDecl:
            .writeConst(isConst)
            .writeAnonymous(Semantic.child(tree, node, Slot.AnonymousUnionDecl.Body))

        case .CodeType:
            .result.append("#code")
            .isExact = .isExact and Semantic.child(tree, node, Slot.CodeType.Type) == 0

        default:
            .writeConst(isConst)
            .writeSource(node)
        }
    }

    private mtd writeConst(isConst: bool)
    {
        .result.append(isConst ? "const " : "")
    }

    // Writes the name of a declaration, or what an alias stands for.
    private mtd writeName(node: NodeId, isConst, inReturnType: bool)
    {
        let table = .reader.table
        let found = table.resolve(.reader.file, .place, node)
        if found == 0 or .depth > MaxDepth
        {
            .writeConst(isConst)
            .writeSource(node)
            return
        }

        let decl = ref table.decls[found]
        if decl.kind != .Alias or decl.isStrict
        {
            .writeConst(isConst)
            .result.append(table.nameOf(found))
            return
        }

        let owner = DeclReader.of(table, decl.file)
        var inner = TypeWriter{.result, ref owner, decl.parent, true, .depth + 1}
        inner.write(Semantic.child(owner.tree, decl.node, Slot.AliasDecl.Target), 0, isConst, inReturnType)
        .isExact = .isExact and inner.isExact
    }

    private mtd writeSource(node: NodeId)
    {
        .result.append(.reader.textOf(node))
        .isExact = false
    }

    // Writes what a type constructor applies to.
    private mtd writeOperand(node: NodeId, isConst, inReturnType: bool)
    {
        let isWrapped = isConst and isConstructor(.reader.tree, node)
        .writeConst(isConst)
        .result.append(isWrapped ? "(" : "")
        .write(node, inReturnType: inReturnType and not isWrapped)
        .result.append(isWrapped ? ")" : "")
    }

    private mtd writeGeneric(node: NodeId)
    {
        let tree      = .reader.tree
        let arguments = Semantic.childList(tree, node, Slot.GenericArgListExpr.Arguments)
        .write(Semantic.child(tree, node, Slot.GenericArgListExpr.What))
        .result.append("!{")
        for argument, i in arguments
        {
            .result.append(i ? ", " : "")
            .writeArgument(argument)
        }

        .writeDefaults(node, arguments.count)
        .result.append("}")
    }

    private mtd writeArgument(node: NodeId)
    {
        let tree  = .reader.tree
        let kind  = tree.kindOf(node)
        let found = kind == .Identifier or kind == .MemberAccessExpr ? .reader.table.resolve(.reader.file, .place, node) : 0_u32
        if kind == .NamedArgument
        {
            .writeArgument(tree.slot(node, 0))
        }
        else if kind == .CompilerTypeExpr
        {
            .result.append("#type ")
            .write(tree.slot(node, 0))
        }
        else if found and .reader.table.decls[found].kind == .Constant
        {
            let value = evaluateInteger(.reader.table, .reader.file, .place, node)
            .writeInteger(value.value, value.isKnown, node)
        }
        else if kind == .IntegerLiteral or kind == .BoolLiteral
        {
            .result.append(.reader.textOf(node))
        }
        else
        {
            .write(node)
        }
    }

    // Writes the arguments that a generic type gives itself after the `count` first ones.
    private mtd writeDefaults(node: NodeId, count: u64)
    {
        let tree  = .reader.tree
        let table = .reader.table
        let found = table.resolve(.reader.file, .place, Semantic.child(tree, node, Slot.GenericArgListExpr.What))
        if found == 0 or table.decls[found].kind != .Struct
        {
            return
        }

        let owner  = DeclReader.of(table, table.decls[found].file)
        let isType = owner.tree.kindOf(table.decls[found].node) == .StructDecl
        let params = owner.tree.listOf(table.decls[found].node, isType ? cast(u32, Slot.StructDecl.GenericParams) : cast(u32, Slot.UnionDecl.GenericParams))
        for i in count until Math.max(params.count, count)
        {
            // Both kinds of parameters keep their default value in the second slot.
            let value = owner.tree.slot(params[i], 1)
            var inner = TypeWriter{.result, ref owner, table.decls[found].parent, true, 0}
            .result.append(i ? ", " : "")
            if value
            {
                inner.writeArgument(value)
            }

            .isExact = .isExact and value != 0 and inner.isExact
        }
    }

    private mtd writeInteger(value: s64, isKnown: bool, node: NodeId)
    {
        if isKnown
        {
            .result.append(Format.toString("%", value))
        }
        else
        {
            .writeSource(node)
        }
    }

    private mtd writeArray(node, init: NodeId, isConst, inReturnType: bool)
    {
        let tree       = .reader.tree
        let dimensions = Semantic.childList(tree, node, Slot.ArrayType.Dimensions)
        let element    = Semantic.child(tree, node, Slot.ArrayType.Element)
        .result.append("[")
        if dimensions.count == 0
        {
            // The initial value gives the length.
            let isList = init and tree.kindOf(init) == .ArrayLiteral
            .result.append(isList ? Format.toString("%", Semantic.childList(tree, init, Slot.ArrayLiteral.Children).count).toString() : "?")
            .isExact = .isExact and isList
        }

        for dimension, i in dimensions
        {
            .result.append(i ? ", " : "")
            let value = evaluateInteger(.reader.table, .reader.file, .place, dimension)
            if value.isKnown
            {
                .writeInteger(value.value, true, dimension)
            }
            else
            {
                // An enum can index an array.
                .write(dimension)
            }
        }

        .result.append(tree.kindOf(element) == .ArrayType and not isConst ? "]" : "] ")
        .writeOperand(element, isConst, inReturnType)
    }

    private mtd writeFunction(node: NodeId)
    {
        let tree  = .reader.tree
        let flags = tree.node(node).flags
        .result.append(flags & NodeFlag.FuncMethod ? "mtd" : "func")
        .result.append(flags & NodeFlag.FuncClosure ? "||(" : "(")
        for param, i in Semantic.childList(tree, node, Slot.LambdaType.Params)
        {
            .result.append(i ? ", " : "")
            if tree.kindOf(param) != .LambdaParam
            {
                .write(param)
                continue
            }

            if tree.node(param).flags & NodeFlag.LambdaParamNamed
            {
                .result.append(.reader.table.textOf(.reader.file, tree.node(param).token))
                .result.append(": ")
            }

            .write(Semantic.child(tree, param, Slot.LambdaParam.Type))
        }

        .result.append(")")
        let type   = Semantic.child(tree, node, Slot.LambdaType.ReturnType)
        let isVoid = tree.kindOf(type) == .BuiltinType and tree.slot(type, 0) == cast(u32, TokenKind.TypeVoid)
        if type and not isVoid
        {
            .result.append("->")
            .write(type, inReturnType: true)
        }

        .result.append(flags & NodeFlag.FuncFallible ? " fail" : "")
    }

    private mtd writeAnonymous(body: NodeId)
    {
        let tree   = .reader.tree
        var isNext = false
        .result.append("{")
        if body
        {
            for field in Semantic.childList(tree, body, Slot.AggregateBody.Children)
            {
                .writeFields(field, ref isNext)
            }
        }

        .result.append("}")
    }

    private mtd writeFields(node: NodeId, isNext: *bool)
    {
        let tree = .reader.tree
        switch tree.kindOf(node)
        {
        case .VarDeclList:
            for child in Semantic.childList(tree, node, Slot.VarDeclList.Children)
            {
                .writeFields(child, isNext)
            }

        case .SingleVarDecl:
            .writeField(Semantic.child(tree, node, Slot.SingleVarDecl.Name), Semantic.child(tree, node, Slot.SingleVarDecl.Type), isNext)

        case .MultiVarDecl:
            for name in Semantic.childList(tree, node, Slot.MultiVarDecl.Names)
            {
                .writeField(name, Semantic.child(tree, node, Slot.MultiVarDecl.Type), isNext)
            }

        case .TaggedUnionCase:
            .writeFields(Semantic.child(tree, node, Slot.TaggedUnionCase.Member), isNext)

        case .AttributeList:
            .writeFields(Semantic.child(tree, node, Slot.AttributeList.Body), isNext)

        default:
            .isExact = false
        }
    }

    private mtd writeField(name: TokenId, type: NodeId, isNext: *bool)
    {
        .result.append(deref isNext ? ", " : "")
        .result.append(.reader.table.textOf(.reader.file, name))
        .result.append(": ")
        deref isNext = true
        if type
        {
            .write(type)
        }
        else
        {
            .isExact = false
        }
    }

    // Writes the type of a value that says it: a literal, a conversion or an initializer.
    private mtd writeTypeOfValue(node: NodeId)
    {
        let tree = .reader.tree
        switch tree.kindOf(node)
        {
        case .IntegerLiteral, .HexaLiteral, .BinaryLiteral:
            .result.append("s32")

        case .FloatLiteral:
            .result.append("f32")

        case .StringLiteral:
            .result.append("string")

        case .CharacterLiteral:
            .result.append("rune")

        case .BoolLiteral, .LogicalExpr, .RelationalExpr, .MembershipExpr:
            .result.append("bool")

        case .SuffixLiteral:
            .write(Semantic.child(tree, node, Slot.SuffixLiteral.Suffix))

        case .ParenExpr, .InitializerExpr, .UnaryExpr, .CompilerRunExpr:
            .writeTypeOfValue(tree.slot(node, 0))

        case .CastExpr:
            .write(Semantic.child(tree, node, Slot.CastExpr.Type))

        case .StructInitializerList:
            .write(Semantic.child(tree, node, Slot.StructInitializerList.What))

        case .ConditionalExpr:
            .writeTypeOfValue(Semantic.child(tree, node, Slot.ConditionalExpr.Then))

        case .BinaryExpr:

            // A number without suffix takes the type of the other side.
            let left = Semantic.child(tree, node, Slot.BinaryExpr.Left)
            .writeTypeOfValue(isPlainNumber(tree, left) ? Semantic.child(tree, node, Slot.BinaryExpr.Right) : left)

        case .Identifier, .MemberAccessExpr:
            .writeTypeOfName(node)

        default:
            .isExact = false
        }
    }

    private mtd writeTypeOfName(node: NodeId)
    {
        let table = .reader.table
        let found = table.resolve(.reader.file, .place, node)
        if found == 0 or .depth > MaxDepth
        {
            .isExact = false
            return
        }

        let decl = ref table.decls[found]
        if decl.kind == .EnumValue
        {
            .result.append(table.nameOf(decl.parent))
        }
        else if decl.kind == .Constant and decl.node != 0
        {
            let owner = DeclReader.of(table, decl.file)
            var inner = TypeWriter{.result, ref owner, decl.parent, true, .depth + 1}
            inner.writeTypeOf(decl)
            .isExact = .isExact and inner.isExact
        }
        else
        {
            .isExact = false
        }
    }
}

// Returns whether a type is written as a mark before another one.
private func isConstructor(tree: *const SyntaxTree, node: NodeId)->bool
{
    switch tree.kindOf(node)
    {
    case .ValuePointerType, .BlockPointerType, .MoveRefType, .SliceType, .ArrayType: return true
    case .ParenExpr:     return isConstructor(tree, tree.slot(node, 0))
    case .QualifiedType: return tree.node(node).flags & NodeFlag.TypeMaybe == 0 and isConstructor(tree, tree.slot(node, 0))
    default:             return false
    }
}

private func isPlainNumber(tree: *const SyntaxTree, node: NodeId)->bool
{
    switch tree.kindOf(node)
    {
    case .IntegerLiteral, .HexaLiteral, .BinaryLiteral, .FloatLiteral: return true
    case .ParenExpr, .UnaryExpr: return isPlainNumber(tree, tree.slot(node, 0))
    case .BinaryExpr: return isPlainNumber(tree, Semantic.child(tree, node, Slot.BinaryExpr.Left)) and isPlainNumber(tree, Semantic.child(tree, node, Slot.BinaryExpr.Right))
    default: return false
    }
}
