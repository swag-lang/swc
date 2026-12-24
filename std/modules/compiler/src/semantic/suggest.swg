#global internal
#global namespace Semantic

using Core

// Finds the name that a program probably meant, for the errors about a name that nothing declares.

// Names seen so far, and the closest one to what is written.
struct NameSearch
{
    text:     string          // Name written in the program
    best:     string = ""     // Closest name, or nothing
    distance: u64    = Swag.U64.Max     // Number of letters to change to get from one to the other
}

impl NameSearch
{
    mtd add(name: string)
        where .best keeps name
    {
        if name.count == 0
        {
            return
        }

        let distance = distanceBetween(cast([..] const u8, .text), cast([..] const u8, name))
        if distance < .distance
        {
            .distance = distance
            .best     = name
        }
    }

    // Adds what a scope declares and that a source sees.
    mtd addScope(program: *const Program, unit: u32, parent: SymbolId)
        where .best keeps program
    {
        for ref symbol in program.symbols where symbol.parent == parent and (not symbol.isPrivate or symbol.unit == unit)
        {
            .add(program.names.get(symbol.name))
        }
    }

    // Returns the closest name when it is near enough for a mistyped one.
    mtd const result()->string
    {
        let limit = Math.max(1_u64, Math.min(3_u64, .text.count / 3))
        return .text.count < 3 or .distance > limit ? "" : .best
    }
}

// Returns the number of letters to add, to remove, to change or to swap with the next one to make a text another one.
private func distanceBetween(left, right: [..] const u8)->u64
{
    var older, last, next: Array!{u64}
    for j in 0 to right.count
    {
        last.add(j)
    }

    older.resize(right.count + 1)
    next.resize(right.count + 1)
    for i in 1 to left.count
    {
        next[0] = i
        for j in 1 to right.count
        {
            let isSame = left[i - 1] == right[j - 1]
            next[j] = Math.min(Math.min(next[j - 1], last[j]) + 1, last[j - 1] + (isSame ? 0_u64 : 1_u64))
            if i > 1 and j > 1 and left[i - 1] == right[j - 2] and left[i - 2] == right[j - 1]
            {
                next[j] = Math.min(next[j], older[j - 2] + 1)
            }
        }

        swap(ref older, ref last)
        swap(ref last, ref next)
    }

    return last[right.count]
}

// Types of other languages, with the ones that hold the same values.
private const OtherNames: [?] {other: string, name: string} = [
    {"int",       "s32"},
    {"uint",      "u32"},
    {"short",     "s16"},
    {"ushort",    "u16"},
    {"long",      "s64"},
    {"ulong",     "u64"},
    {"byte",      "u8"},
    {"sbyte",     "s8"},
    {"float",     "f32"},
    {"double",    "f64"},
    {"boolean",   "bool"},
    {"str",       "string"},
    {"i8",        "s8"},
    {"i16",       "s16"},
    {"i32",       "s32"},
    {"i64",       "s64"},
    {"isize",     "s64"},
    {"usize",     "u64"},
    {"size_t",    "u64"},
    {"int8_t",    "s8"},
    {"int16_t",   "s16"},
    {"int32_t",   "s32"},
    {"int64_t",   "s64"},
    {"uint8_t",   "u8"},
    {"uint16_t",  "u16"},
    {"uint32_t",  "u32"},
    {"uint64_t",  "u64"}
]

// Returns the type that another language names this way, or nothing.
private func knownName(text: string)->string
{
    for item in OtherNames where item.other == text
    {
        return item.name
    }

    return ""
}

// Reports a name that nothing declares, with the closest one that the code can use.
func rejectUnknown(body: *Body, node: NodeId, name: NameId)->Operand
{
    let program = body.program
    var search  = NameSearch{text: program.names.get(name)}
    if program.quiet == 0
    {
        if reportHidden(body, node, name, 0)
        {
            return Operand.error()
        }

        for ref local in body.locals where not local.isOuter
        {
            search.add(program.names.get(local.name))
        }

        var space = body.parent
        while true
        {
            search.addScope(program, body.unit, space)
            if space == RootSymbol
            {
                break
            }

            space = program.symbols[space].parent
        }
    }

    let close = search.result()
    let near  = close.count == 0 ? knownName(search.text) : close
    return near.count == 0
           ? body.reject(.SemaErrUnknownSymbol, node, {"sym", search.text})
           : body.reject(.SemaErrUnknownSymbol, node, {"sym", search.text}, {"value", near})
}

// Returns the member of a scope, and the field of a type when there is one, whose name is close to another one.
func nearestMember(body: *Body, space: SymbolId, type: TypeId, name: NameId)->string
{
    let program = body.program
    var search  = NameSearch{text: program.names.get(name)}
    if program.quiet != 0
    {
        return ""
    }

    let kind = program.types.kindOf(type)
    if kind == .Struct or kind == .Record
    {
        let layout = deref program.types.structOf(type)
        for i in layout.fieldCount
        {
            search.add(program.names.get(program.types.fields[layout.firstField + i].name))
        }
    }
    else if kind == .Enum
    {
        let layout = deref program.types.enumOf(type)
        for i in layout.memberCount
        {
            search.add(program.names.get(program.types.members[layout.firstMember + i].name))
        }
    }

    if space != 0
    {
        search.addScope(program, body.unit, space)
    }

    return search.result()
}

// ------------------------------------------------------------------------------------------------
// Choices

// Holds the names that a message lists, only the first ones when there are many.
struct NameList
{
    text:  String     // The names, each one between quotes
    count: u32        // Number of names given
}

impl NameList
{
    mtd add(name: string)
    {
        const Limit = 8
        .count += 1
        if .count <= Limit
        {
            .text.append(.count != 1 ? ", " : "")
            .text.appendFormat("'%'", name)
        }
        else if .count == Limit + 1
        {
            .text.append(", ...")
        }
    }
}

// Tells in a note which values an enum has, or which fields a struct has.
func explainMembers(program: *Program, type: TypeId)
{
    var names: NameList
    let kind = program.types.kindOf(type)
    if kind == .Enum
    {
        let layout = deref program.types.enumOf(type)
        for i in layout.memberCount
        {
            names.add(program.names.get(program.types.members[layout.firstMember + i].name))
        }
    }
    else if kind == .Struct or kind == .Record
    {
        let layout = deref program.types.structOf(type)
        for i in layout.fieldCount
        {
            names.add(program.names.get(program.types.fields[layout.firstField + i].name))
        }
    }

    if names.count != 0
    {
        program.explain(kind == .Enum ? DiagnosticId.SemaNoteAvailableEnumValues : .SemaNoteAvailableStructFields, {"values", names.text})
    }
}
