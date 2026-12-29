#global internal
#global namespace Semantic

using Core

// What the declarations of the strict sources must say: who owns what a pointer field shows, and who holds an object that shows its owner.

// Refuses the fields of the strict sources that do not say it.
func checkFields(program: *const Program, facts: *const StructFacts, findings: *Array!{StrictFinding})
    where ends findings
{
    let types = ref program.types
    for ref layout in types.structs where layout.symbol != 0 and
                                          layout.state == .Done and
                                          program.units[program.symbols[layout.symbol].unit].isStrict
    {
        let symbol     = ref program.symbols[layout.symbol]
        let isInstance = symbol.kind == .Struct and symbol.index != 0
        for i in layout.firstField until layout.firstField + layout.fieldCount
        {
            let field = types.fields.opIndexPtr(i)
            if field.type == Native.Invalid
            {
                continue
            }

            let held = facts.heldWithUp(program, field.type)
            if held != Native.Invalid
            {
                addField(program, symbol.unit, field, .StrictErrUpOutsideChildren, {"type", String.from(program.typeName(held))}, findings)
                continue
            }

            // A field of the type that a generic struct receives has what this type says. An address without a type shows nothing.
            let item = elementOf(types, field.type)
            let kind = types.kindOf(item)
            if kind != .Pointer and kind != .BlockPointer or
               types.plainOf(types.get(item).element) == Native.Void or
               hasMark(program, field) or
               staysAlways(types, item, facts.allocator) or
               isInstance and not writesPointer(program, symbol.unit, field.token)
            {
                continue
            }

            addField(program, symbol.unit, field, .StrictErrUnmarkedPointer, {"sym", String.from(program.names.get(field.name))}, findings)
        }
    }
}

// Refuses the fields of a type that implements an interface marked `Swag.SelfContained` when they can show what a caller has: the one that
// holds such an interface takes it to show nothing that it owns. What the type owns is judged the same way.
func checkSealed(program: *const Program, facts: *const StructFacts, findings: *Array!{StrictFinding})
    where ends findings
{
    let types = ref program.types
    for ref implementation in program.interfaces.items
    {
        let layout = types.interfaceOf(implementation.goal)
        if not hasAttribute(program, ref program.symbols[layout.symbol].attributes, "SelfContained")
        {
            continue
        }

        let type = types.plainOf(program.symbols[implementation.owner].type)
        if types.kindOf(type) != .Struct
        {
            continue
        }

        let shape = types.structOf(type)
        if shape.symbol == 0 or not program.units[program.symbols[shape.symbol].unit].isStrict
        {
            continue
        }

        var seen: Array!{TypeId}
        seen.add(type)
        for i in shape.firstField until shape.firstField + shape.fieldCount
        {
            let field = types.fields.opIndexPtr(i)
            if facts.showsCaller(program, field.type, facts.useOf(i), ref seen)
            {
                addField(program, program.symbols[shape.symbol].unit, field, .StrictErrSealedView, {"sym", String.from(program.names.get(field.name))}, findings)
                findings.backPtr().args[1] = {"type", String.from(program.typeName(implementation.goal))}
            }
        }
    }
}

private func addField(program: *const Program, unit: u32, field: *const Field, id: DiagnosticId, argument: #move StrictArgument, findings: *Array!{StrictFinding})
    where ends findings
{
    let tokens = ref program.units[unit].syntax.tokens
    var item   = StrictFinding{unit: unit, start: tokens.items[field.token].start, length: tokens.lengthOf(field.token), id: id}
    item.args[0] = #move argument
    findings.add(#move item)
}

// Returns the type of the elements of an array, however many dimensions it has, or the type itself.
private func elementOf(types: *const TypeTable, type: TypeId)->TypeId
{
    var item = types.plainOf(type)
    while types.kindOf(item) == .Array
    {
        item = types.plainOf(types.get(item).element)
    }

    return item
}

// Returns whether the type written after the name of a field has a pointer.
private func writesPointer(program: *const Program, unit: u32, token: TokenId)->bool
{
    let items = ref program.units[unit].syntax.tokens.items
    var at    = token + 1
    while at < items.count and items[at].kind != .SymColon
    {
        at += 1
    }

    at += 1
    while at < items.count and not (items[at].flags & .EolBefore)
    {
        switch items[at].kind
        {
        case .SymAsterisk:
            return true

        case .SymComma, .SymEqual, .SymRightCurly:
            return false

        default:
            at += 1
        }
    }

    return false
}

impl StructFacts
{
    // Returns whether a field of this type and use can show what neither its object owns nor the program keeps for good.
    private mtd const showsCaller(program: *const Program, type: TypeId, use: AddressUse, seen: *Array!{TypeId})->bool
    {
        let types = ref program.types
        let item  = elementOf(types, type)
        let kind  = types.kindOf(item)
        if kind == .Interface
        {
            return not hasAttribute(program, ref program.symbols[types.interfaceOf(item).symbol].attributes, "SelfContained")
        }

        // A closure shows what it captured, and an `any` what it was made from.
        if kind == .Closure or kind == .Any or use == .View or use == .Unknown or use == .Up
        {
            return true
        }

        if use == .Owned and (kind == .Pointer or kind == .BlockPointer or kind == .Slice)
        {
            return .holdsCaller(program, types.get(item).element, seen)
        }

        return (kind == .Struct or kind == .Record) and .holdsCaller(program, item, seen)
    }

    // Does the same for a value that an object owns.
    private mtd const holdsCaller(program: *const Program, type: TypeId, seen: *Array!{TypeId})->bool
    {
        let types = ref program.types
        let item  = elementOf(types, type)
        switch types.kindOf(item)
        {
        case .Pointer, .BlockPointer, .Slice, .String, .CString, .Any, .Closure:
            return true

        case .Interface:
            return not hasAttribute(program, ref program.symbols[types.interfaceOf(item).symbol].attributes, "SelfContained")

        case .Struct, .Record:
            if seen.contains(item)
            {
                return false
            }

            seen.add(item)
            let shape = types.structOf(item)
            for i in shape.firstField until shape.firstField + shape.fieldCount
            {
                if .showsCaller(program, types.fields[i].type, .useOf(i), seen)
                {
                    return true
                }
            }

            return false

        default:
            return false
        }
    }

    // Returns the type with an `Up` field that a type of a library holds, or `Invalid`. Only `Children` follows this field when it moves
    // its objects, and an `Own` does not move its own.
    mtd const heldWithUp(program: *const Program, type: TypeId)->TypeId
    {
        let types = ref program.types
        let item  = types.plainOf(type)
        if types.kindOf(item) != .Struct
        {
            return Native.Invalid
        }

        let layout = types.structOf(item)
        let symbol = ref program.symbols[layout.symbol]
        if layout.symbol == 0 or symbol.kind != .Struct or symbol.index == 0 or Slice.contains(["Children", "Own"], program.names.get(symbol.name))
        {
            return Native.Invalid
        }

        let instance = ref program.instances[symbol.index - 1]
        for i in program.generics[instance.generic].paramCount
        {
            let given = program.genericArgs[instance.firstArg + i].type
            if given != Native.Invalid and .hasUp(program, given) and .holdsItself(program, item, types.plainOf(given), 0)
            {
                return given
            }
        }

        return Native.Invalid
    }

    // Returns whether a type has objects of another one, inside or behind an address that it owns.
    private mtd const holdsItself(program: *const Program, type, item: TypeId, depth: u32)->bool
    {
        const MaxDepth = 8_u32
        let types  = ref program.types
        let layout = types.structOf(type)
        for i in layout.firstField until layout.firstField + layout.fieldCount
        {
            let field = elementOf(types, types.fields[i].type)
            let kind  = types.kindOf(field)
            let goal  = kind == .Pointer or kind == .BlockPointer ? .uses[i] == .Owned ? types.plainOf(types.get(field).element) : Native.Invalid : field
            if goal == Native.Invalid
            {
                continue
            }

            if goal == item
            {
                return true
            }

            if types.kindOf(goal) == .Struct and (depth == MaxDepth or .holdsItself(program, goal, item, depth + 1))
            {
                return true
            }
        }

        return false
    }
}

impl MemoryChecker
{
    // Refuses the variables that hold an object with an `Up` field, and the writes of this field.
    private mtd judgeUps()
    {
        if not .signatures!.structs.hasAnyUp
        {
            return
        }

        let program = unwrap .program
        for ref mark in .marks!.places where mark.kind == .Named and mark.name != 0 and .regionOf[mark.value] != NoValue
        {
            let held = .signatures.structs.heldWithUp(program, .graph.regions[.graph.find(.regionOf[mark.value])].type)
            if held != Native.Invalid
            {
                .reportAt(.StrictErrUpOutsideChildren, mark.position, {"type", String.from(program.typeName(held))})
            }
        }

        for ref inst, at in .code!.code where inst.op == .Store and .isAddress(inst.a) and not .isNull(inst.b)
        {
            let region = .graph.find(.regionOf[inst.a])
            if .types.wordAt(.graph.regions[region].type, shifted(.shiftOf[inst.a], inst.imm)).use == .Up
            {
                .report(.StrictErrUntrustedOperation, cast(u32, at), {"what", String.from("the owner that a program writes in this field")})
            }
        }
    }

    private mtd const isNull(value: IrValue)->bool
    {
        for ref inst in .code!.code where inst.dst == value and value != NoValue
        {
            return inst.op == .Const and inst.imm == 0 and .writes[value] == 1
        }

        return false
    }
}
