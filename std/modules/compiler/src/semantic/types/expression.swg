#global internal
#global namespace Semantic

using Core

private struct BuiltinName
{
    kind: TokenKind
    type: TypeId
}

private const BuiltinNames: [?] BuiltinName =
    [
        {.TypeVoid,   Native.Void},
        {.TypeBool,   Native.Bool},
        {.TypeRune,   Native.Rune},
        {.TypeS8,     Native.S8},
        {.TypeS16,    Native.S16},
        {.TypeS32,    Native.S32},
        {.TypeS64,    Native.S64},
        {.TypeU8,     Native.U8},
        {.TypeU16,    Native.U16},
        {.TypeU32,    Native.U32},
        {.TypeU64,    Native.U64},
        {.TypeF32,    Native.F32},
        {.TypeF64,    Native.F64},
        {.TypeString, Native.String},
        {.TypeAny,    Native.Any}]

// Returns the type a node names, or reports why it names none.
func resolveType(body: *Body, node: NodeId)->TypeId
{
    let tree  = body.tree()
    let types = ref body.program.types
    switch tree.kindOf(node)
    {
    case .Invalid:
        return Native.Invalid

    case .BuiltinType:
        let word = tree.child(node, Slot.BuiltinType.Kind)
        if word == cast(u32, cast(u8, TokenKind.TypeTypeInfo))
        {
            return infoPointer(body.program)
        }

        if word == cast(u32, cast(u8, TokenKind.TypeCString))
        {
            return types.byteText()
        }

        for ref known in BuiltinNames
        {
            if cast(u32, cast(u8, known.kind)) == word
            {
                return known.type
            }
        }

        discard body.unsupported(node, "this type")
        return Native.Invalid

    case .NamedType, .CompilerTypeExpr:
        body.openNode = body.openNode == node ? tree.slot(node, 0) : body.openNode
        return resolveType(body, tree.slot(node, 0))

    case .QualifiedType:
        body.openNode = body.openNode == node ? tree.child(node, Slot.QualifiedType.Type) : body.openNode
        return resolveQualified(body, node)

    case .ValuePointerType:
        let element = resolveType(body, tree.slot(node, 0))
        return element == Native.Invalid ? element : types.pointerTo(element)

    case .BlockPointerType:
        let element = resolveType(body, tree.slot(node, 0))
        return element == Native.Invalid ? element : types.blockPointerTo(element)

    case .SliceType:
        let element = resolveType(body, tree.slot(node, 0))
        if isVoid(types, element)
        {
            body.report(.SemaErrBadSliceElementType, tree.slot(node, 0), {"type", body.program.typeName(element)})
            return Native.Invalid
        }

        return element == Native.Invalid ? element : types.sliceOf(element)

    case .TypedVariadicType:
        let element = resolveType(body, tree.child(node, Slot.TypedVariadicType.Type))
        completeType(body.program, element)
        if isVoid(types, element)
        {
            body.report(.SemaErrBadVariadicElementType, tree.child(node, Slot.TypedVariadicType.Type), {"type", body.program.typeName(element)})
            return Native.Invalid
        }

        return element == Native.Invalid ? element : types.variadicOf(element)

    case .VariadicType:
        return types.variadicOf(Native.Any, .Open)

    case .CurrentReturnType:
        if (body.function != NoValue or body.isConstant) and body.returnType != Native.Invalid
        {
            return body.returnType
        }

        if body.function == NoValue
        {
            body.report(.SemaErrReturntypeOutsideFunction, node)
        }
        else if body.isInferring or body.program.function(body.function).isInferred
        {
            body.report(.SemaErrReturntypeUnknownReturnType, node)
        }

        // Otherwise the type of the result was refused where it is written.
        return Native.Invalid

    case .ArrayType:
        return resolveArray(body, node)

    case .SimdType:
        return resolveVector(body, node)

    case .TupleType:
        return resolveTuple(body, node)

    case .AnonymousStructDecl:
        return resolveRecord(body, node)

    case .AnonymousUnionDecl:
        return resolveUnion(body, node)

    case .LambdaType:
        return resolveLambda(body, node)

    case .Identifier, .MemberAccessExpr, .CompilerCallOne, .GenericArgListExpr:
        let value = evaluate(body, node)
        if value.kind == .Generic
        {
            return bareStruct(body, value.first, node)
        }

        if value.kind == .Type
        {
            return value.type
        }

        if not value.isError()
        {
            discard rejectNotType(body, value, node)
        }

        return Native.Invalid

    case .IntegerLiteral, .HexaLiteral, .BinaryLiteral, .FloatLiteral,
         .SuffixLiteral, .CharacterLiteral, .StringLiteral,
         .BoolLiteral, .NullLiteral, .UnaryExpr, .BinaryExpr, .CallExpr:
        body.report(.SemaErrNotType, node)
        return Native.Invalid

    case .CodeType:
        let given  = tree.child(node, Slot.CodeType.Type)
        let result = given == 0 ? Native.Void : resolveType(body, given)
        if not body.takesCode
        {
            if result != Native.Invalid
            {
                body.report(.SemaErrCodeTypeRestricted, node, {"type", body.program.typeName(types.codeOf(result))})
            }

            return Native.Invalid
        }

        return result == Native.Invalid ? result : types.codeOf(result)

    case .MoveRefType:
        let element = resolveType(body, tree.slot(node, 0))
        if element != Native.Invalid
        {
            let name = Format.toString("#move %", body.program.typeName(element).toString())
            body.report(.SemaErrMoveRefTypeContext, node, {"type", name})
        }

        return Native.Invalid

    default:
        discard body.unsupported(node, "this type")
        return Native.Invalid
    }
}

private func resolveQualified(body: *Body, node: NodeId)->TypeId
{
    let types   = ref body.program.types
    let inner   = resolveType(body, body.tree().child(node, Slot.QualifiedType.Type))
    let isConst = body.tree().node(node).flags & NodeFlag.TypeConst != 0
    let kind    = types.kindOf(inner)
    if inner == Native.Invalid
    {
        return inner
    }

    let isView = kind == .Pointer or
                 kind == .BlockPointer or
                 kind == .CString or
                 kind == .Slice or
                 TypeTable.isDynamic(kind)
    if isConst ? isView or kind == .Array : TypeTable.acceptsMaybe(kind)
    {
        // The type that a strict alias stands for changes, and it is no longer this alias.
        let isPlain = types.get(inner).strict != 0 and (not isConst or kind == .Array or kind == .Pointer or kind == .BlockPointer or kind == .Slice)
        return types.withFlags(isPlain ? types.plainOf(inner) : inner, isConst ? .Const : .Maybe)
    }

    let word = isConst ? "const" : "maybe"
    body.report(.SemaErrBadTypeQualifier, node, {"tok", word}, {"type", body.program.typeName(inner)})
    return Native.Invalid
}

private func isVoid(types: *const TypeTable, type: TypeId)->bool
{
    return types.plainOf(type) == Native.Void
}

// Resolves the type of what is kept in memory, which `void` cannot be.
func resolveStorage(body: *Body, node: NodeId)->TypeId
{
    let type = resolveType(body, node)
    if not isVoid(ref body.program.types, type)
    {
        return type
    }

    body.report(.SemaErrBadStorageType, node, {"type", body.program.typeName(type)})
    return Native.Invalid
}

private func resolveArray(body: *Body, node: NodeId)->TypeId
{
    let tree    = body.tree()
    let types   = ref body.program.types
    let list    = tree.childList(node, Slot.ArrayType.Dimensions)
    let element = resolveType(body, tree.child(node, Slot.ArrayType.Element))
    if element == Native.Invalid
    {
        return element
    }

    if isVoid(types, element)
    {
        body.report(.SemaErrBadArrayElementType, tree.child(node, Slot.ArrayType.Element), {"type", body.program.typeName(element)})
        return Native.Invalid
    }

    completeType(body.program, element)
    if list.count == 0
    {
        if node != body.openNode
        {
            return types.arrayOf(element, 1, .Unsized)
        }

        return types.arrayOf(element, OpenCount)
    }

    var result = element
    var i      = list.count
    while i != 0
    {
        i -= 1
        var indexer = 0_u32
        let count   = evaluateDimension(body, list[i], ref indexer)
        if count == 0
        {
            return Native.Invalid
        }

        result = types.arrayOf(result, count, i + 1 < list.count ? .Joined : .Zero, indexer)
    }

    if types.sizeOf(result) > Swag.U32.Max / 2
    {
        return body.unsupported(node, "an array this large").type
    }

    return result
}

// Returns the number of elements a dimension asks for, or zero after an error.
private func evaluateDimension(outer: *Body, node: NodeId, indexer: *TypeId)->u64
{
    let program = outer.program
    if isTooLarge(outer, node)
    {
        let text = program.tokenText(outer.unit, outer.tree().node(node).token)
        outer.report(.SemaErrLiteralTooBig, node, {"value", decimalOf(text)})
        return 0
    }

    let hasNames = not isLiteral(outer.tree().kindOf(node))
    var inner    = hasNames ? openConstant(outer) : Body.forConstants(program, outer.unit, outer.parent)
    let body     = ref inner
    let value    = evaluate(body, node)
    if hasNames
    {
        closeConstant(outer, body)
    }

    if value.kind == .Type and program.types.kindOf(value.type) == .Enum
    {
        completeType(program, value.type)
        let layout = program.types.enumOf(value.type)

        // The members can be written in any order.
        var known: Array!{bool}
        known.resize(layout.memberCount)
        for i in layout.memberCount
        {
            let bits = program.types.members[layout.firstMember + i].bits
            if bits < layout.memberCount
            {
                known[bits] = true
            }
        }

        for isFound in known
        {
            if not isFound
            {
                let last = Format.toString("%", layout.memberCount - 1)
                body.report(.SemaErrArrayDimEnumNotDense, node, {"type", program.typeName(value.type)}, {"value", last})
                return 0
            }
        }

        deref indexer = value.type
        return layout.memberCount
    }

    let known = requireKnown(body, value, node)
    if known.isError()
    {
        return 0
    }

    let kind = program.types.kindOf(known.type)
    if not TypeTable.isInteger(kind) and kind != .IntegerLiteral
    {
        body.report(.SemaErrArrayDimNotInt, node, {"type", program.typeName(known.type)})
        return 0
    }

    if program.isNegative(known)
    {
        body.report(.SemaErrArrayDimNegative, node, {"value", program.constantText(known)})
        return 0
    }

    if program.wideOf(known).high != 0
    {
        body.report(.SemaErrLiteralTooBig, node, {"value", program.constantText(known)})
        return 0
    }

    if known.bits == 0
    {
        body.report(.SemaErrArrayDimZero, node)
    }

    return known.bits
}

private func resolveTuple(body: *Body, node: NodeId)->TypeId
{
    var fields: Array!{u32}
    for child in body.tree().childList(node, Slot.TupleType.Children)
    {
        let type = resolveType(body, child)
        if type == Native.Invalid
        {
            return type
        }

        completeType(body.program, type)
        fields.add(0)
        fields.add(type)
    }

    return body.program.types.recordOf(fields.toSlice(), .Tuple)
}

private func resolveRecord(body: *Body, node: NodeId)->TypeId
{
    let tree = body.tree()
    let list = tree.child(node, Slot.AnonymousStructDecl.Body)
    var fields, starts: Array!{u32}
    if not collectMembers(body, tree.childList(list, Slot.AggregateBody.Children), ref fields, ref starts)
    {
        return Native.Invalid
    }

    return body.program.types.recordOf(fields.toSlice(), starts: starts.toSlice())
}

private func resolveUnion(body: *Body, node: NodeId)->TypeId
{
    let tree = body.tree()
    let list = tree.child(node, Slot.AnonymousUnionDecl.Body)
    if tree.child(node, Slot.AnonymousUnionDecl.Tag) != 0
    {
        return resolveTagged(body, node)
    }

    var fields, starts: Array!{u32}
    if not collectMembers(body, tree.childList(list, Slot.AggregateBody.Children), ref fields, ref starts)
    {
        return Native.Invalid
    }

    // One field can end with a union. Nothing tells which of several to end.
    var owners: u32
    for i in fields.count / 2 where lifetimeOf(body.program, fields[i * 2 + 1]) != .Zero
    {
        owners += 1
        if owners == 2
        {
            discard body.unsupported(node, "a union with several fields that have a lifetime")
            return Native.Invalid
        }
    }

    return body.program.types.recordOf(fields.toSlice(), .Union, starts.toSlice())
}

// Adds the name and the type of each member of an unnamed struct. Returns false after an error.
//
// `starts` receives where the module data holds the default value of each one, and stays empty when none has any.
private func collectMembers(body: *Body, children: [..] const u32, fields, starts: *Array!{u32})->bool
{
    let tree    = body.tree()
    let program = body.program
    for child in children
    {
        let kind = tree.kindOf(child)
        if kind == .VarDeclList or kind == .TopLevelBlock or kind == .AggregateBody
        {
            if not collectMembers(body, tree.listOf(child, 0), fields, starts)
            {
                return false
            }

            continue
        }

        // Every module can use the members of an unnamed type, which `public` only says.
        if kind == .AccessModifier and
           body.operatorOf(child) == .KwdPublic and
           not (tree.node(child).flags & NodeFlag.AccessReadOnly)
        {
            if not collectMembers(body, [tree.child(child, Slot.AccessModifier.What)], fields, starts)
            {
                return false
            }

            continue
        }

        let init = kind == .SingleVarDecl or kind == .MultiVarDecl ? tree.slot(child, 2) : 0_u32
        if kind != .SingleVarDecl and kind != .MultiVarDecl
        {
            discard body.unsupported(child, "this member of an unnamed struct")
            return false
        }

        let type = resolveType(body, tree.slot(child, 1))
        if type == Native.Invalid
        {
            return false
        }

        completeType(program, type)
        let isUsing = tree.node(child).flags & NodeFlag.VarUsing != 0
        if isUsing and not lendsFields(program, type)
        {
            let token = kind == .SingleVarDecl ? tree.slot(child, 0) : tree.listOf(child, 0)[0]
            program.reportToken(body.unit, .SemaErrUsingMemberType, token, {"type", program.typeName(type)})
            return false
        }

        let lending = isUsing ? LendingName : 0_u32
        let known   = fields.count / 2
        if kind == .SingleVarDecl
        {
            fields.add(program.nameOf(body.unit, tree.slot(child, 0)) | lending)
            fields.add(type)
        }
        else
        {
            for token in tree.listOf(child, 0)
            {
                fields.add(program.nameOf(body.unit, token) | lending)
                fields.add(type)
            }
        }

        var start = NoValue
        if init != 0
        {
            let value = evaluateConstant(body, init, type, 0)
            if value.isError()
            {
                return false
            }

            let record = deref program.types.get(type)
            let offset = program.addData(record.size, record.align)
            body.storeData(offset, value)
            start = cast(u32, offset)
            while starts.count < known
            {
                starts.add(NoValue)
            }
        }

        while (init != 0 or starts.count != 0) and starts.count < fields.count / 2
        {
            starts.add(start)
        }
    }

    return true
}

// Lays out a type that a function type names, unless this is part of its own layout.
private func completeSignature(program: *Program, type: TypeId)
{
    let record = program.types.get(type)
    if record.kind != .Struct or program.types.structs[record.index].state != .Running
    {
        completeType(program, type)
    }
}

private func resolveLambda(body: *Body, node: NodeId)->TypeId
{
    let tree = body.tree()
    if tree.node(node).flags & NodeFlag.FuncMethod != 0
    {
        discard body.unsupported(node, "this function type")
        return Native.Invalid
    }

    var params:   Array!{TypeId}
    var names:    Array!{NameId}
    var defaults: Array!{u32}
    var hasNames, hasDefaults, isWrong: bool
    for child in tree.childList(node, Slot.LambdaType.Params)
    {
        let isParam  = tree.kindOf(child) == .LambdaParam
        let stated   = isParam ? tree.child(child, Slot.LambdaParam.Type) : child
        let isMove   = tree.kindOf(stated) == .MoveRefType
        let typeNode = isMove ? tree.slot(stated, 0) : stated
        let init     = isParam ? tree.child(child, Slot.LambdaParam.Default) : 0_u32
        let isNamed  = isParam and tree.node(child).flags & NodeFlag.LambdaParamNamed != 0
        if typeNode != 0
        {
            params.add(resolveType(body, typeNode))
            if init != 0 and
               params.back() != Native.Invalid and
               not isCallerLocation(body.program, body.unit, init) and
               body.kindOf(params.back()) != .Code
            {
                isWrong = evaluateConstant(body, init, params.back(), 0).isError() or isWrong
            }
        }
        else if isCallerLocation(body.program, body.unit, init)
        {
            params.add(locationType(body.program))
        }
        else
        {
            params.add(settle(body, valueOfType(body, evaluate(body, init)), init).type)
        }

        isWrong = isWrong or params.back() == Native.Invalid
        completeSignature(body.program, params.back())
        names.add(isNamed ? parameterName(body, tree.node(child).token) : 0)
        defaults.add(init)
        params[params.count - 1] |= isMove ? MovedParam : 0
        hasNames    = hasNames or names.back() != 0
        hasDefaults = hasDefaults or init != 0
    }

    if hasDefaults
    {
        defaults.add(body.unit)
        defaults.add(body.parent)
    }

    let resultNode = tree.child(node, Slot.LambdaType.ReturnType)
    let result     = resultNode == 0 ? Native.Void : resolveType(body, resultNode)
    completeSignature(body.program, result)
    if isWrong or result == Native.Invalid
    {
        // It was reported, and nothing else is told about this type.
        return Native.Invalid
    }

    var flags: TypeFlags = tree.node(node).flags & NodeFlag.FuncFallible ? .Fail : .Zero
    let isClosure        = tree.node(node).flags & NodeFlag.FuncClosure != 0
    if body.isNative and not isClosure and flags & .Fail
    {
        discard body.unsupported(node, "a C function that can fail")
        return Native.Invalid
    }

    flags |= body.isNative and not isClosure ? .Native : .Zero
    flags |= body.isWindows and not isClosure ? .Windows : .Zero
    let type = body.program.types.functionOf(params.toSlice(),
                                             result,
                                             flags,
                                             hasNames ? names.toSlice() : [],
                                             hasDefaults ? defaults.toSlice() : [])
    return isClosure ? body.program.types.closureOf(type) : type
}

// Evaluates an initial value for a declared type, or for the type it has when `type` is `Invalid`.
func evaluateInitial(body: *Body, node: NodeId, type: TypeId, name: NameId)->Operand
{
    let isTaken = isTransfer(body, node)
    if type == Native.Invalid
    {
        let value = isTaken ? evaluateGiven(body, node) : valueOfType(body, evaluate(body, node))
        if value.isValue() or value.isError()
        {
            return value
        }

        if value.kind == .Nothing
        {
            return body.reject(.SemaErrNotValueExpr, node)
        }

        return rejectNonValue(body, value, node)
    }

    completeType(body.program, type)
    let previous = openEnum(body, type)
    let value    = isTaken ? evaluateGiven(body, node, type) : evaluate(body, node, type)
    body.bareEnum = previous
    let target = isOpenArray(body.program, type) ? sizedLike(body, type, value.type) : type
    return convert(body, value, target, node, {role: .Initial, name: name})
}

// Returns whether a type is an array whose initial value gives the size.
func isOpenArray(program: *const Program, type: TypeId)->bool => type != Native.Invalid and program.types.get(type).count == OpenCount

// Returns the type of a variable declared as the array `type`, whose size is the one of a value.
private func sizedLike(body: *Body, type, given: TypeId)->TypeId
{
    let types  = ref body.program.types
    let wanted = deref body.typeOf(type)
    let source = deref body.typeOf(given)
    if source.kind != .Array
    {
        // Nothing but an array has a size to give, and the conversion refuses the rest.
        return type
    }

    // The elements can be arrays too, whose sizes the value also gives.
    let isDeep  = not TypeTable.isAggregate(types.kindOf(wanted.element))
    let element = isDeep ? shapedLike(body, source.element, wanted.element) : wanted.element
    return types.arrayOf(element, source.count, wanted.flags & .Const | source.flags & .Joined, source.index)
}

// Returns an array of the shape of `given`, whose last elements are of the type `leaf`.
private func shapedLike(body: *Body, given, leaf: TypeId)->TypeId
{
    let record = deref body.typeOf(given)
    return record.kind == .Array ? body.program.types.arrayOf(shapedLike(body, record.element, leaf), record.count, record.flags & .Joined, record.index) : leaf
}

// Evaluates the condition of a `#static if`, false after an error.
func evaluateStaticCondition(body: *Body, node: NodeId)->bool
{
    let value  = evaluateConstant(body, node, Native.Invalid, 0)
    let result = convert(body, value, Native.Bool, node, {role: .Explicit})
    if not result.isError()
    {
        noteCondition(body, node, result.bits != 0)
    }

    return not result.isError() and result.bits != 0
}

// Handles `#assert`, `#error`, `#warning` and `#print`.
func checkCompilerDiagnostic(body: *Body, node: NodeId)
{
    let list = body.tree().childList(node, Slot.CompilerDiagnostic.Children)
    let word = body.operatorOf(node)
    if word != .CompilerAssert and list.count != 0
    {
        var text: String
        if not joinText(body, list, ref text)
        {
            return
        }

        if word == .CompilerPrint
        {
            body.program.printed.append(text)
            body.program.printed.append("\n")
            return
        }

        if word == .CompilerError
        {
            discard body.rejectToken(.SemaErrCompilerError, node, {"because", text})
            return
        }

        discard warnToken(body, .SemaWarnCompilerWarning, node, {"because", text})
        return
    }

    if word != .CompilerAssert or list.count == 0
    {
        discard body.unsupported(node, "this compiler instruction")
        return
    }

    let value  = evaluateConstant(body, list[0], Native.Invalid, 0)
    let result = convert(body, value, Native.Bool, list[0], {role: .Explicit})
    if not result.isError() and result.bits == 0
    {
        body.report(.SemaErrCompilerAssert, node)
    }
}
