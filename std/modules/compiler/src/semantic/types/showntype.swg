#global internal
#global namespace Semantic

using Core

// Describes the types that a debugger needs, each one once.
private struct ShownTypes
{
    program: *Program
    known:   Array!{u32}        // Place of each type in the described ones plus one, or zero
    types:   Array!{TypeId}     // Type behind each described one, or `Invalid` for the code that a function type refers to
}

// Replaces the types of the shown variables by their description, and lists the variables of the module.
func describeShown(program: *Program)
{
    if not program.showsVariables
    {
        return
    }

    var shown = ShownTypes{program: program}
    shown.known.resize(program.types.records.count)
    for ref function in program.module.functions
    {
        for ref it in function.shown
        {
            it.type = shown.of(it.type)
        }

        if function.shownResult != NoValue
        {
            function.shownResult = shown.of(function.shownResult)
        }
    }

    // The fields of a tuple have no scope. A `tls` variable has one place for each thread, which nothing describes.
    for ref symbol, i in program.symbols where symbol.kind == .Global and
                                               symbol.state == .Done and
                                               symbol.value.kind == .Place and
                                               symbol.value.count == 0 and
                                               not program.units[symbol.unit].isOwn
    {
        let source = ref program.units[symbol.unit]
        program.module.shown.globals.add(IrShownGlobal{
            name: program.fullName(cast(u32, i)),
            type: shown.of(symbol.type),
            offset: symbol.value.bits,
            position: source.base + source.syntax.tokens.items[symbol.token].start})
    }

    // Describing a type can add others.
    var next = 0_u64
    while next < shown.types.count
    {
        shown.describe(cast(u32, next))
        next += 1
    }
}

private impl ShownTypes
{
    // Returns the place of a type, or `NoValue` for nothing.
    mtd of(type: TypeId)->u32
    {
        if type == Native.Void or type == Native.Invalid
        {
            return NoValue
        }

        if type >= .known.count
        {
            .known.resize(.program.types.records.count)
        }

        if .known[type] == 0
        {
            .add(type, {name: .program.typeName(type), size: .program.types.sizeOf(type)})
            .known[type] = cast(u32, .types.count)
        }

        return .known[type] - 1
    }

    mtd add(type: TypeId, shown: IrShownType)
    {
        .types.add(type)
        .program.module.shown.types.add(shown)
    }

    mtd describe(index: u32)
    {
        let type = .types[index]
        if type == Native.Invalid
        {
            return
        }

        var shown = .program.module.shown.types[index]
        shown.first = cast(u32, .program.module.shown.members.count)
        .fill(ref shown, type)
        shown.members = cast(u32, .program.module.shown.members.count) - shown.first
        .program.module.shown.types[index] = shown
    }

    mtd member(name: string, type: u32, value: u64)
    {
        .program.module.shown.members.add(IrShownMember{String.from(name), type, value})
    }

    // Returns the type of the address of a value.
    mtd addressOf(type: TypeId, flags: TypeFlags = .Zero)->u32
    {
        return .of(.program.types.pointerTo(type, flags))
    }

    mtd fill(shown: *IrShownType, type: TypeId)
    {
        let types  = ref .program.types
        let record = deref types.get(type)
        let flags  = record.flags & .Const
        switch record.kind
        {
        case .Bool:
            shown.kind = .Bool

        case .Rune, .CharacterLiteral:
            shown.kind = .Character

        case .S8, .S16, .S32, .S64, .IntegerLiteral:
            shown.kind = .Signed

        case .U8, .U16, .U32, .U64:
            shown.kind = .Unsigned

        case .F32, .F64, .FloatLiteral:
            shown.kind = .Float

        case .String:
            shown.kind = .Structure
            .member("buffer", .of(types.byteText()), 0)
            .member("count", .of(Native.U64), 8)

        case .CString:
            shown.kind    = .Address
            shown.element = .text()

        case .Any:
            shown.kind = .Structure
            .member("buffer", .addressOf(Native.Void), 0)
            .member("type", .of(Native.U64), 8)

        case .Interface:
            shown.kind = .Structure
            .member("object", .addressOf(Native.Void), 0)
            .member("table", .addressOf(Native.Void), 8)

        case .Pointer, .BlockPointer:
            shown.kind    = .Address
            shown.element = .of(record.element)

        case .Null:
            shown.kind = .Address

        case .Slice, .Variadic:
            shown.kind = .Structure
            .member("buffer", .addressOf(record.element, flags), 0)
            .member("count", .of(Native.U64), 8)

        case .Array:
            shown.kind    = .Array
            shown.element = .of(record.element)
            shown.count   = record.count

        case .Closure:
            shown.kind = .Structure
            .member("code", .addressOf(Native.Void), 0)
            .member("captured", .of(types.arrayOf(Native.U8, ClosureCaptureSize)), 8)

        case .Function:
            shown.kind    = .Address
            shown.element = cast(u32, .types.count)
            .add(Native.Invalid, .codeOf(type))

        case .Enum:
            .fillEnum(shown, type)

        case .Struct, .Record:
            .fillStruct(shown, type)

        default:
            break
        }
    }

    // Returns the type of the bytes of a text.
    mtd text()->u32
    {
        for ref it, i in .program.module.shown.types where it.kind == .Text
        {
            return cast(u32, i)
        }

        .add(Native.Invalid, {name: "u8", kind: .Text, size: 1})
        return cast(u32, .types.count - 1)
    }

    // Describes the code that a function type refers to. Its parameters are described at once.
    mtd codeOf(type: TypeId)->IrShownType
    {
        let types  = ref .program.types
        let record = deref types.get(type)
        var params: Array!{u32}
        for i in record.count
        {
            params.add(.of(types.paramOf(type, i)))
        }

        let result = .of(record.element)
        let first  = cast(u32, .program.module.shown.members.count)
        for param in params
        {
            .member("", param, 0)
        }

        return {name: .program.typeName(type), kind: .Function, element: result, first: first, members: cast(u32, params.count)}
    }

    mtd fillEnum(shown: *IrShownType, type: TypeId)
    {
        let types  = ref .program.types
        let layout = deref types.enumOf(type)
        if layout.state != .Done
        {
            return
        }

        if not TypeTable.isInteger(types.kindOf(layout.underlying))
        {
            .fill(shown, layout.underlying)
            return
        }

        shown.kind    = .Enumeration
        shown.element = .of(layout.underlying)
        for i in layout.firstMember until layout.firstMember + layout.memberCount
        {
            .member(.program.names.get(types.members[i].name), shown.element, types.members[i].bits)
        }
    }

    mtd fillStruct(shown: *IrShownType, type: TypeId)
    {
        let types  = ref .program.types
        let layout = deref types.structOf(type)
        if layout.state != .Done and layout.symbol != 0
        {
            return
        }

        shown.kind = types.get(type).flags & .Union and layout.tag == Native.Invalid ? .Union : .Structure
        if layout.tag != Native.Invalid
        {
            .member("tag", .of(layout.tag), 0)
        }

        for i in layout.fieldCount
        {
            let field = deref ref types.fields[layout.firstField + i]
            let name  = field.name ? String.from(.program.names.get(field.name)) : Format.toString("item%", i)
            .member(name.toString(), .of(field.type), field.offset)
        }
    }
}
