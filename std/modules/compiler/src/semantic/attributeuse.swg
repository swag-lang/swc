#global internal
#global namespace Semantic

using Core

// Holds one attribute written in front of a declaration.
//
// Its name and its arguments are only looked at once every declaration is known.
struct AttributeUse
{
    unit:       u32                 // Source
    item:       NodeId              // The attribute
    name:       NodeId              // Its name
    call:       NodeId              // Its arguments, or zero
    group:      NodeId              // What it is written in front of
    place:      SymbolId            // Scope its names are looked up in
    target:     AttributeTarget     // Kind of what it is written in front of
    known:      NameId              // Name of an attribute of the runtime, or zero
    previous:   u32                 // Attribute that the declaration received before it plus one, or zero
    state:      ResolveState        // Whether what follows is known
    symbol:     SymbolId            // Declaration of the attribute
    firstValue: u32                 // First value in [[Compiler.Semantic.Program.attributeValues]]
    valueCount: u32                 // Number of values
}

// Lists the attributes of a declaration, from the last one to the first, by their place among the uses of the program plus one.
struct UseChain
{
    uses:  *const Array!{AttributeUse}
    first: u32     // Or zero
}

impl UseChain
{
    #[Swag.Macro]
    mtd const opVisit!{ptr: bool}(stmt: #code(item: u32))
        when not ptr
    {
        scope(Up)
        {
            var at = .first
            while at != 0
            {
                let current = at
                at = .uses[current - 1].previous
                scope(Down)
                {
                    #inject(stmt, item = current, break = break to Up, continue = break to Down)
                }
            }
        }
    }
}

// Returns the attributes of the declaration whose last one is `first`.
func usesFrom(program: *const Program, first: u32)->UseChain => {ref program.attributeUses, first}

// Returns the attribute of the runtime called `name` in the list that ends at `uses`, or null.
func findUse(program: *const Program, uses: u32, name: string)->maybe *const AttributeUse
{
    for item in usesFrom(program, uses)
    {
        let use = ref program.attributeUses[item - 1]
        if use.known != 0 and program.names.get(use.known) == name
        {
            return use
        }
    }

    return null
}

// Returns whether a declaration has an attribute of the runtime.
func hasAttribute(program: *const Program, attributes: *const Attributes, name: string)->bool => findUse(program, attributes.uses, name) != null

// Holds the value that an attribute gives to a parameter.
struct AttributeValue
{
    name:  NameId      // Name of the parameter
    value: Operand     // Its value, a constant
}

// Remembers an attribute, and reports one that is written twice.
func recordUse(program: *Program, use: AttributeUse, isMulti: bool, result: *Attributes)
    where ends program.attributeUses
{
    if use.known != 0 and not isMulti and findRepeated(program, use, result.uses)
    {
        let name = Format.toString("Swag.%", program.names.get(use.known))
        program.report(use.unit, .SemaErrAttributeRepeated, use.name, {"sym", name})
        return
    }

    var added = use
    added.previous = result.uses
    program.attributeUses.add(added)
    result.uses = cast(u32, program.attributeUses.count)
}

private func findRepeated(program: *const Program, use: AttributeUse, first: u32)->bool
{
    for i in usesFrom(program, first)
    {
        let other = ref program.attributeUses[i - 1]
        if other.group == use.group and
           other.unit == use.unit and
           other.known == use.known and
           other.symbol == use.symbol
        {
            return true
        }
    }

    return false
}

// Returns the use of an attribute of the runtime among those of a declaration, or zero.
func nodeOfUse(program: *const Program, uses: u32, name: string)->NodeId
{
    let use = findUse(program, uses, name)
    return use ? use.item : 0
}

// Returns whether a test runs with the sources and the tags that were asked for.
//
// A tag after `!` leaves its tests out, whatever the others are. A test whose tag starts with `integration.` needs
// something that only a chosen run gives, such as a display, so that it is left out unless its tag is asked for.
func isSelected(program: *const Program, info: *const FunctionInfo)->bool
{
    var isKept = program.testFiles.isEmpty()
    for ref file in program.testFiles
    {
        isKept = isKept or Utf8.contains(cast([..] const u8, program.units[info.unit].source.path), file.toString())
    }

    if not isKept
    {
        return false
    }

    let tag         = tagOfTest(program, info.attributes.uses)
    var hasIncluded = false
    var isIncluded  = false
    for ref filter in program.testTags
    {
        let text = filter.toString()
        if text.count != 0 and text[0] == '!'
        {
            if text[1 until text.count] == tag
            {
                return false
            }
        }
        else
        {
            hasIncluded = true
            isIncluded  = isIncluded or text == tag
        }
    }

    return hasIncluded ? isIncluded : not Utf8.startsWith(cast([..] const u8, tag), "integration.")
}

// Returns the text given to `#[Swag.TestTag]`, or nothing.
func tagOfTest(program: *const Program, uses: u32)->string
{
    for item in usesFrom(program, uses)
    {
        let use = ref program.attributeUses[item - 1]
        if use.known != 0 and program.names.get(use.known) == "TestTag" and use.call != 0
        {
            let tree = program.treeOf(use.unit)
            let list = tree.childList(use.call, Slot.CallExpr.Arguments)
            if list.count == 1 and tree.kindOf(list[0]) == .StringLiteral
            {
                let text = program.tokenText(use.unit, tree.node(list[0]).token)
                return text[1 until text.count - 1]
            }
        }
    }

    return ""
}

// Checks the attributes that the program declares where they are written. Returns whether this asks for functions.
func checkAttributes(program: *Program)->bool
    where ends program.names
{
    let count = program.functions.count + program.needed.count
    while program.checkedUses < program.attributeUses.count
    {
        program.checkedUses += 1
        let use = program.attributeUses[program.checkedUses - 1]
        if use.known == 0
        {
            resolveUse(program, cast(u32, program.checkedUses - 1))
        }
        else if use.target == .Field
        {
            let name = program.names.get(use.known)
            if name == "Owns" or name == "View" or name == "Up"
            {
                checkMark(program, cast(u32, program.checkedUses), name)
            }
        }
    }

    return program.functions.count + program.needed.count != count
}

// Checks that a field can be what its mark says.
//
// One that owns what it points to is a pointer or a list of pointers, in a struct that releases it, or in the node of a chain: what holds the first one
// releases them all.
private func checkMark(program: *Program, number: u32, mark: string)
    where ends program.names
{
    let use  = program.attributeUses[number - 1]
    let type = program.symbols[use.place].type
    if program.units[use.unit].isLazy or program.types.kindOf(type) != .Struct
    {
        return
    }

    let layout = deref program.types.structOf(type)
    let drop   = program.names.intern("opDrop")
    for i in layout.fieldCount
    {
        let field = deref ref program.types.fields[layout.firstField + i]
        var item  = field.uses
        while item != 0 and item != number
        {
            item = program.attributeUses[item - 1].previous
        }

        if item == 0 or field.type == Native.Invalid
        {
            continue
        }

        let name      = program.names.get(field.name)
        let kind      = program.types.kindOf(field.type)
        let isPointer = kind == .Pointer or kind == .BlockPointer
        if mark == "View"
        {
            if isNumber(program, field.type)
            {
                program.reportToken(use.unit, .SemaErrViewNeedsReference, field.token, {"sym", name}, {"type", program.typeName(field.type)})
            }
        }
        else if mark == "Up"
        {
            if kind != .Pointer or not (program.types.get(field.type).flags & .Maybe)
            {
                program.reportToken(use.unit, .SemaErrUpNeedsMaybePointer, field.token, {"sym", name}, {"type", program.typeName(field.type)})
            }
        }
        else if kind == .Interface and not canRelease(program, field.type)
        {
            program.reportToken(use.unit, .SemaErrOwnsNeedsRelease, field.token, {"sym", name}, {"type", program.typeName(program.types.interfaceOf(program.types.plainOf(field.type)).type)})
        }
        else if not isPointer and kind != .Interface and not isPointerList(program, field.type)
        {
            program.reportToken(use.unit, .SemaErrOwnsNeedsPointer, field.token, {"sym", name}, {"type", program.typeName(field.type)})
        }
        else if program.find(use.place, drop) == 0 and not isLinked(program, type)
        {
            program.reportToken(use.unit, .SemaErrOwnsNeedsDrop, field.token, {"sym", name}, {"type", program.typeName(type)})
        }
    }
}

// Returns whether an interface has a method that releases its object, as `drops` of the interface itself says.
private func canRelease(program: *Program, type: TypeId)->bool
    where ends program.names
{
    let layout = deref program.types.interfaceOf(program.types.plainOf(type))
    for i in layout.methodCount
    {
        if releases(program, layout.firstMethod + i, layout.type)
        {
            return true
        }
    }

    return false
}

// Returns whether a method of an interface says that it releases its object.
private func releases(program: *Program, method: u32, type: TypeId)->bool
    where ends program.names
{
    resolveSignature(program, method)
    return dropsType(program, method, type)
}

// Returns whether a type is a list of pointers: an array of them, or a struct that has a block of them.
private func isPointerList(program: *const Program, type: TypeId)->bool
{
    let types = ref program.types
    let item  = types.plainOf(type)
    let kind  = types.kindOf(item)
    if kind == .Array
    {
        return types.kindOf(types.plainOf(types.get(item).element)) == .Pointer
    }

    if kind != .Struct
    {
        return false
    }

    let layout = types.structOf(item)
    for i in layout.fieldCount
    {
        let field   = types.plainOf(types.fields[layout.firstField + i].type)
        let isBlock = types.kindOf(field) == .BlockPointer and types.kindOf(types.plainOf(types.get(field).element)) == .Pointer
        if isBlock or i == 0 and isPointerList(program, field)
        {
            return true
        }
    }

    return false
}

// Returns whether a struct is the node of a chain or of a tree: one of its fields points to another one.
private func isLinked(program: *const Program, type: TypeId)->bool
{
    let layout = program.types.structOf(type)
    for i in layout.fieldCount
    {
        let field = program.types.plainOf(program.types.fields[layout.firstField + i].type)
        if program.types.kindOf(field) == .Pointer and program.types.plainOf(program.types.get(field).element) == program.types.plainOf(type)
        {
            return true
        }
    }

    return false
}

// Tells that an attribute is one of the runtime when the namespace before its name uses those of `Swag`, as in
// `Library.EnumFlags`. Returns whether it is.
func adoptUse(program: *Program, index: u32)->bool
{
    let use  = program.attributeUses[index]
    let tree = program.treeOf(use.unit)
    if use.known != 0 or tree.kindOf(use.name) != .MemberAccessExpr
    {
        return use.known != 0
    }

    let last = tree.child(use.name, Slot.MemberAccessExpr.Name)
    let text = program.tokenText(use.unit, tree.node(last).token)
    let name = program.names.intern(text)
    var known: maybe *const KnownAttribute = null
    for ref attribute in KnownAttributes where attribute.name == text and attribute.targets & use.target != .Zero
    {
        known = attribute
    }

    if known == null
    {
        return false
    }

    var body   = Body.forConstants(program, use.unit, use.place)
    let scoped = evaluateQuietly(ref body, tree.child(use.name, Slot.MemberAccessExpr.Left))
    if scoped.kind != .Scope or program.find(scoped.first, name) != 0
    {
        return false
    }

    for i in program.usings.count
    {
        let item = program.usings[i]
        if item.unit == use.unit and item.place == scoped.first and item.from == runtimeScope(program)
        {
            program.attributeUses[index].known = name
            if known.effect != .None and text != "EnumFlags"
            {
                program.report(use.unit, .SemaErrNotSupported, use.item, {"what", "this attribute through another namespace"})
            }

            return true
        }
    }

    return false
}

// Finds the declaration of an attribute and the values of its parameters, or reports why there is none.
func resolveUse(program: *Program, index: u32)
{
    discard adoptUse(program, index)
    let use = program.attributeUses[index]
    if use.state != .Waiting
    {
        return
    }

    program.attributeUses[index].state = .Failed
    let outer = enterDeclaration(program, use.place)
    defer leaveDeclaration(program, outer)

    // What the attributes of the runtime mean was checked with their names.
    program.quiet = use.known != 0 ? outer.quiet + 1 : outer.quiet
    var body  = Body.forConstants(program, use.unit, use.place)
    var first = 0_u32
    if use.known != 0
    {
        discard loadReflection(program)
        first = program.find(runtimeScope(program), use.known)
    }
    else
    {
        first = findLent(ref body, use)
    }

    if first == 0
    {
        if use.known != 0
        {
            return
        }

        program.namesAttribute = program.treeOf(use.unit).kindOf(use.name) == .Identifier
        let found = evaluate(ref body, use.name)
        program.namesAttribute = false
        if found.isError()
        {
            return
        }

        first = found.kind == .Type ? attributeOf(program, found.type) : 0
        if first == 0
        {
            let family = found.kind == .Type ? "a type" : found.kind == .Scope ? "a namespace" : found.kind == .Functions ? "a function" : "a value"
            program.report(use.unit, .SemaErrNotAttribute, use.name, {"sym", program.tokenText(use.unit, program.treeOf(use.unit).node(use.name).token)}, {"a-sym-fam", family})
            return
        }
    }

    var site: CallSite
    site.node       = use.item
    site.calleeNode = use.name
    if use.call != 0
    {
        addArguments(ref body, ref site, use.call)
    }

    let symbol = chooseAttribute(ref body, ref site, first)
    if symbol == 0
    {
        return
    }

    let usage = program.rareOf(ref program.symbols[symbol].attributes).usage
    if use.known == 0 and
       usage != .Zero and
       use.target & ~(AttributeTarget.List | .Block | .Other) != .Zero and
       usage & use.target == .Zero
    {
        let name = nameFor(program, use.unit, symbol)
        program.report(use.unit, .SemaErrAttributeUsage, use.item, {"sym", name}, {"what", nameOfTarget(use.target)})
        program.reportToken(program.symbols[symbol].unit, .SemaNoteAttributeDeclaredUsage, program.symbols[symbol].token)
        return
    }

    var self = use
    self.symbol = symbol
    if use.known == 0 and
       not (program.symbols[symbol].attributes.flags & .Multi) and
       findRepeated(program, self, use.previous)
    {
        program.report(use.unit, .SemaErrAttributeRepeated, use.name, {"sym", nameFor(program, use.unit, symbol)})
        return
    }

    var values: Array!{AttributeValue}
    if giveValues(ref body, ref site, program.symbols[symbol].index, ref values)
    {
        let known = ref program.attributeUses[index]
        known.symbol     = symbol
        known.firstValue = cast(u32, program.attributeValues.count)
        known.valueCount = cast(u32, values.count)
        known.state      = .Done
        program.attributeValues.add(values.toSlice())
    }
}

// Finds an attribute in the types that `Swag.Using` names around it, or returns zero.
private func findLent(body: *Body, use: AttributeUse)->SymbolId
{
    if body.tree().kindOf(use.name) != .Identifier
    {
        return 0
    }

    let program = body.program
    let name    = body.nameOf(use.name)
    var place   = use.place
    var item    = use.previous
    for
    {
        while item != 0
        {
            let other = program.attributeUses[item - 1]
            item = other.previous
            if other.call == 0 or other.known == 0 or program.names.get(other.known) != "Using"
            {
                continue
            }

            var inner = Body.forConstants(program, other.unit, other.place)
            for node in program.treeOf(other.unit).childList(other.call, Slot.CallExpr.Arguments)
            {
                let type   = evaluateQuietly(ref inner, node)
                let isRead = type.kind == .Type and program.types.kindOf(type.type) == .Struct
                let scope1 = isRead ? program.types.structOf(type.type).symbol : 0_u32
                let found  = scope1 != 0 ? program.find(scope1, name) : 0_u32
                if found != 0 and program.symbols[found].kind == .Attribute
                {
                    return found
                }
            }
        }

        if place == RootSymbol
        {
            return 0
        }

        item  = program.symbols[place].attributes.uses
        place = program.symbols[place].parent
    }
}

// Returns the attribute of a name that accepts the arguments, or reports that there is none.
private func chooseAttribute(body: *Body, site: *CallSite, first: SymbolId)->SymbolId
{
    let program = body.program
    let isAlone = program.symbols[first].next == 0
    var order: Array!{u32}
    var symbol  = first
    if not isAlone and not evaluateArguments(body, site)
    {
        return 0
    }

    while symbol != 0
    {
        let index = program.symbols[symbol].index
        resolveSignature(program, index)
        if matchArguments(body, site, index, ref order) and (isAlone or acceptsArguments(body, site, index))
        {
            return symbol
        }

        symbol = program.symbols[symbol].next
    }

    for ref argument in site.arguments where not argument.isEvaluated
    {
        discard evaluateQuietly(body, argument.node)
    }

    if isAlone
    {
        discard matchArguments(body, site, program.symbols[first].index, ref order)
        discard reportMismatch(body, program.symbols[first].index, site, ref order)
    }
    else
    {
        body.report(.SemaErrNoOverloadMatch, site.calleeNode, {"sym", program.simpleName(first)})
    }

    return 0
}

// Evaluates what each parameter of an attribute receives.
private func giveValues(body: *Body, site: *CallSite, index: u32, values: *Array!{AttributeValue})->bool
{
    let program = body.program
    let info    = deref program.function(index)
    let callee  = program.symbols[info.symbol].name
    var order: Array!{u32}
    discard matchArguments(body, site, index, ref order)
    for i in info.paramCount
    {
        let param = deref ref program.params[info.firstParam + i]
        if param.type == Native.Invalid
        {
            return false
        }

        if order[i] == NoValue
        {
            if not param.isVariadic
            {
                values.add({param.name, defaultArgument(program, info, param)})
            }

            continue
        }

        let type = param.isVariadic ? body.typeOf(param.type).element : param.type
        let last = param.isVariadic ? cast(u32, site.arguments.count - 1) : order[i]
        for j in order[i] to last
        {
            let argument = deref ref site.arguments[j]
            let context  = CastContext{role: .Argument, name: param.name, callee: callee, index: j + 1}
            var value    = argument.isEvaluated ? argument.value : attributeArgument(body, argument.node, type)
            value = requireKnown(body, convert(body, valueOfType(body, value), type, argument.node, context), argument.node)
            if value.isError()
            {
                return false
            }

            values.add({param.name, value})
        }
    }

    return true
}

// Evaluates an argument. `Swag.Operators(opEquals)` names functions as texts.
private func attributeArgument(body: *Body, node: NodeId, type: TypeId)->Operand
{
    let tree = body.tree()
    let id   = tree.kindOf(node) == .Identifier and body.kindOf(type) == .String ? body.nameOf(node) : 0_u32
    let text = body.program.names.get(id)
    if text == "opEquals" or text == "opCompare"
    {
        return body.program.stringOperand(text)
    }

    return evaluateValue(body, node, type)
}

// Returns the declaration of the attribute that a type describes, or zero.
private func attributeOf(program: *const Program, type: TypeId)->SymbolId
{
    let record = program.types.get(type)
    return record.flags & .Attribute ? record.strict : 0_u32
}

// Returns the type that stands for an attribute.
func attributeType(program: *Program, symbol: SymbolId)->TypeId
{
    if program.symbols[symbol].type == Native.Invalid
    {
        let index = program.symbols[symbol].index
        resolveSignature(program, index)
        var types: Array!{TypeId}
        for ref param in program.paramsOf(index)
        {
            types.add(param.type)
        }

        let plain = program.types.functionOf(types.toSlice(), Native.Void, .Attribute)
        program.symbols[symbol].type = program.types.strictOf(plain, symbol, program.symbols[symbol].name)
    }

    return program.symbols[symbol].type
}

// Checks the parameters of an attribute, whose values are kept in the descriptions of the types.
func checkAttributeParams(program: *Program, index: u32)
{
    let info = deref program.function(index)
    for ref param in program.paramsOf(index)
    {
        let given  = deref program.types.get(param.type)
        let isOpen = param.isVariadic and given.flags & .Open != .Zero
        let type   = param.isVariadic ? given.element : param.type
        let kind   = program.types.kindOf(type)
        let isGood = kind == .Bool or
                     kind == .Rune or
                     kind == .String or
                     kind == .Enum or
                     TypeTable.isInteger(kind) or
                     TypeTable.isFloat(kind) or
                     isInfoPointer(program, type)
        if param.type != Native.Invalid and (isOpen or not isGood)
        {
            program.reportToken(info.unit, .SemaErrInvalidAttributeParameterType, param.token, {"type", program.typeName(param.type)})
            return
        }
    }
}

// Writes the attributes of a declaration in a description, whose slice of them is at `offset`.
func writeUses(program: *Program, offset: u64, uses: u32)
{
    const Size = cast(u64, #sizeof(Swag.Attribute))
    var list: Array!{u32}
    for item in usesFrom(program, uses)
    {
        resolveUse(program, item - 1)
        if program.attributeUses[item - 1].state == .Done
        {
            list.add(item - 1)
        }
    }

    if list.count == 0
    {
        return
    }

    let first = program.addData(list.count * Size, 8)
    program.relocate(offset, first)
    program.writeData(offset + 8, 8, list.count)
    for i in list.count
    {
        let use   = program.attributeUses[list[list.count - 1 - i]]
        let place = first + i * Size
        program.relocate(place + #offsetof(Swag.Attribute.type), describe(program, attributeType(program, use.symbol)))
        if use.valueCount != 0
        {
            writeValues(program, place + #offsetof(Swag.Attribute.params), use)
        }
    }
}

private func writeValues(program: *Program, offset: u64, use: AttributeUse)
{
    const Size = cast(u64, #sizeof(Swag.AttributeParam))
    let first = program.addData(use.valueCount * Size, 8)
    var body  = Body.forConstants(program, use.unit, use.place)
    program.relocate(offset, first)
    program.writeData(offset + 8, 8, use.valueCount)
    for i in use.valueCount
    {
        let item   = program.attributeValues[use.firstValue + i]
        let name   = program.names.get(item.name)
        let place  = first + i * Size
        let record = deref program.types.get(item.value.type)
        let stored = program.addData(record.size, record.align)
        body.storeData(stored, item.value)
        program.relocate(place + #offsetof(Swag.AttributeParam.name), program.addText(name))
        program.writeData(place + #offsetof(Swag.AttributeParam.name) + 8, 8, name.count)
        program.relocate(place + #offsetof(Swag.AttributeParam.value), stored)
        program.relocate(place + #offsetof(Swag.AttributeParam.value) + 8, describe(program, item.value.type, true))
    }
}
