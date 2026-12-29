#global internal
#global namespace Semantic

using Core

// Number of constants that a value being built has room for at first.
private const FirstElements = 4_u64

// Builds the value of a struct or of an array, one element after the other.
//
// It stays a constant as long as every element is one. The first element that is not moves
// everything to memory.
private struct AggregateWriter
{
    type:      TypeId              // What is built
    place:     Operand             // Where it is built, once it is in memory
    isPlaced:  bool                // `place` is set
    offsets:   Array!{u64}         // Offset of each constant waiting to be written
    values:    Array!{Operand}     // Constants waiting to be written
    nodes:     Array!{NodeId}      // Where each of them is written
    owned:     Array!{Operand}     // Elements that would end if the value was never finished
    isPartial: bool                // Some elements keep their default value
    isFailed:  bool                // An element was wrong
}

private impl AggregateWriter
{
    // Moves the value to memory.
    mtd settle(body: *Body, destination: Operand)
    {
        .place    = destination.kind == .Place ? destination : body.addStorage(.type)
        .isPlaced = true
        if .isPartial
        {
            initialize(body, .place)
        }
        else
        {
            clearPadding(body, .place)
        }

        for i in .values.count
        {
            .write(body, .offsets[i], .values[i], .nodes[i])
        }
    }

    // Adds an element that has its final type.
    mtd add(body: *Body, offset: u64, value: Operand, node: NodeId, destination: Operand)
    {
        if value.isError() or not givesElement(body, value, node)
        {
            .isFailed = true
            return
        }

        if not .isPlaced
        {
            if value.isKnown() and not isCopied(body, value)
            {
                if .offsets.isEmpty()
                {
                    .offsets.reserve(FirstElements)
                    .values.reserve(FirstElements)
                    .nodes.reserve(FirstElements)
                }

                .offsets.add(offset)
                .values.add(value)
                .nodes.add(node)
                return
            }

            .settle(body, destination)
        }

        .write(body, offset, value, node)
    }

    mtd write(body: *Body, offset: u64, value: Operand, node: NodeId)
    {
        let target = Operand.place(value.type, .place.first, .place.bits + offset)
        if not give(body, target, value, node)
        {
            .isFailed = true
            return
        }

        if lifetimeOf(body.program, value.type) & .Drop
        {
            .owned.add(own(body, target))
        }
    }

    // Returns the finished value.
    mtd finish(body: *Body)->Operand
    {
        if .isFailed
        {
            return Operand.error()
        }

        if .isPlaced
        {
            for value in .owned
            {
                release(body, value)
            }

            stampWhole(body, .place)
            return own(body, .place)
        }

        let record = deref body.typeOf(.type)
        let offset = body.program.addData(record.size, record.align)
        if .isPartial
        {
            writeDefault(body, .type, offset, NoToken)
        }

        let isUnion = record.flags & .Union
        for i in .values.count
        {
            if (isUnion or .isPartial) and not body.program.forgetAddresses(offset + .offsets[i], body.sizeOf(.values[i].type))
            {
                if not body.isConstant
                {
                    // The program itself writes it, wherever its file is loaded.
                    .settle(body, {})
                    return .finish(body)
                }

                if not body.program.replaceAddresses(offset + .offsets[i], body.sizeOf(.values[i].type), holdsAddress(body.program, .values[i]))
                {
                    return body.unsupported(.nodes[i], "a constant that replaces a part of an address by another address")
                }
            }

            body.storeData(offset + .offsets[i], .values[i])
        }

        if record.kind == .Struct or record.kind == .Record
        {
            writeIdentities(body.program, offset, .type)
        }

        return Operand.data(.type, offset)
    }
}

// Clears the bytes that no field of a struct holds, before its fields are written.
private func clearPadding(body: *Body, target: Operand)
{
    let types  = ref body.program.types
    let record = deref types.get(target.type)
    if record.kind != .Struct and record.kind != .Record
    {
        return
    }

    let layout = deref types.structOf(target.type)
    var end    = 0_u64
    for i in layout.firstField until layout.firstField + layout.fieldCount
    {
        let field = deref ref types.fields[i]
        if field.offset > end
        {
            body.builder.clearMemory(target.first, target.bits + end, field.offset - end)
        }

        end = Math.max(end, field.offset + body.sizeOf(field.type))
    }

    if record.size > end
    {
        body.builder.clearMemory(target.first, target.bits + end, record.size - end)
    }
}

// Gives a place in memory the default value of its type.
func initialize(body: *Body, target: Operand)
{
    let program = body.program
    let record  = deref body.typeOf(target.type)
    if isRay(program, target.type)
    {
        // The function that starts it gives it its first value.
        return
    }

    if hasFewParts(program, target.type)
    {
        body.builder.clearMemory(target.first, target.bits, record.size)
        writeParts(body, target)
        return
    }

    if record.kind == .Struct or record.kind == .Record
    {
        let source = defaultOf(body, target.type)
        if source != NoValue and holdsDefaults(body, target.type)
        {
            body.store(target, Operand.data(target.type, source))
            return
        }
    }

    var bits: u64
    if firstDefault(body, target.type, ref bits)
    {
        body.store(target, Operand.constant(target.type, bits))
        return
    }

    if record.kind == .Array and holdsDefaults(body, record.element)
    {
        if isRepeated(program, target.type)
        {
            repeatDefault(body, target, record)
            return
        }

        let offset = program.addData(record.size, record.align)
        writeDefault(body, target.type, offset, NoToken)
        body.store(target, Operand.data(target.type, offset))
        return
    }

    body.builder.clearMemory(target.first, target.bits, record.size)
}

// Counts, beside its bytes, the code that sets one field.
const StoreCost = 32_u64

// Size of the copies that fill a large array with the default value of its elements.
private const RepeatedSize = 512_u64

// Returns the size of a run of whole elements to copy at once.
private func runSize(program: *Program, element: TypeId)->u64
{
    let size = Math.max(program.types.sizeOf(element), 1)
    return Math.max(RepeatedSize / size, 1) * size
}

// Returns whether a loop sets a large array to its default value, whose elements are all the same.
private func isRepeated(program: *Program, type: TypeId)->bool
{
    let record = deref program.types.get(type)
    return record.kind == .Array and
           record.size >= LateDefaultSize and
           record.size >= runSize(program, record.element) * 4
}

// Returns what setting a place to a default value that is not all zeros costs, counted in bytes to copy.
func defaultCost(program: *Program, type: TypeId)->u64
{
    let record = deref program.types.get(type)
    if record.kind == .Array and isRepeated(program, type)
    {
        return hasFewParts(program, record.element) ? program.types.structOf(record.element).partSize : runSize(program, record.element) + StoreCost
    }

    let isLate = record.kind == .Struct and program.types.structOf(type).waits
    return isLate ? program.types.structOf(type).partSize : record.size + StoreCost
}

// Writes the loop that sets an array to its default value.
private func repeatDefault(body: *Body, target: Operand, record: TypeRecord)
{
    let program = body.program
    let builder = ref body.builder
    let isWhole = hasFewParts(program, record.element)
    let size    = isWhole ? program.types.sizeOf(record.element) : runSize(program, record.element)
    let rest    = record.size % size
    let start   = body.addressOf(target)
    let last    = builder.addressAt(start, record.size - rest)
    let place   = builder.newValue(.I64)
    let next    = builder.addBlock()
    let after   = builder.addBlock()
    var source  = NoValue
    if not isWhole
    {
        let step = program.types.sizeOf(record.element)
        let data = program.addData(size, program.types.get(record.element).align)
        for i in size / step
        {
            writeDefault(body, record.element, data + i * step, NoToken)
        }

        source = builder.constantAddress(data)
    }

    builder.copyTo(place, start)
    builder.jump(next)
    builder.begin(next)
    if isWhole
    {
        initialize(body, Operand.place(record.element, place))
    }
    else
    {
        builder.copyMemory(place, 0, source, 0, size)
    }

    builder.copyTo(place, builder.addressAt(place, size))
    builder.branch(builder.compare(.Ne, .I64, place, last), next, after)
    builder.begin(after)
    builder.copyMemory(last, 0, source, 0, rest)
}

// Returns whether a type is a large struct whose default value is nearly all zeros, which a copy of the whole would
// store and read.
private func hasFewParts(program: *Program, type: TypeId)->bool
{
    if program.types.kindOf(type) != .Struct
    {
        return false
    }

    let layout = program.types.structOf(type)
    return layout.waits and cast(u64, layout.partSize) * 8 <= program.types.sizeOf(type)
}

// Sets the fields whose default value is not all zeros, in a place that is.
private func writeParts(body: *Body, target: Operand)
{
    let program = body.program
    let layout  = deref program.types.structOf(target.type)
    for i in layout.firstField until layout.firstField + layout.fieldCount
    {
        let field = deref ref program.types.fields[i]
        let place = Operand.place(field.type, target.first, target.bits + field.offset)
        if field.start != NoValue
        {
            body.store(place, body.loadData(field.type, field.start))
        }
        else if hasFewParts(program, field.type)
        {
            writeParts(body, place)
        }
        else if holdsDefaults(body, field.type)
        {
            initialize(body, place)
        }
    }
}

// Returns whether the default value of a type is not all zeros.
func holdsDefaults(body: *Body, type: TypeId)->bool
{
    let record = body.typeOf(type)
    if record.kind == .Array
    {
        return holdsDefaults(body, record.element)
    }

    var bits: u64
    if firstDefault(body, type, ref bits)
    {
        return true
    }

    if record.kind != .Struct and record.kind != .Record
    {
        return false
    }

    if body.program.types.structOf(type).waits
    {
        return true
    }

    let source = defaultOf(body, type)
    return source != NoValue and not body.program.isZeroData(source, record.size)
}

// Returns whether an element of a literal has no name that it must be a field of. A bare one can be only a value.
private func isPositional(tree: *const SyntaxTree, node: NodeId)->bool
{
    return tree.kindOf(node) != .NamedArgument or tree.node(node).flags & NodeFlag.ArgumentShorthand != 0
}

// Returns whether a literal is written as the values of a tuple or of a record are: a tuple between parentheses,
// and a record between braces, with names that it has.
private func isWrittenAs(body: *Body, node: NodeId, list: [..] const u32, type: TypeId)->bool
{
    let isTuple = cast(bool, body.typeOf(type).flags & .Tuple)
    if list.count == 0 or isTuple
    {
        return list.count == 0 or body.operatorOf(node) == .SymLeftParen
    }

    let layout = deref body.program.types.structOf(type)
    for child in list where not isPositional(body.tree(), child)
    {
        if fieldNamed(body.program, layout, body.nameOf(child)) == layout.fieldCount
        {
            return false
        }
    }

    return body.operatorOf(node) != .SymLeftParen
}

func evaluateAggregate(body: *Body, node: NodeId, expected: TypeId)->Operand
{
    let tree = body.tree()
    let kind = tree.kindOf(node)
    if kind == .StructInitializerList and isCase(tree, node) and isTagged(body.program, expected)
    {
        let what = tree.child(node, Slot.StructInitializerList.What)
        let name = body.nameOf(tree.child(what, Slot.AutoMemberAccessExpr.Name))
        if namesCase(body.program, expected, name)
        {
            return buildCase(body, node, expected, name, node)
        }
    }

    if kind == .StructInitializerList
    {
        let type = resolveType(body, tree.child(node, Slot.StructInitializerList.What))
        completeType(body.program, type)
        let list = tree.childList(node, Slot.StructInitializerList.Arguments)
        if type == Native.Invalid
        {
            return Operand.error()
        }

        if body.kindOf(type) != .Struct and body.kindOf(type) != .Record
        {
            return body.unsupported(node, "the construction of this type")
        }

        return buildStruct(body, node, list, type)
    }

    if kind == .StructLiteral
    {
        let list   = tree.childList(node, Slot.StructLiteral.Children)
        let wanted = body.kindOf(expected)
        if wanted == .Struct or wanted == .Record
        {
            // Parentheses make a tuple, which a struct never takes.
            completeType(body.program, expected)
            let isTaken = wanted == .Struct and body.operatorOf(node) != .SymLeftParen
            if isTaken or wanted == .Record and isWrittenAs(body, node, list, expected)
            {
                return buildStruct(body, node, list, expected)
            }

            // The fields of a tuple have no names to give, and its literal is written between parentheses.
            let isTuple = body.typeOf(expected).flags & .Tuple
            for child in list where isTuple and body.operatorOf(node) != .SymLeftParen and isPositional(tree, child)
            {
                return body.reject(.SemaErrRecordNeedsFieldName, child)
            }
        }

        return buildRecord(body, node, list)
    }

    let taken = body.kindOf(expected) == .Struct ? listTakenBy(body.program, expected) : expected
    return buildArray(body, node, tree.childList(node, Slot.ArrayLiteral.Children), taken)
}

// Returns the type of the array or slice that the only `opSet` of a struct for one takes, which gives its type to the
// elements of a literal, or the type itself.
private func listTakenBy(program: *Program, type: TypeId)->TypeId
{
    var result = Native.Invalid
    var symbol = program.find(program.types.structOf(type).symbol, program.names.intern("opSet"))
    while symbol != 0
    {
        let item = deref ref program.symbols[symbol]
        symbol = item.next
        if item.kind != .Function
        {
            continue
        }

        resolveSignature(program, item.index)
        let info  = deref program.function(item.index)
        let param = info.paramCount == 2 ? program.params[info.firstParam + 1].type : Native.Invalid
        let kind  = program.types.kindOf(param)
        if param == Native.Invalid or info.generic != 0 or kind != .Array and kind != .Slice
        {
            continue
        }

        if result != Native.Invalid
        {
            return type
        }

        result = param
    }

    return result == Native.Invalid ? type : result
}

// Evaluates one element for a place whose type is known.
//
// A literal is built in the place itself when the whole value already lives in memory. What a call
// returns is moved there, which a type can observe.
private func evaluateElement(body: *Body, writer: *AggregateWriter, node: NodeId, type: TypeId, offset: u64)->Operand
{
    let kind = body.tree().kindOf(node)
    if writer.isPlaced and
       (kind == .StructLiteral or
        kind == .StructInitializerList or
        kind == .ArrayLiteral or
        kind == .CallExpr and
        not (lifetimeOf(body.program, type) & .PostMove))
    {
        body.destination = Operand.place(type, writer.place.first, writer.place.bits + offset, .Temporary)
    }

    let result = body.isArgument ? evaluateArgument(body, node, type) : evaluateGiven(body, node, type)
    body.destination = {}
    return result
}

// Evaluates an argument, or a part of a literal that is one.
func evaluateArgument(body: *Body, node: NodeId, type: TypeId)->Operand
{
    let kind     = body.tree().kindOf(node)
    let wasGiven = body.isArgument
    body.isArgument = kind == .StructLiteral or kind == .ArrayLiteral
    let result = evaluateGiven(body, node, type)
    body.isArgument = wasGiven
    return result
}

private func buildStruct(body: *Body, node: NodeId, children: [..] const u32, type: TypeId, isPayload = false)->Operand
{
    let program     = body.program
    let tree        = body.tree()
    let destination = body.takeDestination(type)
    let layout      = deref program.types.structOf(type)
    let isTuple     = body.typeOf(type).flags & .Tuple
    var writer      = AggregateWriter{type: type}
    var isGiven: Array!{bool}
    var givers:  Array!{NodeId}     // What gives each field its value
    var hasName     = false
    var next        = 0_u64
    isGiven.resize(layout.fieldCount)
    givers.resize(layout.fieldCount)
    if layout.state == .Failed
    {
        return Operand.error()
    }

    if layout.tag != Native.Invalid
    {
        return body.reject(.SemaErrTaggedUnionLiteral, node)
    }

    let isUnion = body.typeOf(type).flags & .Union
    if children.count > layout.fieldCount
    {
        for child in children where not isPositional(tree, child) and fieldNamed(program, layout, body.nameOf(child)) == layout.fieldCount
        {
            let name = program.names.get(body.nameOf(child))
            body.report(.SemaErrMissingStructMember, child, {"requested-type", program.typeName(type)}, {"value", name})
            noteFields(program, layout)
            return Operand.error()
        }

        let count = Format.toString("%", children.count)
        let limit = Format.toString("%", layout.fieldCount)
        return body.reject(.SemaErrStructCastFieldCount, children[layout.fieldCount], {"what", "struct literal"}, {"requested-type", program.typeName(type)}, {"count", count}, {"value", limit})
    }

    // Everything that keeps its default value must be known before the first element is written.
    writer.isPartial = isUnion or children.count < layout.fieldCount or layout.fieldCount == 0 or layout.isDynamic
    for child in children
    {
        let isNamed     = tree.kindOf(child) == .NamedArgument
        let isLoneName  = tree.kindOf(child) == .Identifier
        let isShorthand = isLoneName or isNamed and tree.node(child).flags & NodeFlag.ArgumentShorthand != 0
        let valueNode   = isNamed ? tree.child(child, Slot.NamedArgument.Value) : child
        var index       = isNamed or isLoneName ? fieldNamed(program, layout, body.nameOf(child)) : layout.fieldCount
        if isShorthand and index < layout.fieldCount and not isTuple
        {
            // A lone name that is also a field gives this field, and still counts as a position. It must then stand
            // there: elsewhere, a reader takes it for a value placed in order. After a named value, nothing is placed.
            if not hasName and index != next and not isGiven[index]
            {
                let name  = program.names.get(body.nameOf(child))
                let place = program.names.get(program.types.fields[layout.firstField + Math.min(next, layout.fieldCount - 1_u64)].name)
                body.report(.SemaErrBareNameMisplaced, child, {"value", name}, {"sym", place})
                writer.isFailed = true
            }

            next += 1
        }
        else if isNamed and not isShorthand
        {
            if index == layout.fieldCount or isTuple
            {
                let name = program.names.get(body.nameOf(child))
                body.report(.SemaErrMissingStructMember, child, {"requested-type", program.typeName(type)}, {"value", name})
                noteFields(program, layout)
                writer.isFailed = true
                continue
            }

            hasName = true
        }
        else if hasName
        {
            body.report(.SemaErrUnnamedParameter, child, {"what", "struct literal"}, {"requested-type", program.typeName(type)})
            writer.isFailed = true
            continue
        }
        else
        {
            index = Math.min(next, layout.fieldCount - 1_u64)
            next  += 1
        }

        let field     = deref ref program.types.fields[layout.firstField + index]
        let fieldName = program.names.get(field.name)
        if isGiven[index]
        {
            body.report(.SemaErrStructCastDuplicateField, child, {"requested-type", program.typeName(type)}, {"value", fieldName})
            body.report(.SemaNotePreviousStructFieldInitializer, givers[index], {"value", fieldName})
            writer.isFailed = true
            continue
        }

        if not canWrite(body, type, ref field) or isForeign(body, ref layout, ref field)
        {
            reportKept(body, .SemaErrStructCastFieldAccess, child, type, ref field)
        }

        isGiven[index] = true
        givers[index]  = child
        let context = CastContext{role: .Field, name: field.name, callee: layout.name, isPassed: body.isArgument}
        let value   = evaluateElement(body, ref writer, valueNode, field.type, field.offset)
        writer.add(body, field.offset, convert(body, value, field.type, valueNode, context), valueNode, destination)
    }

    // Nothing tells what a field of an unnamed struct means when it is left out.
    let isRecord = body.kindOf(type) == .Record and not isUnion
    if isRecord and not isPayload and children.count < layout.fieldCount and not writer.isFailed
    {
        let count = Format.toString("%", children.count)
        let limit = Format.toString("%", layout.fieldCount)
        return body.reject(.SemaErrStructCastFieldCount, node, {"what", "struct literal"}, {"requested-type", program.typeName(type)}, {"count", count}, {"value", limit})
    }

    for i in layout.fieldCount where not isUnion or children.count == 0
    {
        let field = deref ref program.types.fields[layout.firstField + i]
        if not isGiven[i] and field.init == 0 and not field.isLate and needsValue(body, field.type)
        {
            // The name of a field that another module hides would not help.
            if isForeign(body, ref layout, ref field)
            {
                body.report(.SemaErrTypeRequiresInit, node, {"type", program.typeName(type)})
                writer.isFailed = true
                break
            }

            let name = program.names.get(field.name)
            body.report(.SemaErrStructCastMissingFieldNoDefault, node, {"what", "struct literal"}, {"requested-type", program.typeName(type)}, {"value", name})
            noteField(program, layout, field)
            writer.isFailed = true
        }
    }

    return writer.finish(body)
}

// Returns whether a literal without a type can be a struct of type `type`, whatever its elements hold.
func fitsStruct(body: *Body, node: NodeId, type: TypeId)->bool
{
    let program = body.program
    let tree    = body.tree()
    let kind    = body.kindOf(type)
    if kind != .Struct and kind != .Record
    {
        return false
    }

    completeType(program, type)
    let layout   = deref program.types.structOf(type)
    let children = tree.childList(node, Slot.StructLiteral.Children)
    let isOpen   = kind == .Struct or body.typeOf(type).flags & .Union
    if kind == .Struct and body.operatorOf(node) == .SymLeftParen
    {
        return false
    }

    if children.count > layout.fieldCount or layout.tag != Native.Invalid or not isOpen and children.count < layout.fieldCount
    {
        return false
    }

    var isGiven: Array!{bool}
    isGiven.resize(layout.fieldCount)
    for child, i in children
    {
        let isNamed   = tree.kindOf(child) == .NamedArgument
        let valueNode = insideParens(tree, isNamed ? tree.child(child, Slot.NamedArgument.Value) : child)
        var index     = isNamed or tree.kindOf(child) == .Identifier ? fieldNamed(program, layout, body.nameOf(child)) : layout.fieldCount
        if index == layout.fieldCount
        {
            if isNamed and tree.node(child).flags & NodeFlag.ArgumentShorthand == 0
            {
                return false
            }

            index = i
        }

        if isGiven[index]
        {
            return false
        }

        let field = program.types.fields[layout.firstField + index]
        isGiven[index] = true
        if not fitsElement(body, valueNode, field.type)
        {
            return false
        }
    }

    for i in layout.fieldCount
    {
        let field = deref ref program.types.fields[layout.firstField + i]
        if not isGiven[i] and field.init == 0 and not field.isLate and needsValue(body, field.type)
        {
            return false
        }
    }

    return true
}

private func fitsElement(body: *Body, node: NodeId, type: TypeId)->bool
{
    let kind = body.kindOf(type)
    switch body.tree().kindOf(node)
    {
    case .StructLiteral: return fitsStruct(body, node, type)
    case .ArrayLiteral:  return kind == .Array or kind == .Slice
    case .AutoMemberAccessExpr where not isAroundMember(body, node): return kind == .Enum or kind == .Struct
    default: break
    }

    // An error in it is told once the function is chosen.
    let value = lookQuietly(body, node)
    return not value.isValue() or accepts(body.program, value, type, {role: .Field, isPassed: true})
}

// Returns whether zero is not a valid value of a type.
func needsValue(body: *Body, type: TypeId)->bool
{
    let record = deref body.typeOf(type)
    switch record.kind
    {
    case .Struct, .Record:
        completeType(body.program, type)
        let layout = deref body.program.types.structOf(type)
        if layout.tag != Native.Invalid
        {
            return true
        }

        for i in layout.firstField until layout.firstField + layout.fieldCount
        {
            let field = deref ref body.program.types.fields[i]
            if field.init == 0 and not field.isLate and needsValue(body, field.type)
            {
                return true
            }
        }

        return false

    case .Array:
        return record.count != 0 and needsValue(body, record.element)

    case .Enum:
        completeType(body.program, type)
        return needsValue(body, body.typeOf(type).element)

    default:
        return TypeTable.acceptsMaybe(record.kind) and not (record.flags & .Maybe)
    }
}

// Returns the position of a field in its struct, or their number when it has none of this name.
private func fieldNamed(program: *const Program, layout: StructLayout, name: NameId)->u64
{
    for i in layout.fieldCount
    {
        if program.types.fields[layout.firstField + i].name == name
        {
            return i
        }
    }

    return layout.fieldCount
}

// Builds a tuple or a record from its literal alone.
private func buildRecord(body: *Body, node: NodeId, children: [..] const u32)->Operand
{
    let tree    = body.tree()
    let isTuple = body.operatorOf(node) == .SymLeftParen
    var fields: Array!{u32}
    var values: Array!{Operand}
    var nodes:  Array!{NodeId}
    var isKnown = true
    let isGiven = body.isArgument or node == body.untyped
    discard body.takeDestination(0)
    for child in children
    {
        let isNamed   = tree.kindOf(child) == .NamedArgument
        let valueNode = isNamed ? tree.child(child, Slot.NamedArgument.Value) : child
        if isNamed == isTuple
        {
            return isTuple
                   ? body.unsupported(child, "a name in a tuple")
                   : body.reject(.SemaErrRecordNeedsFieldName, child)
        }

        for i in nodes.count where isNamed and fields[i * 2] == body.nameOf(child)
        {
            return body.reject(.SemaErrRecordDuplicateField, child, {"value", body.program.names.get(body.nameOf(child))})
        }

        // A value known not to be null gives a field that never is.
        body.untyped = isGiven ? insideParens(tree, valueNode) : 0_u32
        let value = body.detach(evaluateGivenItem(body, valueNode))
        body.untyped = isGiven ? node : 0_u32
        if value.isError()
        {
            return value
        }

        isKnown = isKnown and (value.kind == .Constant or value.kind == .Data)
        fields.add(isNamed ? body.nameOf(child) : 0)
        fields.add(0)
        values.add(value)
        nodes.add(valueNode)
    }

    body.openRecord = node
    body.openFields.clear()
    for i in values.count
    {
        body.openFields.add(fields[i * 2])
        body.openFields.add(values[i].type)

        // A number without type is only made short in a record that is constant.
        var value  = values[i]
        let isWide = not isKnown and body.kindOf(value.type) == .FloatLiteral
        let given  = isWide ? convert(body, value, Native.F64, nodes[i]) : settle(body, value, nodes[i])
        value             = proven(body, given)
        values[i]         = value
        fields[i * 2 + 1] = value.type
        if value.isError()
        {
            return value
        }
    }

    let type   = body.program.types.recordOf(fields.toSlice(), isTuple ? .Tuple : .Zero)
    let layout = deref body.program.types.structOf(type)
    var writer = AggregateWriter{type: type}
    for i in values.count
    {
        let offset = body.program.types.fields[layout.firstField + i].offset
        writer.add(body, offset, values[i], nodes[i], Operand.nothing())
    }

    return writer.finish(body)
}

// Returns the type of the elements of an array of any number of dimensions.
private func leafOf(program: *Program, type: TypeId)->TypeId
{
    var result = type
    while program.types.kindOf(result) == .Array
    {
        result = program.types.get(result).element
    }

    return result
}

// Returns the type of an element of an array without size, whose own literals tell the other dimensions.
private func shapeOf(body: *Body, node: NodeId, leaf: TypeId)->TypeId
{
    if body.tree().kindOf(node) != .ArrayLiteral
    {
        return leaf
    }

    let list = body.tree().childList(node, Slot.ArrayLiteral.Children)
    return list.count == 0 ? leaf : body.program.types.arrayOf(shapeOf(body, list[0], leaf), list.count)
}

// Returns whether one of the elements of a literal is an array literal.
private func holdsArrays(body: *Body, children: [..] const u32)->bool
{
    for child in children where body.tree().kindOf(child) == .ArrayLiteral
    {
        return true
    }

    return false
}

private func buildArray(body: *Body, node: NodeId, children: [..] const u32, expected: TypeId)->Operand
{
    let program = body.program
    let types   = ref program.types
    let wanted  = deref body.typeOf(expected)
    let isSlice = wanted.kind == .Slice
    let isArray = wanted.kind == .Array
    var element = isSlice or isArray ? wanted.element : Native.Invalid
    var count   = cast(u64, children.count)
    var first   = Operand.nothing()
    if children.count == 0 and not isSlice and not (isArray and wanted.count == 0)
    {
        body.destination = {}
        return body.reject(.SemaErrEmptyArrayLiteral, node)
    }

    if isArray and wanted.flags & .Simd and children.count != wanted.count
    {
        return joinVector(body, node, children, expected)
    }

    if isArray and wanted.count != OpenCount
    {
        let leaf = leafOf(program, expected)
        if children.count > wanted.count and
           children.count * types.sizeOf(leaf) == types.sizeOf(expected) and
           not holdsArrays(body, children)
        {
            // The elements of an array of several dimensions can follow each other.
            body.destination = {}
            var flat = buildArray(body, node, children, types.arrayOf(leaf, children.count))
            flat.type = flat.isError() ? flat.type : expected
            return flat
        }

        if children.count > wanted.count
        {
            let source = Format.toString("[%] %", children.count, program.typeName(element).toString())
            return body.reject(.SemaErrArrayCastTooManyValues,
                               node,
                               {"type", source},
                               {"requested-type", program.typeName(expected)},
                               {"count", Format.toString("%", children.count)},
                               {"value", Format.toString("%", wanted.count)})
        }

        count = wanted.count
    }

    // The place of a slice is for the address and the count, not for the elements.
    let given  = body.takeDestination(expected)
    let placed = isSlice ? Operand.nothing() : given
    if isSlice and children.count == 0
    {
        // Nothing depends on the size of the elements.
        return Operand.data(expected, 0)
    }

    if element == Native.Invalid
    {
        var literals: Array!{Operand}
        let tried = beginAttempt(program)
        element = commonElement(body, children, ref first, ref literals)
        endAttempt(program, tried)
        if element == Native.Invalid
        {
            let list = isArray ? Native.Invalid : listOf(body, children)
            if list != Native.Invalid
            {
                return buildList(body, children, list)
            }

            literals.clear()
            discard commonElement(body, children, ref first, ref literals)
            return Operand.error()
        }
    }

    if isArray and wanted.count == OpenCount and not TypeTable.isAggregate(types.kindOf(element))
    {
        element = shapeOf(body, children[0], element)
    }

    completeType(program, element)
    if isArray and children.count < count and needsValue(body, element)
    {
        return rejectDefault(body, expected, node)
    }

    let isWhole = isArray and wanted.count != OpenCount
    let type    = isWhole
                  ? expected
                  : types.arrayOf(element, count, isSlice ? .Zero : wanted.flags & (TypeFlags.Const | .Joined), isArray ? wanted.index : 0)
    let size   = types.sizeOf(element)
    var writer = AggregateWriter{type: type, isPartial: children.count < count}
    for child, i in children
    {
        let offset = i * size
        let value  = evaluateElement(body, ref writer, child, element, offset)
        let result = convert(body, value, element, child, {isGiven: true, isPassed: body.isArgument})
        if not writer.isFailed or result.isError()
        {
            // An element that cannot be written says it for the next ones, which have the same type.
            writer.add(body, offset, result, child, placed)
        }
    }

    var result = writer.finish(body)
    if not isSlice or result.isError()
    {
        return result
    }

    // The view refers to the constants of the module, or to storage of the current function, which nothing names.
    return convert(body, result, expected, node)
}

// Returns the type of an array literal whose elements have different types, or `Invalid` when one of them has none.
private func listOf(body: *Body, children: [..] const u32)->TypeId
{
    if children.count < 2
    {
        return Native.Invalid
    }

    let mark  = body.builder.mark()
    let ends  = body.defers.count
    let facts = saveFacts(body)
    let tried = beginAttempt(body.program)
    defer
    {
        endAttempt(body.program, tried)
        body.builder.rewind(mark)
        body.defers.resize(ends)
        restoreFacts(body, ref facts)
    }

    var fields: Array!{u32}
    for child in children
    {
        let given = evaluateItem(body, child)
        let value = given.isValue() ? proven(body, settle(body, given, child)) : Operand.error()
        if value.isError()
        {
            return Native.Invalid
        }

        fields.add(0)
        fields.add(value.type)
    }

    return body.program.types.recordOf(fields.toSlice(), .Tuple | .Listed)
}

// Writes an array literal whose elements have different types.
private func buildList(body: *Body, children: [..] const u32, type: TypeId)->Operand
{
    let first  = body.program.types.structOf(type).firstField
    var writer = AggregateWriter{type: type}
    for child, i in children
    {
        let field = deref ref body.program.types.fields[first + i]
        let value = evaluateElement(body, ref writer, child, field.type, field.offset)
        writer.add(body, field.offset, convert(body, value, field.type, child, {isGiven: true}), child, Operand.nothing())
    }

    return writer.finish(body)
}

// Returns the type that holds the values of two others, for numbers and for what is made of them, or `Invalid`.
private func joinTypes(body: *Body, left, right: TypeId)->TypeId
{
    let types    = ref body.program.types
    let isNumber = TypeTable.isNumeric(types.kindOf(left)) and TypeTable.isNumeric(types.kindOf(right))
    return left == right ? left : isNumber ? promote(body.program, left, right) : joinArrays(body, left, right)
}

// Returns the record that holds the fields of two others with the same names in the same order, or `Invalid`.
private func joinRecords(body: *Body, left, right: TypeId)->TypeId
{
    let types  = ref body.program.types
    let first  = deref types.structOf(left)
    let second = deref types.structOf(right)
    let flags  = types.get(left).flags
    if first.fieldCount != second.fieldCount or flags != types.get(right).flags or flags & .Union
    {
        return Native.Invalid
    }

    var fields: Array!{u32}
    for i in first.fieldCount
    {
        let one  = deref ref types.fields[first.firstField + i]
        let two  = deref ref types.fields[second.firstField + i]
        let type = one.name == two.name ? joinTypes(body, one.type, two.type) : Native.Invalid
        if type == Native.Invalid
        {
            return type
        }

        fields.add(one.name)
        fields.add(type)
    }

    return types.recordOf(fields.toSlice(), flags)
}

// Returns the array type that holds the elements of two others of the same size, or `Invalid`. Two records
// join by their fields.
func joinArrays(body: *Body, left, right: TypeId)->TypeId
    where ends any Program.types
{
    let types  = ref body.program.types
    let first  = deref types.get(left)
    let second = deref types.get(right)
    if first.kind == .Record and second.kind == .Record
    {
        return joinRecords(body, left, right)
    }

    if first.kind != .Array or
       second.kind != .Array or
       first.count != second.count or
       first.index != second.index
    {
        return Native.Invalid
    }

    if first.element == second.element
    {
        return left
    }

    let element = joinTypes(body, first.element, second.element)
    return element == Native.Invalid ? element : types.arrayOf(element, first.count, first.flags, first.index)
}

// Returns a value of the type that the elements of an array literal have together, or nothing when
// they need a type from their context.
func elementOfLiteral(body: *Body, node: NodeId, least: *Operand)->Operand
{
    let list = body.tree().childList(node, Slot.ArrayLiteral.Children)
    if list.count == 0
    {
        return Operand.nothing()
    }

    for child in list
    {
        switch body.tree().kindOf(insideParens(body.tree(), child))
        {
        case .AutoMemberAccessExpr, .StructLiteral, .ArrayLiteral, .FunctionExpr, .ClosureExpr: return Operand.nothing()
        default: break
        }
    }

    let wasLooking = body.isLooking
    let facts      = saveFacts(body)
    let tried      = beginAttempt(body.program)
    body.isLooking = true
    var first:    Operand
    var literals: Array!{Operand}
    let type = commonElement(body, list, ref first, ref literals)
    body.isLooking = wasLooking
    endAttempt(body.program, tried)
    restoreFacts(body, ref facts)
    if type == Native.Invalid
    {
        return Operand.nothing()
    }

    if literals.count == list.count and body.kindOf(first.type) == .IntegerLiteral
    {
        // Each of them still adapts, so the furthest ones from zero on both sides tell for the others.
        let program  = body.program
        var far, low = first
        for literal in literals
        {
            if literal.kind != .Constant or literal.type != first.type
            {
                return Operand.value(type, 0)
            }

            let wide  = program.wideOf(literal)
            let other = program.wideOf(wide.isNegative ? low : far)
            if wide.isNegative != other.isNegative or other.isNearer(wide)
            {
                low = wide.isNegative ? literal : low
                far = wide.isNegative ? far : literal
            }
        }

        deref least = low
        return far
    }

    // A literal still adapts, and what is constant can be converted by its value.
    return list.count == 1 and first.isValue() ? first : Operand.value(type, 0)
}

// Finds the type of the elements of an array literal that has no type from its context.
//
// They join as the operands of an operator do. The elements are only looked at here, and written
// later.
private func commonElement(body: *Body, children: [..] const u32, first: *Operand, literals: *Array!{Operand})->TypeId
{
    let mark  = body.builder.mark()
    let ends  = body.defers.count
    let facts = saveFacts(body)
    defer
    {
        body.builder.rewind(mark)
        body.defers.resize(ends)
        restoreFacts(body, ref facts)
    }

    var type = Native.Invalid
    var nodes: Array!{NodeId}
    for child, i in children
    {
        let isList = body.tree().kindOf(child) == .ArrayLiteral and body.kindOf(type) == .Array
        if isList and adaptsTo(body, child, type)
        {
            continue
        }

        let isAlone = isList or body.kindOf(type) == .Record and standsAlone(body, child)
        let hint    = isAlone ? Native.Invalid : type
        let value   = hint == Native.Invalid ? evaluateItem(body, child) : evaluateValue(body, child, hint)
        if value.isError()
        {
            return Native.Invalid
        }

        if i == 0
        {
            deref first = value
        }

        // A literal waits for the elements that have a type.
        if TypeTable.isLiteral(body.kindOf(value.type))
        {
            literals.add(value)
            nodes.add(child)
            continue
        }

        // The descriptions of two types are different records with the same beginning.
        let isInfo = isInfoPointer(body.program, value.type)
        if isInfo and (type == Native.Invalid ? describesNative(body.program, value) : type != value.type)
        {
            type = infoPointer(body.program)
            continue
        }

        type = type == Native.Invalid ? provenType(body, value) : joinElements(body, type, value, child)
        if type == Native.Invalid
        {
            return type
        }
    }

    if body.kindOf(type) == .Any
    {
        return type
    }

    if not literals.isEmpty() and type != Native.Invalid and not TypeTable.isNumeric(body.kindOf(type))
    {
        discard convert(body, literals[0], type, nodes[0])
        return Native.Invalid
    }

    // One that does not fit has the type it would have alone.
    for literal, i in literals
    {
        if type == Native.Invalid or not accepts(body.program, literal, type, {})
        {
            let alone = settle(body, literal, nodes[i])
            type = type == Native.Invalid ? alone.type : joinElements(body, type, alone, nodes[i])
        }
    }

    return type
}

// Returns whether a literal of a record has a type without the one of its context.
private func standsAlone(body: *Body, node: NodeId)->bool
{
    let kind = body.tree().kindOf(node)
    if kind != .StructLiteral and kind != .StructInitializerList
    {
        return false
    }

    let mark  = body.builder.mark()
    let facts = saveFacts(body)
    let tried = beginAttempt(body.program)
    let value = evaluateItem(body, node)
    endAttempt(body.program, tried)
    restoreFacts(body, ref facts)
    body.builder.rewind(mark)
    return value.isValue()
}

// Returns whether each number of an array literal fits in the type of the elements before it.
private func adaptsTo(body: *Body, node: NodeId, type: TypeId)->bool
{
    let tree     = body.tree()
    let record   = deref body.typeOf(type)
    let children = tree.childList(node, Slot.ArrayLiteral.Children)
    if record.kind != .Array or children.count != record.count
    {
        return false
    }

    for child in children
    {
        if tree.kindOf(child) == .ArrayLiteral
        {
            if not adaptsTo(body, child, record.element)
            {
                return false
            }

            continue
        }

        let value = lookQuietly(body, child)
        if value.kind != .Constant or
           not TypeTable.isNumeric(body.kindOf(record.element)) or
           not accepts(body.program, value, record.element, {})
        {
            return false
        }
    }

    return true
}

// Returns the type `alone` of a record literal, where the array literals that fit in the record `type` have its types.
private func keepLists(body: *Body, type, alone: TypeId, node: NodeId)->TypeId
{
    let tree  = body.tree()
    let types = ref body.program.types
    if tree.kindOf(node) != .StructLiteral or
       types.kindOf(type) != .Record or
       types.kindOf(alone) != .Record
    {
        return alone
    }

    let known    = deref types.structOf(type)
    let own      = deref types.structOf(alone)
    let children = tree.childList(node, Slot.StructLiteral.Children)
    if known.fieldCount != own.fieldCount or children.count != own.fieldCount
    {
        return alone
    }

    var fields: Array!{u32}
    for child, i in children
    {
        let field = deref ref types.fields[own.firstField + i]
        let given = types.fields[known.firstField + i].type
        let value = tree.kindOf(child) == .NamedArgument ? tree.child(child, Slot.NamedArgument.Value) : child
        let fits  = tree.kindOf(value) == .ArrayLiteral and adaptsTo(body, value, given)
        fields.add(field.name)
        fields.add(fits ? given : field.type)
    }

    return types.recordOf(fields.toSlice(), types.get(alone).flags)
}

// Returns the type that holds both the elements met so far and `value`, or reports it.
private func joinElements(body: *Body, type: TypeId, value: Operand, node: NodeId)->TypeId
{
    if value.type == type
    {
        return type
    }

    let isNumber = TypeTable.isNumeric(body.kindOf(type)) and TypeTable.isNumeric(body.kindOf(value.type))
    let joined   = isNumber ? promote(body.program, type, value.type) : joinArrays(body, type, keepLists(body, type, value.type, node))
    if joined != Native.Invalid
    {
        return joined
    }

    if not accepts(body.program, value, type, {})
    {
        discard convert(body, value, type, node)
        return Native.Invalid
    }

    return type
}

// Builds a case of a tagged union, whose payload is between the braces of `literal`.
//
// Without a literal, the payload is the default value of the member.
func buildCase(body: *Body, node: NodeId, type: TypeId, name: NameId, literal: NodeId)->Operand
{
    let program = body.program
    completeType(program, type)
    let destination = body.takeDestination(type)
    let layout      = deref program.types.structOf(type)
    let label       = enumValue(program, layout.tag, name)
    let place       = caseOf(program, layout.tag, label.bits)
    let text        = caseName(program, layout.tag, place)
    let index       = place != NoValue ? program.types.cases[layout.firstCase + place] : 0_u32
    var writer      = AggregateWriter{type: type, isPartial: true}
    writer.add(body, 0, label, node, destination)
    if index == 0
    {
        if literal != 0
        {
            return body.reject(.SemaErrTaggedCaseNoPayload, node, {"value", text})
        }

        noteCase(body, node, 0, type, place)
        return writer.finish(body)
    }

    let field  = deref ref program.types.fields[layout.firstField + index - 1]
    let member = program.names.get(field.name)
    if literal != 0
    {
        let list    = body.tree().childList(literal, Slot.StructInitializerList.Arguments)
        let payload = buildPayload(body, literal, list, ref writer, field, text.toString())
        writer.add(body, field.offset, payload, literal, destination)
    }
    else if field.start != NoValue
    {
        writer.add(body, field.offset, body.loadData(field.type, field.start), node, destination)
    }
    else if needsValue(body, field.type)
    {
        return body.reject(.SemaErrTaggedCaseNeedsPayload, node, {"value", text}, {"sym", member})
    }

    noteCase(body, node, 0, type, place)
    return writer.finish(body)
}

// Builds the payload of a case from what is between its braces.
private func buildPayload(body: *Body, node: NodeId, children: [..] const u32, writer: *AggregateWriter, field: Field, text: string)->Operand
{
    let tree   = body.tree()
    let kind   = body.kindOf(field.type)
    let isList = (kind == .Struct or kind == .Record or kind == .Array) and not isTagged(body.program, field.type)
    if isList and not isWhole(body, children, field.type)
    {
        return kind == .Array
               ? buildArray(body, node, children, field.type)
               : buildStruct(body, node, children, field.type, isPayload: true)
    }

    if children.count != 1
    {
        return body.reject(.SemaErrTaggedCaseScalarPayload, node, {"value", text}, {"count", Format.toString("%", children.count)})
    }

    let isNamed = tree.kindOf(children[0]) == .NamedArgument
    let child   = isNamed ? tree.child(children[0], Slot.NamedArgument.Value) : children[0]
    let value   = evaluateElement(body, writer, child, field.type, field.offset)
    return convert(body, value, field.type, child)
}

// Returns whether the braces of a case hold a value of the payload itself rather than its fields.
private func isWhole(body: *Body, children: [..] const u32, type: TypeId)->bool
{
    let tree = body.tree()
    if children.count != 1
    {
        return false
    }

    var node = children[0]
    while tree.kindOf(node) == .ParenExpr or tree.kindOf(node) == .UnaryExpr and isMoveWord(body, node)
    {
        node = tree.slot(node, 0)
    }

    switch tree.kindOf(node)
    {
    case .Identifier, .MemberAccessExpr, .IndexExpr, .CallExpr,
         .StructInitializerList, .UnaryExpr, .ConditionalExpr, .ErrorManagementExpr,
         .CastExpr, .AsCastExpr, .NullCoalescingExpr, .GenericArgListExpr:
        break

    default: return false
    }

    // It is only looked at here, and written later.
    let mark  = body.builder.mark()
    let ends  = body.defers.count
    let facts = saveFacts(body)
    let tried = beginAttempt(body.program)
    let value = evaluate(body, node)
    endAttempt(body.program, tried)
    restoreFacts(body, ref facts)
    body.builder.rewind(mark)
    body.defers.resize(ends)
    return value.isValue() and body.program.types.plainOf(value.type) == body.program.types.plainOf(type)
}
