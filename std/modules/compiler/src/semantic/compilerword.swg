#global internal
#global namespace Semantic

using Core, Swag

// Evaluates the words of the compiler, such as `#offsetof`, `#defined` and `#stringof`.

// Returns whether an expression is an array literal, or an array that a literal holds.
private func isPartOfLiteral(body: *const Body, node: NodeId, type: TypeId)->bool
{
    let tree = body.tree()
    if tree.kindOf(node) == .ArrayLiteral
    {
        return true
    }

    var item = node
    while tree.kindOf(item) == .MemberAccessExpr
    {
        item = tree.slot(item, 0)
    }

    return item != node and tree.kindOf(item) == .StructLiteral and body.kindOf(type) == .Array
}

func evaluateCompilerCall(body: *Body, node: NodeId)->Operand
{
    let program  = body.program
    let argument = body.tree().child(node, Slot.CompilerCallOne.Argument)
    var word     = body.operatorOf(node)
    switch word
    {
    case .CompilerSizeOf, .CompilerAlignOf, .CompilerTypeOf, .CompilerDeclType,
         .CompilerNameOf, .CompilerFullNameOf, .CompilerIsConstExpr:
        break

    case .CompilerInject:
        return evaluateInject(body, node, 0)

    case .CompilerSafety, .CompilerSanity:
        var checks: SafetyChecks
        if not readChecks(program, body.unit, argument, ref checks)
        {
            // Another constant, such as the argument of a macro.
            let value = evaluateConstant(body, argument, Native.Invalid, 0)
            if value.isError()
            {
                return value
            }

            if not value.isKnown() or body.kindOf(value.type) != .Enum
            {
                return body.unsupported(argument, "this set of checks")
            }

            checks = cast(SafetyChecks, cast(u16, value.bits & 0xFFFF))
        }

        let active = word == .CompilerSanity ? sanityOf(body.checks) : body.checks
        return Operand.boolean(active & checks == checks)

    case .CompilerHasTag:
        return hasTag(body, argument)

    case .CompilerDefined:
        return isDefined(body, argument)

    case .CompilerInclude:
        return includeFile(body, argument)

    case .CompilerOffsetOf:
        return offsetOf(body, argument)

    case .CompilerLocation:
        return declarationLocation(body, argument)

    case .CompilerRunes:
        return runesOf(body, argument)

    case .CompilerKindOf:
        let value = lookQuietly(body, argument)
        if body.kindOf(value.type) == .Enum
        {
            completeType(program, value.type)
            return infoOf(program, program.types.enumOf(value.type).underlying)
        }

        word = .CompilerTypeOf

    default:
        return body.unsupported(node, "this compiler instruction")
    }

    if word == .CompilerNameOf
    {
        return nameOfExpression(body, argument)
    }

    if word == .CompilerFullNameOf
    {
        return fullNameOf(body, argument)
    }

    if word == .CompilerTypeOf and namesCode(body, argument)
    {
        return Operand.typeName(useLocal(body, body.findLocal(body.nameOf(argument))).type)
    }

    // A field has a type and a size without a value that holds it.
    let field = word != .CompilerIsConstExpr ? fieldOfType(body, argument) : Operand.nothing()

    // The operand is only looked at: the code it needs is dropped.
    let mark        = body.builder.mark()
    let ends        = body.defers.count
    let facts       = saveFacts(body)
    let wasConstant = body.isConstant
    let wasLooking  = body.isLooking
    body.isConstant = false
    body.isLooking  = true
    var value = word == .CompilerTypeOf and body.tree().kindOf(argument) == .GenericArgListExpr
                ? typeOfSpecialized(body, argument)
                : field.kind == .Type ? field : evaluate(body, argument)
    if isLoose(value)
    {
        value = settle(body, value, argument)
    }

    if word == .CompilerDeclType and
       value.kind != .Data and
       value.isValue() and
       isInfoPointer(program, value.type)
    {
        // The type is the one that this description is for, when it is known.
        let tried = beginAttempt(program)
        let known = evaluateConstant(body, argument, value.type, 0)
        endAttempt(program, tried)
        value = known.kind == .Data ? known : value
    }

    body.isConstant = wasConstant
    body.isLooking  = wasLooking
    body.builder.rewind(mark)
    body.defers.resize(ends)
    restoreFacts(body, ref facts)
    if value.isError()
    {
        return value
    }

    if value.kind == .Type and value.second != 0
    {
        return {kind: .Type, type: value.type, first: 1}
    }

    if word == .CompilerIsConstExpr
    {
        return Operand.boolean(value.isKnown() or value.kind == .Type or isPureCall(body, argument))
    }

    if word == .CompilerDeclType
    {
        let type = value.kind == .Type ? value.type : typeOfInfo(program, value)
        if type != Native.Invalid
        {
            completeType(program, type)
            return Operand.typeName(program.types.unnamed(type))
        }
    }

    if value.kind == .Functions and word == .CompilerTypeOf
    {
        let choices = functionsNamed(body, value.first)
        let symbol  = deref ref program.symbols[choices.isEmpty() ? value.first : choices[0]]
        if choices.count > 1
        {
            return rejectAmbiguous(body, argument, symbol.name, choices.toSlice())
        }

        let type = typeOfFunction(body, symbol, argument)
        return type == Native.Invalid ? Operand.error() : {kind: .Type, type: type, first: 1}
    }

    if value.kind == .Generic and word == .CompilerTypeOf
    {
        value = genericType(body, value)
        return value.kind == .Type ? {kind: .Type, type: value.type, first: 1} : rejectNonValue(body, value, argument)
    }

    if value.kind == .Type and value.first != 0 and word == .CompilerTypeOf
    {
        value = infoOf(program, value.type)
    }

    if value.isValue()
    {
        value = settle(body, value, argument)
        if isPartOfLiteral(body, argument, value.type)
        {
            // The literal itself cannot be written.
            value.type = program.types.withFlags(value.type, .Const)
        }
    }
    else if value.kind != .Type
    {
        let id = word == .CompilerSizeOf
                 ? DiagnosticId.SemaErrInvalidSizeof
                 : DiagnosticId.SemaErrInvalidAlignof
        return word == .CompilerTypeOf or word == .CompilerDeclType ? rejectNonValue(body, value, argument) : rejectFamily(body, id, value, argument)
    }

    completeType(program, value.type)
    if word != .CompilerTypeOf and isIncomplete(program, value.type)
    {
        // One of its fields was refused where it is declared.
        return Operand.error()
    }

    let record = body.typeOf(value.type)
    switch word
    {
    case .CompilerSizeOf:
        return Operand.constant(Native.U64, record.size)

    case .CompilerAlignOf:
        return Operand.constant(Native.U64, record.align)

    default:

        // Its members are those of its description.
        return {kind: .Type, type: value.type, first: 1}
    }
}

// Returns whether a type holds a field whose type was refused, so that its size is not known.
private func isIncomplete(program: *Program, type: TypeId)->bool
{
    var held = type
    while program.types.get(held).kind == .Array
    {
        held = program.types.get(held).element
    }

    let kind = program.types.get(held).kind
    if kind != .Struct and kind != .Record
    {
        return false
    }

    let layout = deref program.types.structOf(held)
    for i in layout.fieldCount
    {
        let field = program.types.fields[layout.firstField + i].type
        if field == Native.Invalid or isIncomplete(program, field)
        {
            return true
        }
    }

    return false
}

// Returns a tag of the program, or null.
private func findTag(program: *const Program, name: string)->maybe *const CompilerTag
{
    for ref tag in program.tags where tag.name == name
    {
        return tag
    }

    return null
}

// Evaluates `#gettag(name, type, value)`, where the value is for a tag that does not exist.
private func readTag(body: *Body, node: NodeId)->Operand
{
    let program = body.program
    let list    = body.tree().childList(node, Slot.CompilerCall.Children)
    let name    = convert(body, evaluateConstant(body, list[0], Native.Invalid, 0), Native.String, list[0])
    let type    = resolveType(body, list[1])
    if name.isError() or type == Native.Invalid
    {
        return Operand.error()
    }

    let other = convert(body, evaluateConstant(body, list[2], type, 0), type, list[2])
    let tag   = findTag(program, program.dataText(name))
    if other.isError() or tag == null
    {
        return other
    }

    var value: Operand
    switch tag.kind
    {
    case .Bool:     value = Operand.boolean(tag.bits != 0)
    case .Integer:  value = literalOf(WideInteger.fromBits(tag.bits, true))
    case .Unsigned: value = Operand.constant(Native.U64, tag.bits)
    case .Float:    value = Operand.constant(Native.FloatLiteral, tag.bits)
    case .Text:     value = program.stringOperand(tag.text)
    }

    return convert(body, value, type, list[1])
}

// Evaluates `#include`, the bytes of a file whose path starts at the directory of the source.
private func includeFile(body: *Body, argument: NodeId)->Operand
{
    let program = body.program
    let value   = evaluateConstant(body, argument, Native.Invalid, 0)
    let given   = convert(body, value, Native.String, argument)
    if given.isError()
    {
        return given
    }

    let text = program.dataText(given)
    let path = Path.isRooted(text)
               ? String.from(text)
               : Path.combine(Path.directoryName(program.units[body.unit].source.path.toString()), text)
    let bytes = catch File.readAllBytes(path)
    {
        return body.reject(.SemaErrCompilerError, argument, {"because", Format.toString("cannot read file '%'", path)})
    }

    program.included.add(path)
    let start = program.addData(bytes.count, 16)
    if bytes.count != 0
    {
        Memory.copy(ref program.module.data[start], ref bytes[0], bytes.count)
    }

    return Operand.data(program.types.arrayOf(Native.U8, bytes.count), start)
}

private func hasTag(body: *Body, argument: NodeId)->Operand
{
    let value = evaluateConstant(body, argument, Native.Invalid, 0)
    let text  = convert(body, value, Native.String, argument)
    if text.isError()
    {
        return text
    }

    return Operand.boolean(findTag(body.program, body.program.dataText(text)) != null)
}

private func isDefined(body: *Body, node: NodeId)->Operand
{
    let tree = body.tree()

    // Conditions are applied in the order of the sources, so their outcome cannot depend on one another.
    if body.program.choosing != 0 and not checkDefinedSubject(body, node)
    {
        return Operand.error()
    }

    if tree.kindOf(node) == .Identifier
    {
        let name  = body.nameOf(node)
        let found = findName(body, name)
        let local = body.findLocal(name)
        if local != 0
        {
            body.locals[local - 1].isUsed = true
        }

        return Operand.boolean(local != 0 or found.symbol != 0 or found.owner != Native.Invalid)
    }

    if tree.kindOf(node) != .MemberAccessExpr
    {
        return body.unsupported(node, "'#defined' for this expression")
    }

    // What is before the dot is only looked at.
    let left  = tree.child(node, Slot.MemberAccessExpr.Left)
    let owner = lookQuietly(body, left)
    if owner.isError()
    {
        return Operand.boolean(false)
    }

    let name = body.nameOf(tree.child(node, Slot.MemberAccessExpr.Name))
    completeType(body.program, owner.type)
    return Operand.boolean(hasMember(body, owner, name) or not lookQuietly(body, node).isError())
}

// Returns the offset of a field that others lend in place plus one, or zero.
private func lentOffset(body: *Body, type: TypeId, name: NameId)->u64
{
    let types = ref body.program.types
    completeType(body.program, type)
    let layout = deref types.structOf(type)
    for i in layout.fieldCount
    {
        let field = deref ref types.fields[layout.firstField + i]
        if field.name == name
        {
            return field.offset + 1
        }

        let kind  = types.kindOf(field.type)
        let isIn  = field.isUsing and (kind == .Struct or kind == .Record)
        let inner = isIn ? lentOffset(body, field.type, name) : 0_u64
        if inner != 0
        {
            return field.offset + inner
        }
    }

    return 0
}

private func offsetOf(body: *Body, node: NodeId)->Operand
{
    let tree  = body.tree()
    let local = tree.kindOf(node) == .Identifier ? body.findLocal(body.nameOf(node)) : 0_u32
    if local != 0
    {
        body.locals[local - 1].isUsed = true
        return body.locals[local - 1].isParam
               ? body.unsupported(node, "'#offsetof' for a parameter")
               : Operand.constant(Native.U64, body.locals[local - 1].offset)
    }

    if tree.kindOf(node) != .MemberAccessExpr
    {
        return body.reject(.SemaErrInvalidOffsetof, node)
    }

    let mark  = body.builder.mark()
    let ends  = body.defers.count
    let facts = saveFacts(body)
    let owner = evaluate(body, tree.child(node, Slot.MemberAccessExpr.Left))
    body.builder.rewind(mark)
    body.defers.resize(ends)
    restoreFacts(body, ref facts)
    let kind = owner.isError() ? TypeKind.Invalid : body.kindOf(owner.type)
    if owner.isError()
    {
        return owner
    }

    if kind != .Struct and kind != .Record
    {
        return body.reject(.SemaErrInvalidOffsetof, node)
    }

    completeType(body.program, owner.type)
    let name  = tree.child(node, Slot.MemberAccessExpr.Name)
    let types = ref body.program.types
    let index = findField(types, deref types.structOf(owner.type), body.nameOf(name))
    let lent  = index == NoValue ? lentOffset(body, owner.type, body.nameOf(name)) : 0_u64
    if lent != 0
    {
        return Operand.constant(Native.U64, lent - 1)
    }

    return index == NoValue
           ? body.reject(.SemaErrInvalidOffsetof, node)
           : Operand.constant(Native.U64, types.fields[index].offset)
}

// Evaluates `#runes`, the characters of a known string.
private func runesOf(body: *Body, node: NodeId)->Operand
{
    let program = body.program
    let given   = evaluateConstant(body, node, Native.Invalid, 0)
    if given.isError()
    {
        return given
    }

    if body.kindOf(given.type) != .String
    {
        return body.reject(.SemaErrInvalidType, node, {"type", program.typeName(given.type)}, {"requested-type", "string"})
    }

    let value = convert(body, given, Native.String, node)
    let text  = program.dataText(value)
    let bytes = cast([..] const u8, text)
    var runes: Array!{rune}
    var at    = 0_u64
    while at < bytes.count
    {
        let next = Utf8.decodeRune(bytes[at until bytes.count])
        runes.add(next.c)
        at += Math.max(next.eat, 1)
    }

    let offset = program.addData(runes.count * #sizeof(rune), #sizeof(rune))
    for item, i in runes
    {
        program.writeData(offset + i * #sizeof(rune), #sizeof(rune), cast(u64, cast(u32, item)))
    }

    return {kind: .Data, type: program.types.sliceOf(Native.Rune, .Const), bits: offset, count: runes.count}
}

// Evaluates `#stringof`, which joins the text of types and constants.
func evaluateStringOf(body: *Body, node: NodeId)->Operand
{
    let program = body.program
    if body.operatorOf(node) == .CompilerGetTag
    {
        return readTag(body, node)
    }

    if body.operatorOf(node) != .CompilerStringOf
    {
        return body.unsupported(node, "this compiler instruction")
    }

    var text: String
    let children = body.tree().childList(node, Slot.CompilerCall.Children)
    return joinText(body, children, ref text) ? program.stringOperand(text.toString()) : Operand.error()
}

// Adds the text of types and constants to `text`. Returns false after an error.
func joinText(body: *Body, children: [..] const u32, text: *String)->bool
{
    let program = body.program
    for child in children
    {
        // Code given to a macro is its own text.
        if namesCode(body, child)
        {
            let code        = ref body.codes[useLocal(body, body.findLocal(body.nameOf(child))).first]
            let unit        = body.expansions[code.site.expansion].unit
            var first, last = 0_u32
            program.extentOf(unit, code.node, ref first, ref last)
            let tokens = ref program.units[unit].syntax.tokens
            let start  = tokens.items[first].start
            text.append(program.units[unit].source.slice(start, tokens.items[last].start + tokens.lengthOf(last) - start))
            continue
        }

        // A name that is not constant gives its text, so its value is only looked at.
        let mark        = body.builder.mark()
        let ends        = body.defers.count
        let wasConstant = body.isConstant
        body.isConstant = false
        let value = evaluate(body, child)
        if value.isError()
        {
            body.isConstant = wasConstant
            return false
        }

        body.builder.rewind(mark)
        body.defers.resize(ends)
        defer body.isConstant = wasConstant
        if value.kind == .Type
        {
            text.append(program.typeName(value.type).toString())
        }
        else if body.kindOf(value.type) == .String and value.kind == .Data
        {
            text.append(program.dataText(value))
        }
        else if value.kind == .Constant
        {
            text.append(program.constantText(value).toString())
        }
        else
        {
            // Anything else gives its name.
            let name = nameOfExpression(body, child)
            if name.isError()
            {
                return false
            }

            text.append(program.dataText(name))
        }
    }

    return true
}

private func nameOfExpression(body: *Body, node: NodeId)->Operand
{
    // Returns whether a value names one function at most.
    func isSingle(body: *Body, value: Operand, name, node: NodeId)->bool
    {
        if value.kind != .Functions
        {
            return true
        }

        let choices = functionsNamed(body, value.first)
        if choices.count > 1
        {
            discard rejectAmbiguous(body, node, body.nameOf(name), choices.toSlice())
        }

        return choices.count <= 1
    }

    let tree = body.tree()
    switch tree.kindOf(node)
    {
    case .Identifier:
        let value = evaluate(body, node)
        if value.isError() or not isSingle(body, value, node, node)
        {
            return Operand.error()
        }

        return body.program.stringOperand(value.kind == .Type ? body.program.typeName(value.type).toString() : body.program.names.get(body.nameOf(node)))

    case .MemberAccessExpr:
        let field = fieldOfType(body, node)
        let value = field.kind == .Nothing ? evaluateItemQuietly(body, node) : field
        let name  = tree.slot(node, 1)
        return value.isError() or not isSingle(body, value, name, node)
               ? Operand.error()
               : body.program.stringOperand(body.program.names.get(body.nameOf(name)))

    default:
        let mark  = body.builder.mark()
        let ends  = body.defers.count
        let facts = saveFacts(body)
        let value = evaluate(body, node)
        body.builder.rewind(mark)
        body.defers.resize(ends)
        restoreFacts(body, ref facts)
        if value.kind == .Type
        {
            return body.program.stringOperand(body.program.typeName(value.type).toString())
        }

        return value.isError() ? value : body.reject(.SemaErrFailedNameof, node)
    }
}

// Returns the type of the field that `Struct.field` names, with nothing to hold it, or `Nothing` for anything else.
private func fieldOfType(body: *Body, node: NodeId)->Operand
{
    let tree    = body.tree()
    let program = body.program
    var base    = node
    while tree.kindOf(base) == .MemberAccessExpr
    {
        base = tree.child(base, Slot.MemberAccessExpr.Left)
    }

    if base == node or tree.kindOf(base) != .Identifier and tree.kindOf(base) != .GenericArgListExpr
    {
        return Operand.nothing()
    }

    let left  = tree.child(node, Slot.MemberAccessExpr.Left)
    let field = fieldOfType(body, left)
    let owner = field.kind == .Nothing ? evaluateItemQuietly(body, left) : field
    if owner.kind != .Type
    {
        return owner.isError() ? owner : Operand.nothing()
    }

    completeType(program, owner.type)
    let kind = body.kindOf(owner.type)
    return kind == .Struct or kind == .Record ? typeOfField(body, owner.type, body.nameOf(tree.slot(node, 1)), node) : Operand.nothing()
}

// Returns the type of a field of a struct, or of one that it borrows, or `Nothing`.
private func typeOfField(body: *Body, type: TypeId, name: NameId, node: NodeId)->Operand
{
    let program = body.program
    let layout  = deref program.types.structOf(type)
    let own     = findField(ref program.types, layout, name)
    if own != NoValue
    {
        return Operand.typeName(program.types.fields[own].type)
    }

    let lending = findLending(body, type, name, ref declaresField)
    if lending.other != NoValue
    {
        return rejectLending(body, type, name, lending, node)
    }

    return lending.first == NoValue
           ? Operand.nothing()
           : typeOfField(body, lentType(program, program.types.fields[layout.firstField + lending.first].type), name, node)
}

// Evaluates `#fullnameof`: the name of what an expression refers to, after those of the scopes that hold it.
private func fullNameOf(body: *Body, node: NodeId)->Operand
{
    let program = body.program
    let tree    = body.tree()
    let field   = fieldOfType(body, node)
    let isField = field.kind == .Type
    let value   = field.kind == .Nothing ? evaluateItemQuietly(body, node) : field
    if value.isError()
    {
        return value
    }

    let kind     = tree.kindOf(node)
    let isMember = kind == .MemberAccessExpr
    let name     = isMember or kind == .Identifier ? body.nameOf(isMember ? tree.slot(node, 1) : node) : 0_u32
    if value.kind == .Type and not isField
    {
        return program.stringOperand(fullTypeName(program, value.type).toString())
    }

    if value.kind == .Scope or value.kind == .Functions or value.kind == .Generic
    {
        return program.stringOperand(scopedName(program, value.first).toString())
    }

    if name == 0
    {
        return body.reject(.SemaErrFailedNameof, node)
    }

    if not isMember
    {
        let found = body.findLocal(name) == 0 ? findSymbol(body, name) : 0_u32
        return program.stringOperand(found == 0 ? String.from(program.names.get(name)).toString() : scopedName(program, found).toString())
    }

    // The scope, the enum or the struct that holds a member comes before its name.
    let owner = evaluateItemQuietly(body, tree.child(node, Slot.MemberAccessExpr.Left))
    if owner.isError()
    {
        return owner
    }

    var type = owner.type
    if TypeTable.isAddress(body.kindOf(type))
    {
        type = body.typeOf(type).element
    }

    let first = owner.kind == .Scope ? scopedName(program, owner.first) : fullTypeName(program, type)
    return program.stringOperand(Format.toString("%.%", first.toString(), program.names.get(name)).toString())
}

// Returns a value of an enum that every program finds in the `Swag` namespace.
private func namedConstant(body: *Body, node: NodeId, type, value: string)->Operand
{
    let program = body.program
    let space   = program.find(RootSymbol, program.names.intern("Swag"))
    let found   = symbolOperand(body, program.find(space, program.names.intern(type)), node)
    completeType(program, found.type)
    return enumValue(program, found.type, program.names.intern(value))
}

// Returns what holds the current code for `#scopename`: the type of its `impl`, its function or its
// namespace, or zero. The code of a mixin belongs to what calls it.
private func enclosingScope(body: *Body)->SymbolId
{
    let program   = body.program
    var expansion = body.expansion
    while expansion != 0 and body.expansions[expansion].isMixin
    {
        expansion = body.expansions[expansion].caller
    }

    let isHere   = body.expansions.isEmpty()
    let index    = isHere ? body.function : body.expansions[expansion].function
    let receiver = isHere ? body.receiver : body.expansions[expansion].receiver

    if receiver != Native.Invalid and program.types.kindOf(receiver) == .Struct
    {
        return program.types.structOf(receiver).symbol
    }

    if receiver != Native.Invalid and program.types.kindOf(receiver) == .Enum
    {
        return program.types.enumOf(receiver).symbol
    }

    let isNamed = index != NoValue and
                  program.function(index).symbol != 0 and
                  not program.function(index).isLambda
    var result = isNamed ? program.function(index).symbol : body.parent
    while result != 0 and program.symbols[result].name == 0
    {
        result = program.symbols[result].parent
    }

    return result
}

// Returns the name of a scope after those of the scopes that hold it, without generic arguments.
private func plainScopeName(program: *const Program, scopeSymbol: SymbolId)->String
{
    let symbol = ref program.symbols[scopeSymbol]
    let isMade = symbol.kind == .Struct and symbol.index != 0
    let name   = isMade ? program.generics[program.instances[symbol.index - 1].generic].name : symbol.name

    // A function inside of another one only has its own name.
    var parent = symbol.parent
    while parent != 0 and program.symbols[parent].name == 0 and symbol.kind != .Function
    {
        parent = program.symbols[parent].parent
    }

    if parent == 0 or program.symbols[parent].name == 0 or isModuleSpace(program, parent)
    {
        return String.from(program.names.get(name))
    }

    return Format.toString("%.%", plainScopeName(program, parent).toString(), program.names.get(name))
}

func evaluateCompilerLiteral(body: *Body, node: NodeId)->Operand
{
    let program = body.program
    let token   = body.tree().node(node).token
    switch body.operatorOf(node)
    {
    case .CompilerLine:
        let start = program.units[body.unit].syntax.tokens.items[token].start
        var line  = 1_u64
        for c in program.units[body.unit].source.slice(0, start)
        {
            line += c == '\n' ? 1 : 0
        }

        return Operand.constant(Native.IntegerLiteral, line)

    case .CompilerOs:
        let isAsked = program.isSetup and not program.units[body.unit].isOwn
        return namedConstant(body, node, "TargetOs", (isAsked ? program.target : program.system) == .Windows ? "Windows" : "Linux")

    case .CompilerCommand:
        return namedConstant(body, node, "CompilerCommand", program.hasTests ? "Test" : "Build")

    case .CompilerArch:
        return namedConstant(body, node, "TargetArch", program.machine.name)

    case .CompilerSwcVersion:
        return Operand.constant(Native.IntegerLiteral, CompilerVersion)

    case .CompilerSwagOs:
        return namedConstant(body, node, "TargetOs", #os == Swag.TargetOs.Windows ? "Windows" : "Linux")

    case .CompilerCpu:
        return program.stringOperand(program.cpu.toString())

    case .CompilerBuildCfg:
        return program.stringOperand(program.configuration.toString())

    case .CompilerScopeName:
        let scopeSymbol = enclosingScope(body)
        return scopeSymbol != 0 ? program.stringOperand(plainScopeName(program, scopeSymbol).toString()) : program.stringOperand("")

    case .CompilerSwcRevision:
        return Operand.constant(Native.IntegerLiteral, CompilerRevision)

    case .CompilerSwcBuildNum:
        return Operand.constant(Native.IntegerLiteral, CompilerBuildNum)

    case .CompilerFile:
        return program.stringOperand(program.units[body.unit].source.path.toString())

    case .CompilerCurLocation:
        return expressionLocation(body, node)

    case .CompilerCallerLocation:
        return body.reject(.SemaErrCallerLocationDefaultOnly, node)

    case .CompilerModule:
        return program.stringOperand(moduleName(program, body.unit).toString())

    default:
        return body.unsupported(node, "this compiler word")
    }
}
