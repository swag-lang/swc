#global internal
#global namespace Pe

using Core

// Names the records that describe the code, in a `.pdb` as in an object.
enum SymbolKind: u16
{
    End        = 0x0006
    Frame      = 0x1012
    Object     = 0x1101
    Block      = 0x1103
    Global     = 0x110D
    Public     = 0x110E
    Function   = 0x1110
    Variable   = 0x1111
    Reference  = 0x1125
    Compiler   = 0x113C
    IdFunction = 0x1147
    Build      = 0x114C
    IdEnd      = 0x114F
}

private enum TypeRecord: u16
{
    Pointer    = 0x1002
    Procedure  = 0x1008
    Arguments  = 0x1201
    Fields     = 0x1203
    MoreFields = 0x1404
    Enumerator = 0x1502
    Array      = 0x1503
    Structure  = 0x1505
    Union      = 0x1506
    Enum       = 0x1507
    Member     = 0x150D
    FunctionId = 0x1601
}

private enum NativeRecord: u16
{
    Void       = 0x0003
    Signed8    = 0x0010
    Signed16   = 0x0011
    Signed64   = 0x0076
    Unsigned8  = 0x0020
    Bool       = 0x0030
    Float32    = 0x0040
    Float64    = 0x0041
    Text       = 0x0070
    Signed32   = 0x0074
    Unsigned16 = 0x0021
    Unsigned32 = 0x0075
    Unsigned64 = 0x0077
    Character  = 0x007B
}

const FirstRecord           = 0x1000_u32     // Number of the first record of a list of types
const MaxName               = 4096_u64       // The size of a record is a number of two bytes
private const LinePart      = 0xF2_u32
private const FilePart      = 0xF4_u32
private const FileEntrySize = 8_u32

private const PointerTo   = 0x0600_u32     // Added to the number of a native type for a pointer to it
private const NoDebugType = 0_u32

// Asks for a place of the code or of the module data: four bytes for the distance in the section, which hold the
// addend, then two for the number of the section.
struct SymbolField
{
    offset: u32
    isData: bool
}

// Writes the records that describe the functions, the variables and their types, which a linker or a debugger reads.
struct CodeView
{
    program:  *const Native.Program
    places:   Native.SourcePlaces
    frames:   Native.ShownFrames
    isObject: bool     // The linker knows the addresses, and counts the places of the records
    section:  u16      // Number of the section of the code, or zero for an object

    types:      Array!{u8}      // Records of the types
    typePlaces: Array!{u32}     // Place of each one
    typeHashes: Array!{u32}     // Number that finds each one

    private
    {
        known:      Array!{u32}     // Number of each type, or zero
        references: Array!{u32}     // Number of the reference to each type, or zero
        waiting:    Array!{u32}     // Structures and unions whose fields are not written yet
    }
}

// Adds a record, after its size and its kind.
func addSymbol(bytes: *Array!{u8}, kind: SymbolKind, content: [..] const u8)->u32
{
    let start = cast(u32, bytes.count)
    let size  = (content.count + 4 + 3) & ~3_u64
    bytes.addLittleEndian(cast(u16, size - 2))
    bytes.addLittleEndian(cast(u16, kind))
    bytes.add(content)
    while bytes.count & 3
    {
        bytes.add(0_u8)
    }

    return start
}

func addText(bytes: *Array!{u8}, value: string)
{
    bytes.add(cast([..] const u8, value.count > MaxName ? value[until MaxName] : value))
    bytes.add(0_u8)
}

// Fills the end of a part of a record with bytes that tell how many are left.
private func fillRecord(bytes: *Array!{u8})
{
    while bytes.count & 3
    {
        bytes.add(cast(u8, 0xF0 + 4 - (bytes.count & 3)))
    }
}

private func addNumber(bytes: *Array!{u8}, value: u64)
{
    if value < 0x8000
    {
        bytes.addLittleEndian(cast(u16, value))
    }
    else if value <= Swag.U32.Max
    {
        bytes.addLittleEndian(0x8004_u16)
        bytes.addLittleEndian(cast(u32, value))
    }
    else
    {
        bytes.addLittleEndian(0x800A_u16)
        bytes.addLittleEndian(value)
    }
}

private func addSignedNumber(bytes: *Array!{u8}, value: s64)
{
    if value >= 0
    {
        addNumber(bytes, cast(u64, value))
        return
    }

    bytes.addLittleEndian(0x8009_u16)
    bytes.addLittleEndian(cast #bit (u64, value))
}

impl CodeView
{
    func of(program: *const Native.Program, section: u16)->CodeView
    {
        var result = CodeView{
            program: program,
            places: Native.SourcePlaces.of(program),
            frames: Native.ShownFrames.of(program),
            isObject: section == 0,
            section: section}
        result.known.resize(program.module.shown.types.count)
        result.references.resize(program.module.shown.types.count)
        return result
    }

    ////////////////////////////////////////////////////////////////////////////////////////////////
    // Functions and variables

    // Describes a function with its variables, and returns the place of its record.
    mtd writeFunction(bytes: *Array!{u8}, fields: *Array!{SymbolField}, range: Native.Range, index: u64)->u32
        where ends .typeHashes
        where ends .typePlaces
        where ends .waiting
        where ends fields
    {
        const CodeField = 28_u32     // Place of the address in the content

        // A debugger stops after what the function saves for its caller.
        var body = 0_u32
        for ref row in .places.rowsOf(range) where row.isBodyStart
        {
            body = row.at - range.start
        }

        let code = ref .program.module.functions[index]
        let type = code.shown.isEmpty() ? NoDebugType : .functionType(index)
        var content: Array!{u8}
        for value in [0_u32, 0, 0, range.size, body, range.size, type, range.start]
        {
            // The scope that holds it, its end, the next one, its size, its body, its type, then its place.
            content.addLittleEndian(value)
        }

        content.addLittleEndian(.section)
        content.add(0_u8)
        addText(ref content, code.name.toString())
        let start = addSymbol(bytes, .isObject ? .IdFunction : .Function, content.toSlice())
        fields.add(SymbolField{start + 4 + CodeField, false})
        if not code.shown.isEmpty()
        {
            .writeVariables(bytes, fields, index, start)
        }

        .closeScope(bytes, start, .isObject ? .IdEnd : .End)
        return start
    }

    // Tells a scope where it ends.
    private mtd const closeScope(bytes: *Array!{u8}, start: u32, kind: SymbolKind)
    {
        let end = addSymbol(bytes, kind, [])
        if not .isObject
        {
            Math.writeLittleEndian(bytes.storage() + start + 8, end)
        }
    }

    private mtd writeVariables(bytes: *Array!{u8}, fields: *Array!{SymbolField}, index: u64, start: u32)
    {
        const UsesStackPointer = 0x0001_4000_u32     // The variables and the parameters are found from this register
        const StackPointer     = 335_u16
        const CodeField        = 12_u32

        let shown  = ref .program.module.functions[index].shown
        let places = .program.code.map.shownPlaces.toSlice()
        let first  = .frames.firsts[index]
        let frame  = places[first]
        var content: Array!{u8}
        for value in [cast(u32, frame), 0, 0, 0, 0]
        {
            // Its size, what fills it and where, the saved registers, then its handler of exceptions.
            content.addLittleEndian(value)
        }

        content.addLittleEndian(0_u16)
        content.addLittleEndian(UsesStackPointer)
        discard addSymbol(bytes, .Frame, content.toSlice())

        let scopes = Native.ShownScopes.of(ref .places, index)
        var opened: Array!{u32}
        for ref event in scopes.events
        {
            content.clear()
            switch event.step
            {
            case .Close:
                .closeScope(bytes, opened.popBack(), .End)

            case .Open:

                // A block is a single part of the code: the one that holds all of its own.
                let from = scopes.ranges[event.index].start
                let last = scopes.ranges[event.index + event.count - 1]
                content.addLittleEndian(.isObject ? 0_u32 : opened.isEmpty() ? start : opened.back())
                content.addLittleEndian(0_u32)
                content.addLittleEndian(last.start + last.size - from)
                content.addLittleEndian(from)
                content.addLittleEndian(.section)
                content.add(0_u8)
                let block = addSymbol(bytes, .Block, content.toSlice())
                fields.add(SymbolField{block + 4 + CodeField, false})
                opened.add(block)

            case .Variable:
                let it = ref shown[event.index]
                content.addLittleEndian(cast #bit (u32, frame + places[first + 1 + event.index]))
                content.addLittleEndian(it.isIndirect ? .referenceTo(it.type) : .typeOf(it.type))
                content.addLittleEndian(StackPointer)
                addText(ref content, it.name.toString())
                discard addSymbol(bytes, .Variable, content.toSlice())
            }
        }
    }

    // Describes a variable of the module, whose place is `offset` bytes after the start of section `section`.
    mtd writeGlobal(bytes: *Array!{u8}, fields: *Array!{SymbolField}, variable: *const IrShownGlobal, section: u16, offset: u32)->u32
        where ends .typeHashes
        where ends .typePlaces
        where ends .waiting
        where ends fields
    {
        var content: Array!{u8}
        content.addLittleEndian(.typeOf(variable.type))
        content.addLittleEndian(offset)
        content.addLittleEndian(section)
        addText(ref content, variable.name.toString())
        let start = addSymbol(bytes, .Global, content.toSlice())
        fields.add(SymbolField{start + 8, true})
        return start
    }

    // Writes the lines of each function.
    mtd writeLines(bytes: *Array!{u8}, fields: *Array!{SymbolField})
        where ends fields
    {
        for range in .program.code.functions where range.size
        {
            let size  = bytes.count
            let count = fields.count
            bytes.addLittleEndian(LinePart)
            bytes.addLittleEndian(0_u32)
            fields.add(SymbolField{cast(u32, bytes.count), false})
            if .writeFunctionLines(bytes, range)
            {
                Math.writeLittleEndian(bytes.storage() + size + 4, cast(u32, bytes.count - size - 8))
            }
            else
            {
                bytes.resize(size)
                fields.resize(count)
            }
        }
    }

    // Writes one block for each part that comes from one source. Returns whether some of the code comes from the
    // sources.
    private mtd const writeFunctionLines(lines: *Array!{u8}, range: Native.Range)->bool
    {
        const IsStatement = 0x8000_0000_u32
        const Hidden      = 0x00FE_EFEE_u32     // Steps go through this code without a stop
        const MaxLine     = 0x00FF_FFFF_u32

        let first = .places.startOf(range)
        if not first.file
        {
            return false
        }

        lines.addLittleEndian(range.start)
        lines.addLittleEndian(.section)
        lines.addLittleEndian(0_u16)
        lines.addLittleEndian(range.size)

        var file  = 0_u32
        var last  = 0_u32
        var block = 0_u64
        var count = 0_u32

        func close(lines: *Array!{u8}, block: u64, count: u32)
        {
            Math.writeLittleEndian(lines.storage() + block + 4, count)
            Math.writeLittleEndian(lines.storage() + block + 8, 12 + count * 8)
        }

        for ref row in .places.rowsOf(range)
        {
            let place = .places.placeOf(row.position)
            let found = place.file ? place.file : file ? file : first.file
            let line  = place.file ? Math.min(place.line, MaxLine) : Hidden
            if found != file
            {
                if file
                {
                    close(lines, block, count)
                }

                file  = found
                block = lines.count
                count = 0
                lines.addLittleEndian((file - 1) * FileEntrySize)
                lines.addLittleEndian(0_u64)
            }
            else if line == last and not row.isBodyStart
            {
                continue
            }

            lines.addLittleEndian(row.at - range.start)
            lines.addLittleEndian(line | IsStatement)
            last  = line
            count += 1
        }

        close(lines, block, count)
        return true
    }

    // Describes the compiler.
    mtd const writeCompiler(bytes: *Array!{u8}, name: string)
    {
        const Language = 1_u32     // C++, the one that a debugger knows best
        const Machine  = 0xD0_u16

        var content: Array!{u8}
        content.addLittleEndian(0_u32)
        addText(ref content, name)
        discard addSymbol(bytes, .Object, content.toSlice())

        content.clear()
        content.addLittleEndian(Language)
        content.addLittleEndian(Machine)
        for version in [1_u16, 0, 0, 0, 1, 0, 0, 0]
        {
            // The part that reads the language, then the one that writes the code.
            content.addLittleEndian(version)
        }

        addText(ref content, "Swag compiler module")
        discard addSymbol(bytes, .Compiler, content.toSlice())
    }

    // Writes the list of the sources, whose names are at `places` in the table of names.
    mtd const writeFiles(bytes: *Array!{u8}, places: [..] const u32)
    {
        // Nothing checks that a source is still the same: no number follows its name.
        bytes.addLittleEndian(FilePart)
        bytes.addLittleEndian(cast(u32, places.count) * FileEntrySize)
        for at in places
        {
            bytes.addLittleEndian(at)
            bytes.addLittleEndian(0_u32)
        }
    }

    ////////////////////////////////////////////////////////////////////////////////////////////////
    // Types

    // Writes the fields of what the other records only name.
    mtd settleTypes()
        where ends .typeHashes
        where ends .typePlaces
        where ends .waiting
    {
        while not .waiting.isEmpty()
        {
            .writeWhole(.waiting.popBack())
        }
    }

    private mtd addRecord(kind: TypeRecord, content: [..] const u8, name = "")->u32
    {
        let start = cast(u32, .types.count)
        let size  = (content.count + 4 + 3) & ~3_u64
        .types.addLittleEndian(cast(u16, size - 2))
        .types.addLittleEndian(cast(u16, kind))
        .types.add(content)
        fillRecord(ref .types)
        .typePlaces.add(start)
        .typeHashes.add(name.count ? hashOf(name) : checkOf(.types[start until .types.count]))
        return FirstRecord + cast(u32, .typePlaces.count) - 1
    }

    // Returns the number of a type, which is written if needed.
    private mtd typeOf(type: u32)->u32
    {
        if type == NoValue
        {
            return cast(u16, NativeRecord.Void)
        }

        if .known[type] == 0
        {
            let number = .writeType(ref .program.module.shown.types[type], type)
            .known[type] = number
        }

        return .known[type]
    }

    private mtd pointerTo(element: u32, isReference = false)->u32
    {
        const Near64    = 0x0001_000C_u32     // Eight bytes
        const Reference = 0x20_u32

        if element < PointerTo and not isReference
        {
            return PointerTo | element
        }

        var content: Array!{u8}
        content.addLittleEndian(element)
        content.addLittleEndian(isReference ? Near64 | Reference : Near64)
        return .addRecord(.Pointer, content.toSlice())
    }

    // Returns the type of a variable whose address is known, which a debugger shows as the value there.
    private mtd referenceTo(type: u32)->u32
    {
        if .references[type] == 0
        {
            .references[type] = .pointerTo(.typeOf(type), true)
        }

        return .references[type]
    }

    private mtd functionType(index: u64)->u32
    {
        let code = ref .program.module.functions[index]
        var params: Array!{u32}
        for ref it in code.shown where it.isParameter
        {
            params.add(.typeOf(it.type))
        }

        let result = .procedure(.typeOf(code.shownResult), params.toSlice())
        if not .isObject
        {
            return result
        }

        var content: Array!{u8}
        content.addLittleEndian(0_u32)
        content.addLittleEndian(result)
        addText(ref content, code.name.toString())
        return .addRecord(.FunctionId, content.toSlice())
    }

    private mtd procedure(result: u32, params: [..] const u32)->u32
    {
        var content: Array!{u8}
        content.addLittleEndian(cast(u32, params.count))
        for param in params
        {
            content.addLittleEndian(param)
        }

        let list = .addRecord(.Arguments, content.toSlice())
        content.clear()
        content.addLittleEndian(result)
        content.addLittleEndian(0_u16)
        content.addLittleEndian(cast(u16, params.count))
        content.addLittleEndian(list)
        return .addRecord(.Procedure, content.toSlice())
    }

    private mtd writeType(type: *const IrShownType, index: u32)->u32
    {
        let name = type.name.toString()
        var content: Array!{u8}
        switch type.kind
        {
        case .Bool:
            return cast(u16, NativeRecord.Bool)

        case .Character:
            return cast(u16, NativeRecord.Character)

        case .Text:
            return cast(u16, NativeRecord.Text)

        case .Float:
            return cast(u16, type.size == 4 ? NativeRecord.Float32 : NativeRecord.Float64)

        case .Signed:
            const Signed: [4] NativeRecord = [.Signed8, .Signed16, .Signed32, .Signed64]
            return cast(u16, Signed[Swag.trailingZeros(type.size)])

        case .Unsigned:
            const Unsigned: [4] NativeRecord = [.Unsigned8, .Unsigned16, .Unsigned32, .Unsigned64]
            return cast(u16, Unsigned[Swag.trailingZeros(type.size)])

        case .Address:
            return .pointerTo(.typeOf(type.element))

        case .Array:
            content.addLittleEndian(.typeOf(type.element))
            content.addLittleEndian(cast(u32, cast(u16, NativeRecord.Unsigned64)))
            addNumber(ref content, type.size)
            content.add(0_u8)
            return .addRecord(.Array, content.toSlice())

        case .Function:
            var params: Array!{u32}
            for ref it in .program.module.shown.membersOf(type)
            {
                params.add(.typeOf(it.type))
            }

            return .procedure(.typeOf(type.element), params.toSlice())

        case .Enumeration:
            let isSigned = .program.module.shown.types[type.element].kind == .Signed
            var parts: Array!{Array!{u8}}
            for ref it in .program.module.shown.membersOf(type)
            {
                var part: Array!{u8}
                part.addLittleEndian(cast(u16, TypeRecord.Enumerator))
                part.addLittleEndian(3_u16)
                if isSigned
                {
                    addSignedNumber(ref part, Native.signedValue(it.value, type.size))
                }
                else
                {
                    addNumber(ref part, it.value)
                }

                addText(ref part, it.name.toString())
                parts.add(#move part)
            }

            let list = .writeFields(ref parts)
            content.addLittleEndian(cast(u16, Math.min(parts.count, 0xFFFF)))
            content.addLittleEndian(0_u16)
            content.addLittleEndian(.typeOf(type.element))
            content.addLittleEndian(list)
            addText(ref content, name)
            return .addRecord(.Enum, content.toSlice(), name)

        case .Structure, .Union, .Opaque:

            // Only its name is written here: its fields can refer to it.
            .waiting.add(index)
            return .writeCompound(type, 0, 0, false)
        }
    }

    private mtd writeCompound(type: *const IrShownType, count, fields: u32, isWhole: bool)->u32
    {
        const NamesOnly = 0x80_u16

        let name = type.name.toString()
        var content: Array!{u8}
        content.addLittleEndian(cast(u16, Math.min(count, 0xFFFF)))
        content.addLittleEndian(isWhole ? 0_u16 : NamesOnly)
        content.addLittleEndian(fields)
        if type.kind != .Union
        {
            // The type that it derives from, and its table of functions.
            content.addLittleEndian(0_u64)
        }

        addNumber(ref content, isWhole ? type.size : 0)
        addText(ref content, name)
        return .addRecord(type.kind == .Union ? .Union : .Structure, content.toSlice(), isWhole ? name : "")
    }

    private mtd writeWhole(index: u32)
    {
        let type = ref .program.module.shown.types[index]
        var parts: Array!{Array!{u8}}
        for ref it in .program.module.shown.membersOf(type) where it.type != NoValue
        {
            var part: Array!{u8}
            part.addLittleEndian(cast(u16, TypeRecord.Member))
            part.addLittleEndian(3_u16)
            part.addLittleEndian(.typeOf(it.type))
            addNumber(ref part, it.value)
            addText(ref part, it.name.toString())
            parts.add(#move part)
        }

        let list = .writeFields(ref parts)
        discard .writeCompound(type, cast(u32, parts.count), list, true)
    }

    // Writes the parts of a type in as many records as their size needs, the last one first: a record only refers to
    // those before it.
    private mtd writeFields(parts: *Array!{Array!{u8}})->u32
    {
        const MaxSize = 0xF000_u64

        var starts: Array!{u64}
        var size = MaxSize
        for i in parts.count
        {
            let part = ref parts[i]
            fillRecord(part)
            if size + part.count > MaxSize
            {
                starts.add(i)
                size = 0
            }

            size += part.count
        }

        var next = 0_u32
        for i in reversed(Math.max(starts.count, 1))
        {
            var content: Array!{u8}
            let first = i < starts.count ? starts[i] : 0
            let last  = i + 1 < starts.count ? starts[i + 1] : parts.count
            for j in first until last
            {
                content.add(parts[j].toSlice())
            }

            if next
            {
                content.addLittleEndian(cast(u16, TypeRecord.MoreFields))
                content.addLittleEndian(0_u16)
                content.addLittleEndian(next)
            }

            next = .addRecord(.Fields, content.toSlice())
        }

        return next
    }
}
