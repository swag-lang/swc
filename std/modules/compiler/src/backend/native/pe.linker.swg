#global internal
#global namespace Pe

using Core

private enum ClassOf: u8
{
    External     = 2
    Static       = 3
    WeakExternal = 105
}

// Tells which one stays of the sections that several objects give.
private enum Selection: u8
{
    None        = 0
    Single      = 1     // There must be one only
    Any         = 2
    SameSize    = 3
    Same        = 4
    Associative = 5     // Follows another section
    Largest     = 6
    Newest      = 7
}

private const Absolute = -1_s32

private struct InputSection
{
    name:       string = ""
    flags:      u32
    offset:     u64
    size:       u64
    relocation: u64     // Place of its list of addresses
    count:      u64     // Number of these
    align:      u64
    selection:  Selection
    leader:     u32    = NoValue     // Symbol that names the section for the other objects
    parent:     u32      // Number of the section to follow
    isLeft:     bool     // Another object gave the same one already
    isPlaced:   bool     // It is in a part of the program
    part:       Native.LinkedPart
    place:      u32
}

private struct InputSymbol
{
    name:    string = ""
    section: s32
    value:   u64
    kind:    u8      // Zero for what only completes the symbol before
    other:   u32    = NoValue     // Symbol to use when no object defines a weak one
    search:  u32     // How to look for a weak one
}

private struct InputObject
{
    name:     string        = ""
    bytes:    [..] const u8 = []
    sections: Array!{InputSection}
    symbols:  Array!{InputSymbol}
    names:    u64     // Place of the long names
    isTaken:  bool
}

private struct SymbolPlace
{
    object: u32
    symbol: u32
}

private struct SectionPlace
{
    object:  u32
    section: u32
}

// Describes a function or a variable that an import library offers.
private struct Offer
{
    symbol:  string = ""     // Name in the library
    library: string = ""
    ordinal: u32    = NoValue     // Number in the library, in place of the name
    isCode:  bool
    head:    string = ""     // Symbol of the object that names the library, when each function has an object
}

private struct FunctionFrame
{
    start: u32
    end:   u32
    info:  Native.LinkedPlace
    last:  s64     // Distance of the end from the start, for the field
}

private struct ByteRange
{
    start: u32
    end:   u32
    isSet: bool
}

private struct Linker
{
    program:     *Native.Program
    out:         *Native.Linked
    objects:     Array!{InputObject}
    providers:   HashTable!{string, u32}     // Object that defines each symbol of the archives
    offers:      Array!{Offer}
    noted:       Array!{Offer}     // Imports that the objects of this compiler need
    offered:     HashTable!{string, u32}     // Offer of each symbol
    definitions: HashTable!{string, SymbolPlace}
    weak:        HashTable!{string, SymbolPlace}     // Weak symbols that have another one to use
    alternates:  HashTable!{string, string}          // Symbol to use when nothing defines the first one
    alternated:  Array!{string}     // Their names in the order of the objects
    groups:      HashTable!{string, SectionPlace}
    known:       HashTable!{string, u32}     // Imports of the program by their symbols
    imports:     HashTable!{String, u32}     // Every import, by its library and its symbol
    importCount: u32
    commons:     HashTable!{string, u32}     // Place of each one in the data
    slots:       HashTable!{u64, u32}        // Slot with the address of a byte of a part
    stubs:       HashTable!{u32, u32}        // Jump to each import
    waiting:     Array!{u32}                 // Taken objects whose symbols are not looked for yet
    order:       Array!{u32}                 // Taken objects
    frames:      Array!{FunctionFrame}

    // Functions to call, in the sections `.CRT$XI`, `.CRT$XC`, `.CRT$XP`, `.CRT$XT` and `.CRT$XL`.
    calls: [5] ByteRange

    threads:            ByteRange     // Variables of a new thread, in the constants
    threadAlign:        u64 = 1
    threadIndex:        u32 = NoValue     // Number of the variables of the threads of this file, in the data
    ends:               u32 = NoValue     // First of the functions to run at the end, in the data
    info:               u32 = NoValue     // Description of the frame of the functions made here
    atExit:             u32 = NoValue     // Functions made here, in the text
    probe:              u32 = NoValue
    start, stop, leave: u32
}

private const HeaderSize       = 20_u64
private const SectionEntrySize = 40_u64
private const RelocationSize   = 10_u64
private const SlotPrefix       = "__imp_"

// Numbers of the lists of functions to call.
private const EarlyCalls  = 0_u64
private const FirstCalls  = 1_u64
private const LastCalls   = 2_u64
private const FinalCalls  = 3_u64
private const ThreadCalls = 4_u64

private func refuse(message: String) fail
{
    fail Errors.BadParameterError{Errors.mkString(message.toString())}
}

// Takes from the archives the objects that the program needs, and resolves their symbols.
//
// An import of the program whose library is one of the archives then refers to a slot of the linked data, or to the
// function of a shared library when the archive only names this one. `libraries` holds what the objects can need too:
// other archives, and shared libraries.
func linkObjects(program: *Native.Program, archives, libraries: [..] const NativeArchive, out: *Native.Linked) fail
{
    var linker = Linker{program: program, out: out}
    for list in [archives, libraries]
    {
        for ref file in list
        {
            if isImage(file.bytes)
            {
                try linker.readLibrary(file)
                continue
            }

            for ref member in try Native.membersOf(file)
            {
                try linker.read(member)
            }
        }
    }

    for ref it in linker.noted
    {
        linker.offer(it.symbol, it)
    }

    // The program can use a library of C that no file describes.
    for library in program.libraries where isRuntime(library)
    {
        linker.offer("exit", Offer{symbol: "exit", library: library, isCode: true})
        if Utf8.startsWith(cast([..] const u8, library), "ucrtbase", .Latin1NoCase)
        {
            linker.offer("_crt_atexit", Offer{symbol: "_crt_atexit", library: library, isCode: true})
        }

        break
    }

    try linker.nameLibraries()
    try linker.take(archives)
    try linker.placeSections()
    linker.keepImports(archives)
    try linker.writeFields()
    try linker.writeFunctions()
    try linker.writeThreads()
    linker.writeFrames()
    try linker.resolveProgram(archives)
}

// Returns the libraries that the objects of an archive ask for, as `libcmt` or `kernel32.lib`.
func defaultLibrariesOf(name: string, bytes: [..] const u8)->Array!{String} fail
{
    let file = NativeArchive{name, bytes}
    var result: #returntype
    if isImage(bytes)
    {
        return result
    }

    for ref member in try Native.membersOf(ref file)
    {
        if isShortImport(member.bytes)
        {
            continue
        }

        let object = try readObject(member)
        for ref it in directivesOf(ref object) where it.name == "defaultlib"
        {
            result.add(it.value)
        }
    }

    return result
}

private impl Linker
{
    ////////////////////////////////////////////////////////////////////////////////////////////////
    // Reading

    mtd read(file: *const NativeArchive) fail
    {
        if isShortImport(file.bytes)
        {
            try .readShortImport(file)
            return
        }

        var object = try readObject(file)
        if .readLongImport(ref object)
        {
            return
        }

        let index = cast(u32, .objects.count)
        for ref it in object.symbols where isDefined(it) or it.kind == cast(u8, ClassOf.WeakExternal)
        {
            if not .providers.contains(it.name)
            {
                .providers.add(it.name, index)
            }
        }

        .noted.add(importsOf(ref object).toSlice())
        .objects.add(#move object)
    }

    mtd offer(name: string, offer: Offer)
    {
        if not .offered.contains(name)
        {
            .offered.add(name, cast(u32, .offers.count))
            .offers.add(offer)
        }
    }

    // Reads the short form of an import, which has no section.
    mtd readShortImport(file: *const NativeArchive) fail
    {
        const NameByNumber = 0_u16
        const NameWithout  = 2_u16     // Without the first `?`, `@` or `_`
        const NameOnly     = 3_u16     // The same, until the next `@`
        const NameOther    = 4_u16     // The name comes after the library

        let bytes   = file.bytes
        let kind    = Math.readLittleEndian!{u16}(bytes, 18)
        let symbol  = textAt(bytes, HeaderSize)
        let library = textAt(bytes, HeaderSize + symbol.count + 1)
        if symbol.count == 0 or library.count == 0
        {
            try refuse(Format.toString("'%' has an import without a name", file.name))
        }

        var it   = Offer{symbol: symbol, library: library, isCode: kind & 3 != 1}
        let form = kind >> 2 & 7
        if form == NameByNumber
        {
            it.ordinal = Math.readLittleEndian!{u16}(bytes, 16)
        }
        else if form == NameWithout or form == NameOnly
        {
            if symbol[0] == '?' or symbol[0] == '@' or symbol[0] == '_'
            {
                it.symbol = symbol[1 until symbol.count]
            }

            let end = Utf8.indexOf(cast([..] const u8, it.symbol), '@'_u8)
            if form == NameOnly and end != Swag.U64.Max
            {
                it.symbol = it.symbol[until end]
            }
        }
        else if form == NameOther
        {
            it.symbol = textAt(bytes, HeaderSize + symbol.count + library.count + 2)
        }

        .offer(symbol, it)
    }

    // Reads the long form of an import, an object with the tables of the loader, and returns whether `object` is one.
    mtd readLongImport(object: *InputObject)->bool
    {
        for ref it in object.symbols where isDefined(it) and Utf8.startsWith(cast([..] const u8, it.name), SlotPrefix)
        {
            let slot = ref object.sections[cast(u32, it.section) - 1]
            if slot.name != ".idata$5"
            {
                return false
            }

            var added = Offer{isCode: false}
            let name  = it.name[SlotPrefix.count until it.name.count]
            for ref other in object.symbols where isDefined(other) and other.name == name
            {
                added.isCode = true
            }

            for ref other in object.symbols where other.kind == cast(u8, ClassOf.External) and other.section == 0
            {
                added.head = other.name
                break
            }

            if slot.count
            {
                // The name comes after a number of two bytes.
                let symbol = Math.readLittleEndian!{u32}(object.bytes, slot.relocation + 4)
                if symbol >= object.symbols.count or object.symbols[symbol].section <= 0
                {
                    return false
                }

                let place = ref object.symbols[symbol]
                added.symbol = textAt(object.bytes, object.sections[cast(u32, place.section) - 1].offset + place.value + 2)
            }
            else if slot.size >= 8
            {
                added.ordinal = Math.readLittleEndian!{u16}(object.bytes, slot.offset)
            }

            .offer(name, added)
            return true
        }

        return false
    }

    // Finds the library of the imports that have an object each.
    mtd nameLibraries() fail
    {
        const NameField = 12_u32

        for ref it in .offers where it.library.count == 0
        {
            if let head = .providers.tryFind(it.head)
            {
                let object = ref .objects[head.value]
                for ref section in object.sections where section.name == ".idata$2"
                {
                    for i in section.count
                    {
                        let at = section.relocation + i * RelocationSize
                        if Math.readLittleEndian!{u32}(object.bytes, at) == NameField
                        {
                            it.library = .textOf(object, Math.readLittleEndian!{u32}(object.bytes, at + 4))
                        }
                    }
                }
            }

            if it.library.count == 0
            {
                try refuse(Format.toString("the import library of '%' does not name its library", it.symbol))
            }
        }
    }

    // Returns the text at a symbol, which another object can define.
    mtd const textOf(object: *const InputObject, symbol: u32)->string
    {
        if symbol >= object.symbols.count
        {
            return ""
        }

        let it = ref object.symbols[symbol]
        if it.section > 0
        {
            return textAt(object.bytes, object.sections[cast(u32, it.section) - 1].offset + it.value)
        }

        if let provider = .providers.tryFind(it.name)
        {
            let other = ref .objects[provider.value]
            for ref found, i in other.symbols where isDefined(found) and found.name == it.name and found.section > 0
            {
                return .textOf(other, cast(u32, i))
            }
        }

        return ""
    }

    // Lists what a shared library exports.
    mtd readLibrary(file: *const NativeArchive) fail
    {
        let bytes = file.bytes
        let start = cast(u64, Math.readLittleEndian!{u32}(bytes, 60))
        if start + 264 > bytes.count or
           cast(string, bytes[start until start + 4]) != "PE\0\0" or
           Math.readLittleEndian!{u16}(bytes, start + 24) != 0x20B
        {
            try refuse(Format.toString("'%' is not a library for Windows on x86-64", file.name))
        }

        let count = cast(u64, Math.readLittleEndian!{u16}(bytes, start + 6))
        let table = start + 24 + Math.readLittleEndian!{u16}(bytes, start + 20)

        let first   = Math.readLittleEndian!{u32}(bytes, start + 136)
        let size    = Math.readLittleEndian!{u32}(bytes, start + 140)
        let exports = cast(u64, findAddress(bytes, table, count, first).offset)
        if exports == 0 or exports + 40 > bytes.count
        {
            return
        }

        let named     = cast(u64, Math.readLittleEndian!{u32}(bytes, exports + 24))
        let functions = cast(u64, findAddress(bytes, table, count, Math.readLittleEndian!{u32}(bytes, exports + 28)).offset)
        let names     = cast(u64, findAddress(bytes, table, count, Math.readLittleEndian!{u32}(bytes, exports + 32)).offset)
        let ranks     = cast(u64, findAddress(bytes, table, count, Math.readLittleEndian!{u32}(bytes, exports + 36)).offset)
        if names + named * 4 > bytes.count or ranks + named * 2 > bytes.count
        {
            try refuse(Format.toString("'%' has a wrong list of functions", file.name))
        }

        for i in named
        {
            let name = textAt(bytes, findAddress(bytes, table, count, Math.readLittleEndian!{u32}(bytes, names + i * 4)).offset)
            let rank = Math.readLittleEndian!{u16}(bytes, ranks + i * 2)
            if name.count and functions + rank * 4_u64 + 4 <= bytes.count
            {
                // An address among the names stands for the function of another library.
                let address = Math.readLittleEndian!{u32}(bytes, functions + rank * 4_u64)
                let isOther = address >= first and address - first < size
                .offer(name, Offer{symbol: name, library: Path.fileName(file.name) orelse file.name, isCode: isOther or findAddress(bytes, table, count, address).flags & RunsCode != 0})
            }
        }
    }

    ////////////////////////////////////////////////////////////////////////////////////////////////
    // Choosing the objects

    mtd take(archives: [..] const NativeArchive) fail
    {
        for ref it in .program.imports where isFrom(archives, it.library) and not isMade(it.symbol)
        {
            if not .providers.contains(it.symbol) and not .offered.contains(it.symbol)
            {
                try refuse(Format.toString("the archive '%' does not define '%'", it.library, it.symbol))
            }

            try .need(it.symbol)
        }

        // What starts and ends the library of C, when the program has it.
        try .need("__scrt_initialize_crt")
        if .program.output == .Executable
        {
            try .need("_crt_atexit")
            try .need("exit")
        }

        while true
        {
            while not .waiting.isEmpty()
            {
                let index = .waiting.popBack()
                for i in .objects[index].symbols.count
                {
                    const SearchesLibraries = 2_u32

                    let it = .objects[index].symbols[i]
                    if it.kind == cast(u8, ClassOf.External) and it.section == 0 and it.value == 0 or it.kind == cast(u8, ClassOf.WeakExternal) and it.search == SearchesLibraries
                    {
                        try .need(it.name)
                    }
                }
            }

            // Only what the objects refer to makes the others needed.
            if .hasThreads()
            {
                try .need("_tls_used")
            }

            for i in .alternated.count where not .providers.contains(.alternated[i]) and not .offered.contains(.alternated[i])
            {
                try .need(.alternates[.alternated[i]])
            }

            if .waiting.isEmpty()
            {
                break
            }
        }
    }

    mtd need(name: string) fail
    {
        if .definitions.contains(name) or name == "atexit"
        {
            return
        }

        if let provider = .providers.tryFind(name)
        {
            try .takeObject(provider.value)
        }
        else if Utf8.startsWith(cast([..] const u8, name), SlotPrefix) and not .offered.contains(name[SlotPrefix.count until name.count])
        {
            try .need(name[SlotPrefix.count until name.count])
        }
    }

    mtd const hasThreads()->bool
    {
        for index in .order
        {
            for ref section in .objects[index].sections where section.size and baseOf(section.name) == ".tls"
            {
                return true
            }
        }

        return false
    }

    mtd takeObject(index: u32) fail
    {
        if .objects[index].isTaken
        {
            return
        }

        .objects[index].isTaken = true
        .waiting.add(index)
        .order.add(index)
        for i in .objects[index].sections.count
        {
            try .chooseSection(SectionPlace{index, cast(u32, i)})
        }

        let object = ref .objects[index]
        for ref it, i in object.symbols
        {
            let found = SymbolPlace{index, cast(u32, i)}
            if it.kind == cast(u8, ClassOf.WeakExternal)
            {
                if it.other != NoValue and not .weak.contains(it.name)
                {
                    .weak.add(it.name, found)
                }

                continue
            }

            if not isDefined(it) or .isLeft(found)
            {
                continue
            }

            let known = .definitions.tryFind(it.name)
            if not known
            {
                .definitions.add(it.name, found)
                continue
            }

            // The largest of the common ones holds them all, and any other one replaces them.
            let old = ref .objects[known.value.object].symbols[known.value.symbol]
            if .isLeft(known.value) or old.section == 0 and (it.section != 0 or it.value > old.value)
            {
                known.value = found
            }
            else if old.section != 0 and it.section != 0
            {
                try refuse(Format.toString("'%' and '%' both define '%'", .objects[known.value.object].name, object.name, it.name))
            }
        }

        var texts: Array!{string}
        for ref it in directivesOf(object)
        {
            if it.name == "include"
            {
                // The names are those of the object, whose bytes stay.
                texts.add(it.text)
            }
            else if it.name == "alternatename"
            {
                let equal = Utf8.indexOf(cast([..] const u8, it.text), '='_u8)
                if equal != Swag.U64.Max and not .alternates.contains(it.text[until equal])
                {
                    .alternated.add(it.text[until equal])
                    .alternates.add(it.text[until equal], it.text[equal + 1 until it.text.count])
                }
            }
        }

        for name in texts
        {
            try .need(name)
        }
    }

    // Decides between a section and the one that another object gave under the same name.
    mtd chooseSection(place: SectionPlace) fail
    {
        let object  = ref .objects[place.object]
        let section = ref object.sections[place.section]
        if section.selection == .None or section.selection == .Associative or section.leader == NoValue
        {
            return
        }

        let leader = ref object.symbols[section.leader]
        if leader.kind != cast(u8, ClassOf.External)
        {
            return
        }

        let known = .groups.tryFind(leader.name)
        if not known
        {
            .groups.add(leader.name, place)
            return
        }

        let other  = ref .objects[known.value.object]
        let old    = ref other.sections[known.value.section]
        var isSame = true
        switch section.selection
        {
        case .Single:
            isSame = false

        case .SameSize:
            isSame = section.size == old.size

        case .Same:
            isSame = section.size == old.size and
                     (section.offset == 0 or
                      old.offset == 0 or
                      Memory.compare(object.bytes.buffer + section.offset, other.bytes.buffer + old.offset, section.size) == 0)

        case .Largest where section.size > old.size:
            old.isLeft  = true
            known.value = place
            return

        default:
            break
        }

        if not isSame
        {
            try refuse(Format.toString("'%' and '%' define '%' in different ways", other.name, object.name, leader.name))
        }

        section.isLeft = true
    }

    mtd const isLeft(place: SymbolPlace)->bool
    {
        let section = .objects[place.object].symbols[place.symbol].section
        return section > 0 and .isSectionLeft(place.object, cast(u32, section) - 1)
    }

    mtd const isSectionLeft(object, section: u32)->bool
    {
        // A section can follow another one that follows a third one.
        let sections = ref .objects[object].sections
        var at       = section
        for sections.count
        {
            let it = ref sections[at]
            if it.isLeft or it.selection != .Associative
            {
                return it.isLeft
            }

            at = it.parent
        }

        return false
    }

    ////////////////////////////////////////////////////////////////////////////////////////////////
    // Placing

    mtd placeSections() fail
    {
        struct Listed
        {
            place: SectionPlace
            part:  Native.LinkedPart
            name:  string
            rank:  u32     // Keeps the order of the objects
        }

        var list: Array!{Listed}
        for index in .order
        {
            for ref section, i in .objects[index].sections where not isDropped(section) and
                                                                 baseOf(section.name) != ".pdata" and
                                                                 not .isSectionLeft(index, cast(u32, i))
            {
                let object = .objects[index].name
                let base   = baseOf(section.name)
                if section.align > PartAlign
                {
                    try refuse(Format.toString("the section '%' of '%' needs an alignment of % bytes", section.name, object, section.align))
                }

                if base == ".ctors" or base == ".dtors"
                {
                    try refuse(Format.toString("'%' has the constructors of MinGW: build it for `x86_64-pc-windows-msvc`", object))
                }

                // The variables of the threads are only copied from there, and nothing changes the lists of functions.
                let part = section.flags & RunsCode ? Native.LinkedPart.Text : section.flags & Writable and base != ".tls" and base != ".CRT" ? .Data : .Constants
                list.add(Listed{SectionPlace{index, cast(u32, i)}, part, section.name, cast(u32, list.count)})
            }
        }

        // The pieces of a section go together, in the order of what follows the `$` in their names.
        list.sort(func(a, b)
        {
            if a.part != b.part
            {
                return cast(u8, a.part) <=> cast(u8, b.part)
            }

            let order = Latin1.compare(cast([..] const u8, baseOf(a.name)), cast([..] const u8, baseOf(b.name)))
            if order != 0
            {
                return order
            }

            let inside = Latin1.compare(cast([..] const u8, a.name), cast([..] const u8, b.name))
            return inside != 0 ? inside : a.rank <=> b.rank
        })

        for ref it, i in list
        {
            let object  = ref .objects[it.place.object]
            let section = ref object.sections[it.place.section]
            section.part     = it.part
            section.place    = .out.room(it.part, Math.max(section.align, 1), section.size)
            section.isPlaced = true
            if section.offset and section.size
            {
                Memory.copy(.out.part(it.part).storage() + section.place, object.bytes.buffer + section.offset, section.size)
            }

            if baseOf(section.name) == ".tls"
            {
                extend(ref .threads, section)
                .threadAlign = Math.max(.threadAlign, section.align)
            }

            const Lists = [".CRT$XI", ".CRT$XC", ".CRT$XP", ".CRT$XT", ".CRT$XL"]
            for name, k in Lists where Utf8.startsWith(cast([..] const u8, section.name), name)
            {
                extend(ref .calls[k], section)

                // The system calls the functions of the threads until a zero.
                if k == ThreadCalls and (i + 1 == list.count or not Utf8.startsWith(cast([..] const u8, list[i + 1].name), name))
                {
                    discard .out.room(it.part, 8, 8)
                }
            }
        }
    }

    // Leaves the functions of the archives out of the imports. The others keep their order.
    mtd keepImports(archives: [..] const NativeArchive)
    {
        for ref it in .program.imports where not isFrom(archives, it.library)
        {
            let key = keyOf(it.library, it.symbol, NoValue)
            if not .imports.contains(key)
            {
                .imports.add(key, .importCount)
            }

            if not .known.contains(it.symbol)
            {
                .known.add(it.symbol, .importCount)
            }

            .importCount += 1
        }
    }

    ////////////////////////////////////////////////////////////////////////////////////////////////
    // Symbols

    // Returns the place of a symbol of an object.
    mtd placeOf(object: u32, symbol: u32)->Native.LinkedPlace fail
    {
        let it = .objects[object].symbols[symbol]
        if it.kind != cast(u8, ClassOf.External) and it.kind != cast(u8, ClassOf.WeakExternal)
        {
            return .placeInside(SymbolPlace{object, symbol})
        }

        return try .placeNamed(it.name, .objects[object].name)
    }

    mtd const placeInside(place: SymbolPlace)->Native.LinkedPlace
    {
        let object = ref .objects[place.object]
        let it     = ref object.symbols[place.symbol]
        if it.section == Absolute
        {
            return Native.LinkedPlace{.Nothing, .Data, 0, it.value}
        }

        if it.section <= 0
        {
            return {}
        }

        let section = ref object.sections[cast(u32, it.section) - 1]
        return section.isPlaced ? Native.LinkedPlace{.Part, section.part, 0, section.place + it.value} : {}
    }

    // Returns the place that a name stands for in the whole program.
    mtd placeNamed(name, user: string)->Native.LinkedPlace fail
    {
        const CommonAlign = 32_u64

        if let found = .definitions.tryFind(name)
        {
            let owner = .objects[found.value.object].symbols[found.value.symbol]
            if owner.section != 0
            {
                return .placeInside(found.value)
            }

            if not .commons.contains(name)
            {
                .commons.add(name, .out.room(.Data, owner.value >= CommonAlign ? CommonAlign : Math.roundUpToPowerOf2(owner.value), owner.value))
            }

            return Native.LinkedPlace{.Part, .Data, 0, .commons[name]}
        }

        if let weak = .weak.tryFind(name)
        {
            return try .placeOf(weak.value.object, .objects[weak.value.object].symbols[weak.value.symbol].other)
        }

        let isSlot = Utf8.startsWith(cast([..] const u8, name), SlotPrefix)
        let short  = isSlot ? name[SlotPrefix.count until name.count] : name
        if short != "atexit"
        {
            if let offered = .offered.tryFind(short)
            {
                let offer = .offers[offered.value]
                if not isSlot and not offer.isCode
                {
                    try refuse(Format.toString("'%' uses the variable '%' of '%' as if it were in the program: declare it with `__declspec(dllimport)`", user, name, offer.library))
                }

                return .placeOfImport(.importOf(offer), isSlot)
            }

            if let known = .known.tryFind(short)
            {
                return .placeOfImport(known.value, isSlot)
            }
        }

        if let other = .alternates.tryFind(name)
        {
            return try .placeNamed(other.value, user)
        }

        if isSlot
        {
            // The function is in the program after all.
            return .slotOf(try .placeNamed(short, user))
        }

        return try .placeMade(name, user)
    }

    // Returns the place of what a linker gives, and of the few functions that a compiler of C calls by itself.
    mtd placeMade(name, user: string)->Native.LinkedPlace fail
    {
        switch name
        {
        case "__ImageBase":
            return Native.LinkedPlace{.Image, .Data, 0, 0}

        case "_fltused":
            return {}

        case "atexit":
            if .atExit == NoValue
            {
                .atExit = .writeAtExit()
            }

            return Native.LinkedPlace{.Part, .Text, 0, .atExit}

        case "__chkstk":
            if .probe == NoValue
            {
                .probe = .writeProbe()
            }

            return Native.LinkedPlace{.Part, .Text, 0, .probe}

        case "_tls_index":
            return .placeOfThreadIndex()

        case "memcpy", "memmove", "memset", "memcmp", "__C_specific_handler":
            return .placeOfImport(.importOf(Offer{symbol: name, library: "ntdll.dll"}), false)

        default:

            // The tables of a protection that the program does not ask for are empty.
            if not Utf8.startsWith(cast([..] const u8, name), "__guard_")
            {
                try refuse(Format.toString("'%' needs '%', which no archive and no library defines", user, name))
            }

            return {}
        }
    }

    mtd placeOfThreadIndex()->Native.LinkedPlace
    {
        if .threadIndex == NoValue
        {
            .threadIndex = .out.room(.Data, 4, 4)
        }

        return Native.LinkedPlace{.Part, .Data, 0, .threadIndex}
    }

    // Returns the number of an import, which the program can have already.
    mtd importOf(offer: Offer)->u32
    {
        let key = keyOf(offer.library, offer.symbol, offer.ordinal)
        if let found = .imports.tryFind(key)
        {
            return found.value
        }

        // The case has no meaning in the name of a library, nor the extension.
        var library = offer.library
        let stem    = stemOf(library)
        var isKnown: bool
        for other in .program.libraries where stemOf(other) == stem
        {
            library = other
            isKnown = true
            break
        }

        if not isKnown
        {
            .program.libraries.add(library)
        }

        // `resolveProgram` puts it at its place.
        let index = .importCount
        .importCount += 1
        .imports.add(key, index)
        .program.added.add(Native.Import{offer.symbol, library, offer.ordinal})
        return index
    }

    // Returns the slot of an import, or a jump to its function.
    mtd placeOfImport(index: u32, isSlot: bool)->Native.LinkedPlace
    {
        if isSlot
        {
            return Native.LinkedPlace{.Slot, .Data, index, 0}
        }

        if not .stubs.contains(index)
        {
            let stub = .out.room(.Text, 16, 0)
            .code([0xFF, 0x25], Native.LinkedPlace{.Slot, .Data, index, 0})
            .stubs.add(index, stub)
        }

        return Native.LinkedPlace{.Part, .Text, 0, .stubs[index]}
    }

    // Returns a slot with an address.
    mtd slotOf(place: Native.LinkedPlace)->Native.LinkedPlace
    {
        // An absolute number has a slot too: its key is after every place.
        let key = (place.target == .Part ? cast(u64, place.part) : 0xF0_u64 + cast(u64, place.target)) << 56 | place.offset
        if not .slots.contains(key)
        {
            let slot = .out.room(.Data, 8, 8)
            .slots.add(key, slot)
            .out.add(.Data, .Address, slot, place)
        }

        return Native.LinkedPlace{.Part, .Data, 0, .slots[key]}
    }

    ////////////////////////////////////////////////////////////////////////////////////////////////
    // Fields

    mtd writeFields() fail
    {
        for index in .order
        {
            for i in .objects[index].sections.count
            {
                let section = .objects[index].sections[i]
                if section.isPlaced
                {
                    try .writeFields(index, ref section)
                }
                else if baseOf(section.name) == ".pdata" and not .isSectionLeft(index, cast(u32, i))
                {
                    try .readFrames(index, ref section)
                }
            }
        }
    }

    mtd writeFields(object: u32, section: *const InputSection) fail
    {
        let bytes = .objects[object].bytes
        let name  = .objects[object].name
        for i in section.count
        {
            let at     = section.relocation + i * RelocationSize
            let offset = cast(u64, Math.readLittleEndian!{u32}(bytes, at))
            let symbol = Math.readLittleEndian!{u32}(bytes, at + 4)
            let type   = Math.readLittleEndian!{u16}(bytes, at + 8)
            if type == 0
            {
                continue
            }

            if symbol >= .objects[object].symbols.count or offset + (type == 1 ? 8 : type == 10 ? 2 : 4) > section.size
            {
                try refuse(Format.toString("'%' has a wrong list of addresses", name))
            }

            // Where the field is stays the same while the parts grow, but not the bytes.
            let place = try .placeOf(object, symbol)
            let field = section.place + cast(u32, offset)
            let part  = section.part
            let value = .out.part(part).storage() + field
            switch type
            {
            case 1:
                .out.add(part, .Address, field, place, Math.readLittleEndian!{s64}(value))

            case 3:
                .out.add(part, .Image4, field, place, Math.readLittleEndian!{s32}(value))

            case 4, 5, 6, 7, 8, 9:

                // The distance starts after the instruction, which can end with a value.
                if place.target == .Nothing
                {
                    try refuse(Format.toString("'%' needs the distance of '%', which has no place in the program", name, .objects[object].symbols[symbol].name))
                }

                .out.add(part, .Distance, field, place, cast(s64, Math.readLittleEndian!{s32}(value)) - type)

            case 10:
                .out.add(part, .SectionIndex, field, place)

            case 11:
                if place.target != .Part
                {
                    try refuse(Format.toString("'%' has the place in a section of something that is not in the program", name))
                }

                let isThread = place.part == .Constants and
                               .threads.isSet and
                               place.offset >= .threads.start and
                               place.offset < .threads.end
                Math.writeLittleEndian(value, cast(u32, place.offset - (isThread ? .threads.start : 0)) + Math.readLittleEndian!{u32}(value))

            case 2:
                try refuse(Format.toString("'%' only works in the first gigabytes of the memory: build it without 32-bit addresses", name))

            default:
                try refuse(Format.toString("'%' has an address of kind %, which this compiler cannot link", name, type))
            }
        }
    }

    // Reads the list of the functions of an object that have a frame.
    mtd readFrames(object: u32, section: *const InputSection) fail
    {
        const EntrySize = 12_u64

        let bytes = .objects[object].bytes
        var fields: Array!{struct { place: Native.LinkedPlace, addend: s64 }}
        fields.resize(section.size / 4)
        for i in section.count
        {
            let at     = section.relocation + i * RelocationSize
            let offset = cast(u64, Math.readLittleEndian!{u32}(bytes, at))
            let symbol = Math.readLittleEndian!{u32}(bytes, at + 4)
            let type   = Math.readLittleEndian!{u16}(bytes, at + 8)
            if type != 3 or
               offset + 4 > section.size or
               offset & 3 or
               symbol >= .objects[object].symbols.count
            {
                try refuse(Format.toString("'%' has a wrong list of frames", .objects[object].name))
            }

            fields[offset / 4].place  = try .placeOf(object, symbol)
            fields[offset / 4].addend = Math.readLittleEndian!{s32}(bytes, section.offset + offset)
        }

        for i in section.size / EntrySize
        {
            let first = ref fields[i * 3]
            let last  = ref fields[i * 3 + 1]
            if first.place.target != .Part or first.place.part != .Text
            {
                continue
            }

            var info = fields[i * 3 + 2].place
            info.offset += cast(u64, fields[i * 3 + 2].addend)
            let start = cast(s64, first.place.offset) + first.addend
            .frames.add(FunctionFrame{cast(u32, start), cast(u32, cast(s64, last.place.offset) + last.addend), info})
        }
    }

    // Writes the list of the frames in the order of the functions.
    mtd writeFrames()
    {
        .frames.sort(func(a, b) => a.start <=> b.start)
        for ref it in .frames
        {
            let at = .out.room(.Frames, 4, 12)
            .out.add(.Frames, .Image4, at, Native.LinkedPlace{.Part, .Text, 0, it.start})
            .out.add(.Frames, .Image4, at + 4, Native.LinkedPlace{.Part, .Text, 0, it.end})
            .out.add(.Frames, .Image4, at + 8, it.info)
        }
    }

    // Describes the variables that each thread has a copy of.
    mtd writeThreads() fail
    {
        const DirectorySize = 40_u64

        if not .threads.isSet
        {
            return
        }

        if let found = .definitions.tryFind("_tls_used")
        {
            let place = .placeInside(found.value)
            if place.target != .Part or place.part != .Constants
            {
                try refuse(String.from("the description of the variables of the threads is not a constant"))
            }

            .out.threads = cast(u32, place.offset)
            return
        }

        let at = .out.room(.Constants, 8, DirectorySize)
        .out.threads = at
        .out.add(.Constants, .Address, at, Native.LinkedPlace{.Part, .Constants, 0, .threads.start})
        .out.add(.Constants, .Address, at + 8, Native.LinkedPlace{.Part, .Constants, 0, .threads.end})
        .out.add(.Constants, .Address, at + 16, try .placeNamed("_tls_index", "the program"))
        if .calls[ThreadCalls].isSet
        {
            .out.add(.Constants, .Address, at + 24, Native.LinkedPlace{.Part, .Constants, 0, .calls[ThreadCalls].start})
        }

        Math.writeLittleEndian(.out.part(.Constants).storage() + at + 36, cast(u32, Math.log2(.threadAlign) + 1) << 20)
    }

    ////////////////////////////////////////////////////////////////////////////////////////////////
    // Functions

    // Adds instructions, the last one of which ends with the distance of a place.
    mtd code(bytes: [..] const u8, place: Native.LinkedPlace)
    {
        let text = .out.part(.Text)
        text.add(bytes)
        text.addLittleEndian(0_u32)
        .out.add(.Text, .Distance, cast(u32, text.count - 4), place, -4)
    }

    mtd call(place: Native.LinkedPlace)
    {
        if place.target == .Slot
        {
            .code([0xFF, 0x15], place)     // call [slot]
        }
        else
        {
            .code([0xE8], place)     // call function
        }
    }

    // Starts a function, which has 32 bytes for the ones it calls and can use `rbx`.
    mtd beginFunction()->u32
    {
        let start = .out.room(.Text, 16, 0)
        .out.part(.Text).add([0x53_u8, 0x48, 0x83, 0xEC, 0x20])     // push rbx, sub rsp, 32
        return start
    }

    mtd endFunction(start: u32)
    {
        let text = .out.part(.Text)
        text.add([0x48_u8, 0x83, 0xC4, 0x20, 0x5B, 0xC3])     // add rsp, 32, pop rbx, ret
        if .info == NoValue
        {
            // Version, size of the prologue, two instructions and no other register.
            .info = .out.room(.Constants, 4, 8)
            let info: [8] u8 = [1, 5, 2, 0, 5, 0x32, 1, 0x30]
            Memory.copy(.out.part(.Constants).storage() + .info, ref info[0], 8)
        }

        .frames.add(FunctionFrame{start, cast(u32, text.count), Native.LinkedPlace{.Part, .Constants, 0, .info}})
    }

    // Returns the place of the list of the functions to run at the end.
    mtd placeOfEnds()->Native.LinkedPlace
    {
        if .ends == NoValue
        {
            .ends = .out.room(.Data, 8, 8)
        }

        return Native.LinkedPlace{.Part, .Data, 0, .ends}
    }

    mtd kernel(name: string)->Native.LinkedPlace
    {
        return .placeOfImport(.importOf(Offer{symbol: name, library: "kernel32.dll"}), true)
    }

    // Writes `atexit`, which any thread can call, and which needs no library of C.
    //
    // A record holds the one before and the function to call.
    mtd writeAtExit()->u32
    {
        let heap     = .kernel("GetProcessHeap")
        let allocate = .kernel("HeapAlloc")
        let ends     = .placeOfEnds()
        let text     = .out.part(.Text)
        let start    = .beginFunction()
        text.add([0x48_u8, 0x89, 0xCB])     // mov rbx, rcx
        .call(heap)
        text.add([0x48_u8, 0x89, 0xC1, 0x31, 0xD2, 0x41, 0xB8, 16, 0, 0, 0])     // mov rcx, rax, xor edx, edx, mov r8d, 16
        .call(allocate)
        text.add([0x48_u8, 0x89, 0xC2])               // mov rdx, rax
        text.add([0xB8_u8, 1, 0, 0, 0])               // mov eax, 1
        text.add([0x48_u8, 0x85, 0xD2, 0x74, 26])     // test rdx, rdx, jz end
        text.add([0x48_u8, 0x89, 0x5A, 0x08])         // mov [rdx + 8], rbx
        .code([0x48, 0x8D, 0x0D], ends)               // lea rcx, [ends]
        text.add([0x48_u8, 0x8B, 0x01])               // mov rax, [rcx]
        text.add([0x48_u8, 0x89, 0x02])               // again: mov [rdx], rax
        text.add([0xF0_u8, 0x48, 0x0F, 0xB1, 0x11, 0x75, 0xF6])     // lock cmpxchg [rcx], rdx, jne again
        text.add([0x31_u8, 0xC0])                     // xor eax, eax
        .endFunction(start)
        return start
    }

    // Writes the function that touches each page of a large frame, whose size is in `rax`. It changes no register.
    mtd writeProbe()->u32
    {
        let start = .out.room(.Text, 16, 0)
        .out.part(.Text).add([
            0x51_u8, 0x50,                                // push rcx, push rax
            0x48, 0x3D, 0x00, 0x10, 0x00, 0x00,           // cmp rax, 4096
            0x48, 0x8D, 0x4C, 0x24, 0x18,                 // lea rcx, [rsp + 24]
            0x72, 0x18,                                   // jb last
            0x48, 0x81, 0xE9, 0x00, 0x10, 0x00, 0x00,     // next: sub rcx, 4096
            0x48, 0x85, 0x09,                             // test [rcx], rcx
            0x48, 0x2D, 0x00, 0x10, 0x00, 0x00,           // sub rax, 4096
            0x48, 0x3D, 0x00, 0x10, 0x00, 0x00,           // cmp rax, 4096
            0x77, 0xE8,                                   // ja next
            0x48, 0x29, 0xC1,                             // last: sub rcx, rax
            0x48, 0x85, 0x09,                             // test [rcx], rcx
            0x58, 0x59, 0xC3])                            // pop rax, pop rcx, ret
        let end  = cast(u32, .out.part(.Text).count)
        let info = .out.room(.Constants, 4, 8)
        let bytes: [8] u8 = [1, 2, 2, 0, 2, 0x00, 1, 0x10]
        Memory.copy(.out.part(.Constants).storage() + info, ref bytes[0], 8)
        .frames.add(FunctionFrame{start, end, Native.LinkedPlace{.Part, .Constants, 0, info}})
        return start
    }

    // Writes the functions that the program calls when it starts and when it ends.
    mtd writeFunctions() fail
    {
        let isLibrary = .program.output == .SharedLibrary
        let finish    = .kernel("ExitProcess")
        let ends      = .placeOfEnds()
        let text      = .out.part(.Text)

        // The last function that was added runs first, and can add others.
        .stop = .beginFunction()
        .code([0x48, 0x8B, 0x1D], ends)                 // next: mov rbx, [ends]
        text.add([0x48_u8, 0x85, 0xDB, 0x74, 15])       // test rbx, rbx, jz end
        text.add([0x48_u8, 0x8B, 0x03])                 // mov rax, [rbx]
        .code([0x48, 0x89, 0x05], ends)                 // mov [ends], rax
        text.add([0xFF_u8, 0x53, 0x08, 0xEB, 0xE5])     // call [rbx + 8], jmp next
        if isLibrary or not .definitions.contains("exit")
        {
            // The `exit` of a library of C runs them itself.
            .callAll(LastCalls)
            .callAll(FinalCalls)
        }

        .endFunction(.stop)

        let stop = Native.LinkedPlace{.Part, .Text, 0, .stop}
        .start = .beginFunction()
        if .definitions.contains("__scrt_initialize_crt")
        {
            text.add([0xB9_u8, cast(u8, isLibrary ? 0 : 1), 0, 0, 0])     // mov ecx, kind of file
            .call(try .placeCalled("__scrt_initialize_crt"))
        }

        // The code in C can end the process too.
        let isRegistered = not isLibrary and .hasRuntime("_crt_atexit") and .hasRuntime("exit")
        if isRegistered
        {
            .code([0x48, 0x8D, 0x0D], stop)     // lea rcx, [stop]
            .call(try .placeCalled("_crt_atexit"))
        }

        .callAll(EarlyCalls, finish)
        .callAll(FirstCalls)
        .endFunction(.start)
        if isLibrary
        {
            return
        }

        // The library of C writes what is left in its streams, when the program has one.
        let last = .hasRuntime("exit") ? try .placeCalled("exit") : finish
        .leave = .beginFunction()
        text.add([0x89_u8, 0xCB])     // mov ebx, ecx
        if not isRegistered
        {
            .call(stop)
        }

        text.add([0x89_u8, 0xD9])     // mov ecx, ebx
        .call(last)
        .endFunction(.leave)
    }

    // Returns whether the program uses a library of C that has a function.
    mtd const hasRuntime(name: string)->bool
    {
        if .definitions.contains(name)
        {
            return true
        }

        for library in .program.libraries where isRuntime(library)
        {
            return .offered.contains(name)
        }

        return false
    }

    // Returns where to call a function, or the slot of its import.
    mtd placeCalled(name: string)->Native.LinkedPlace fail
    {
        if not .definitions.contains(name)
        {
            if let offered = .offered.tryFind(name)
            {
                return .placeOfImport(.importOf(.offers[offered.value]), true)
            }
        }

        return try .placeNamed(name, "the program")
    }

    // Calls the functions of a list. One that returns something else than zero ends the process when `finish` is somewhere.
    mtd callAll(which: u64, finish: Native.LinkedPlace = {})
    {
        let range = .calls[which]
        if not range.isSet
        {
            return
        }

        let text = .out.part(.Text)
        .code([0x48, 0x8D, 0x1D], Native.LinkedPlace{.Part, .Constants, 0, range.start})         // lea rbx, [start]
        .code([0x48, 0x8D, 0x05], Native.LinkedPlace{.Part, .Constants, 0, range.end})           // next: lea rax, [end]
        text.add([0x48_u8, 0x39, 0xC3, 0x73, cast(u8, finish.target == .Nothing ? 16 : 29)])     // cmp rbx, rax, jae end
        text.add([0x48_u8, 0x8B, 0x03, 0x48, 0x83, 0xC3, 0x08])                                  // mov rax, [rbx], add rbx, 8
        text.add([0x48_u8, 0x85, 0xC0, 0x74, 0xE8, 0xFF, 0xD0])                                  // test rax, rax, jz next, call rax
        if finish.target != .Nothing
        {
            text.add([0x85_u8, 0xC0, 0x74, 0xE2, 0xB9, 0xFF, 0, 0, 0])     // test eax, eax, jz next, mov ecx, 255
            .call(finish)
        }
        else
        {
            text.add([0xEB_u8, 0xE4])     // jmp next
        }
    }

    ////////////////////////////////////////////////////////////////////////////////////////////////
    // Program

    // Makes the code of the program refer to the functions of the archives.
    mtd resolveProgram(archives: [..] const NativeArchive) fail
    {
        var kept:  Array!{Native.Import}
        var moved: Array!{u32}
        var slots: Array!{u32}
        for ref it in .program.imports
        {
            moved.add(cast(u32, kept.count))
            slots.add(NoValue)
            if not isFrom(archives, it.library)
            {
                kept.add(it)
                continue
            }

            let last = slots.count - 1
            if isMade(it.symbol)
            {
                let place = it.symbol == Native.LinkedStart ? .start : it.symbol == Native.LinkedExit ? .leave : .stop
                slots[last] = cast(u32, .slotOf(Native.LinkedPlace{.Part, .Text, 0, place}).offset)
                continue
            }

            let place = try .placeCalled(it.symbol)
            if place.target == .Slot
            {
                moved[last] = place.index
            }
            else
            {
                slots[last] = cast(u32, .slotOf(place).offset)
            }
        }

        for ref it in .program.code.relocations where it.kind == .Import
        {
            let old = it.target
            if slots[old] != NoValue
            {
                it.kind   = .Linked
                it.target = slots[old]
            }
            else
            {
                it.target = moved[old]
            }
        }

        kept.add(.program.added.toSlice())
        .program.imports = #move kept
        .program.linked  = .out
    }
}

private const PartAlign = 4096_u64     // Each part starts on a page

private const HasComdat    = 0x0000_1000_u32
private const IsZeros      = 0x0000_0080_u32
private const LotsOfPlaces = 0x0100_0000_u32
private const RunsCode     = 0x2000_0000_u32
private const Writable     = 0x8000_0000_u32

// Returns whether a symbol is one that other objects can use and that this one has.
private func isDefined(symbol: *const InputSymbol)->bool
{
    return symbol.kind == cast(u8, ClassOf.External) and (symbol.section != 0 or symbol.value != 0)
}

// Returns whether the writer of the program makes a function itself.
private func isMade(name: string)->bool => name == Native.LinkedStart or name == Native.LinkedStop or name == Native.LinkedExit

private func isFrom(archives: [..] const NativeArchive, library: string)->bool
{
    for ref it in archives where it.name == library
    {
        return true
    }

    return false
}

private func isImage(bytes: [..] const u8)->bool => bytes.count > 64 and bytes[0] == 'M' and bytes[1] == 'Z'

private func isShortImport(bytes: [..] const u8)->bool
{
    return bytes.count > HeaderSize and
           Math.readLittleEndian!{u32}(bytes, 0) == 0xFFFF_0000 and
           Math.readLittleEndian!{u16}(bytes, 4) == 0
}

// Returns whether a section only speaks to the tools.
private func isDropped(section: *const InputSection)->bool
{
    const IsNote        = 0x0000_0200_u32
    const IsRemoved     = 0x0000_0800_u32
    const IsDiscardable = 0x0200_0000_u32
    const Names         = [".drectve", ".debug", ".llvm_addrsig", ".gfids", ".giats", ".gljmp", ".gehcont", ".voltbl", ".sxdata"]

    let base = baseOf(section.name)
    for name in Names where base == name
    {
        return true
    }

    return section.flags & (IsNote | IsRemoved | IsDiscardable) != 0
}

// Returns the name of the section that a piece belongs to.
private func baseOf(name: string)->string
{
    let mark = Utf8.indexOf(cast([..] const u8, name), '$'_u8)
    return mark == Swag.U64.Max ? name : name[until mark]
}

private func extend(range: *ByteRange, section: *const InputSection)
{
    range.start = range.isSet ? Math.min(range.start, section.place) : section.place
    range.end   = Math.max(range.end, section.place + cast(u32, section.size))
    range.isSet = true
}

// Returns whether a library is the one of the C language, which has `exit`.
private func isRuntime(library: string)->bool
{
    for start in ["ucrtbase", "api-ms-win-crt-", "msvcrt"] where Utf8.startsWith(cast([..] const u8, library), start, .Latin1NoCase)
    {
        return true
    }

    return false
}

// Tells where a byte of a loaded file comes from, and what its section allows.
private struct FilePlace
{
    offset: u32
    flags:  u32
}

// Finds an address of a file in its `count` sections, which `table` lists, or returns nothing.
private func findAddress(bytes: [..] const u8, table, count: u64, address: u32)->FilePlace
{
    for i in count
    {
        let at = table + i * SectionEntrySize
        if at + SectionEntrySize > bytes.count
        {
            break
        }

        let first = Math.readLittleEndian!{u32}(bytes, at + 12)
        let size  = Math.readLittleEndian!{u32}(bytes, at + 16)
        if address >= first and address - first < size
        {
            return FilePlace{Math.readLittleEndian!{u32}(bytes, at + 20) + (address - first), Math.readLittleEndian!{u32}(bytes, at + 36)}
        }
    }

    return {}
}

private func stemOf(library: string)->String
{
    let name = String.toLower(library)
    return Utf8.endsWith(cast([..] const u8, name), ".dll") ? String.from(name.toString()[until name.length - 4]) : name
}

private func keyOf(library, symbol: string, ordinal: u32)->String
{
    return ordinal == NoValue ? String.join(stemOf(library).toString(), "|", symbol) : Format.toString("%|#%", stemOf(library), ordinal)
}

// Returns the text at a place, which a zero ends.
private func textAt(bytes: [..] const u8, offset: u64)->string
{
    if offset >= bytes.count
    {
        return ""
    }

    let rest = bytes[offset until bytes.count]
    let end  = Utf8.indexOf(rest, 0_u8)
    return cast(string, rest[until end == Swag.U64.Max ? rest.count : end])
}

// Returns the imports of an object that this compiler wrote.
private func importsOf(object: *const InputObject)->Array!{Offer}
{
    var result: #returntype
    for ref section in object.sections where section.name == ImportNotes and section.offset
    {
        let bytes = object.bytes[section.offset until section.offset + section.size]
        var at    = 0_u64
        while at < bytes.count
        {
            let symbol  = textAt(bytes, at)
            let library = textAt(bytes, at + symbol.count + 1)
            at += symbol.count + library.count + 2
            if symbol.count and library.count
            {
                result.add(Offer{symbol: symbol, library: library, isCode: true})
            }
        }
    }

    return result
}

// Holds an option for the linker that an object gives.
private struct Directive
{
    name:  String     // In lowercase, without its first character
    value: String
    text:  string = ""     // The value where it is, with its quotes
}

private func directivesOf(object: *const InputObject)->Array!{Directive}
{
    var result: #returntype
    for ref section in object.sections where section.name == ".drectve" and section.offset
    {
        let bytes = object.bytes[section.offset until section.offset + section.size]
        var at    = 0_u64
        while at < bytes.count
        {
            if bytes[at] <= ' ' or bytes[at] >= 0x80
            {
                at += 1
                continue
            }

            let start    = at
            var isQuoted = false
            while at < bytes.count and bytes[at] != 0 and (isQuoted or bytes[at] > ' ')
            {
                isQuoted = isQuoted != (bytes[at] == '"')
                at       += 1
            }

            let word  = cast(string, bytes[start until at])
            let colon = Utf8.indexOf(cast([..] const u8, word), ':'_u8)
            if colon == Swag.U64.Max or colon == 0 or word[0] != '/' and word[0] != '-'
            {
                continue
            }

            let text  = word[colon + 1 until word.count]
            var value = String.from(text)
            value.replace("\"", "")
            result.add(Directive{String.toLower(word[1 until colon]), value, text})
        }
    }

    return result
}

private func readObject(file: *const NativeArchive)->InputObject fail
{
    const MachineX64 = 0x8664_u16

    // The class of the objects with more than 65279 sections.
    const LargeClass: [16] u8 = [0xC7, 0xA1, 0xBA, 0xD1, 0xEE, 0xBA, 0xA9, 0x4B, 0xAF, 0x20, 0xFA, 0xF6, 0x6A, 0xA4, 0xDC, 0xB8]
    const LargeHeader         = 56_u64

    let bytes = file.bytes
    if bytes.count < HeaderSize
    {
        try refuse(Format.toString("'%' is not an object for Windows on x86-64", file.name))
    }

    let isOther = Math.readLittleEndian!{u32}(bytes, 0) == 0xFFFF_0000
    let isLarge = isOther and
                  bytes.count >= LargeHeader and
                  Memory.compare(bytes.buffer + 12, ref LargeClass[0], 16) == 0
    if isOther and not isLarge
    {
        try refuse(Format.toString("'%' holds the code of its compiler and no instructions: build it without link-time optimization", file.name))
    }

    if Math.readLittleEndian!{u16}(bytes, isLarge ? 6 : 0) != MachineX64
    {
        try refuse(Format.toString("'%' is not an object for Windows on x86-64", file.name))
    }

    var object      = InputObject{name: file.name, bytes: bytes}
    let count       = isLarge ? cast(u64, Math.readLittleEndian!{u32}(bytes, 44)) : cast(u64, Math.readLittleEndian!{u16}(bytes, 2))
    let symbols     = cast(u64, Math.readLittleEndian!{u32}(bytes, isLarge ? 48 : 8))
    let symbolCount = cast(u64, Math.readLittleEndian!{u32}(bytes, isLarge ? 52 : 12))
    let table       = isLarge ? LargeHeader : HeaderSize + Math.readLittleEndian!{u16}(bytes, 16)
    let symbolSize  = isLarge ? 20_u64 : 18
    object.names = symbols + symbolCount * symbolSize
    if table + count * SectionEntrySize > bytes.count or object.names > bytes.count
    {
        try refuse(Format.toString("'%' ends before its sections or its symbols", file.name))
    }

    try readSections(ref object, table, count)
    try readSymbols(ref object, symbols, symbolCount, symbolSize)
    return object
}

private func readSections(object: *InputObject, table, count: u64) fail
{
    const DefaultAlign = 16_u64

    let bytes = object.bytes
    object.sections.reserve(count)
    for i in count
    {
        let at    = table + i * SectionEntrySize
        let flags = Math.readLittleEndian!{u32}(bytes, at + 36)
        let align = flags >> 20 & 15
        var it    = InputSection{
            name: textAt(bytes[at until at + 8], 0),
            flags: flags,
            size: Math.readLittleEndian!{u32}(bytes, at + 16),
            offset: flags & IsZeros ? 0_u32 : Math.readLittleEndian!{u32}(bytes, at + 20),
            relocation: Math.readLittleEndian!{u32}(bytes, at + 24),
            count: Math.readLittleEndian!{u16}(bytes, at + 32),
            align: align ? 1_u64 << (align - 1) : DefaultAlign}
        if it.name.count > 1 and it.name[0] == '/'
        {
            var place = 0_u64
            for digit in cast([..] const u8, it.name) where digit >= '0' and digit <= '9'
            {
                place = place * 10 + (digit - '0')
            }

            it.name = textAt(bytes, object.names + place)
        }

        if flags & LotsOfPlaces and
           it.count == 0xFFFF and
           it.relocation + RelocationSize <= bytes.count
        {
            // The first one holds their number, and counts too.
            it.count      = Math.readLittleEndian!{u32}(bytes, it.relocation) - 1
            it.relocation += RelocationSize
        }

        if it.offset + (it.offset ? it.size : 0) > bytes.count or it.relocation + it.count * RelocationSize > bytes.count
        {
            try refuse(Format.toString("'%' ends inside a section", object.name))
        }

        object.sections.add(it)
    }
}

private func readSymbols(object: *InputObject, start, count, size: u64) fail
{
    let bytes   = object.bytes
    let isLarge = size == 20
    object.symbols.resize(count)
    var i = 0_u64
    while i < count
    {
        let at     = start + i * size
        let it     = ref object.symbols[i]
        let extra  = bytes[at + size - 1]
        let isLong = Math.readLittleEndian!{u32}(bytes, at) == 0
        it.name    = isLong ? textAt(bytes, object.names + Math.readLittleEndian!{u32}(bytes, at + 4)) : textAt(bytes[at until at + 8], 0)
        it.value   = Math.readLittleEndian!{u32}(bytes, at + 8)
        it.section = Math.readLittleEndian!{s32}(bytes, at + 12)
        if not isLarge
        {
            // Only the last two numbers are negative.
            let number = Math.readLittleEndian!{u16}(bytes, at + 12)
            it.section = number >= 0xFFFE ? cast(s32, number) - 0x1_0000 : number
        }

        it.kind = bytes[at + size - 2]
        if it.section > 0 and cast(u64, it.section) > object.sections.count or i + extra >= count
        {
            try refuse(Format.toString("'%' has a symbol in a section that it does not have", object.name))
        }

        let next = at + size
        if it.kind == cast(u8, ClassOf.WeakExternal) and it.section == 0 and extra
        {
            it.other  = Math.readLittleEndian!{u32}(bytes, next)
            it.search = Math.readLittleEndian!{u32}(bytes, next + 4)
            if it.other >= count
            {
                try refuse(Format.toString("'%' has a weak symbol without another one", object.name))
            }
        }
        else if it.section > 0
        {
            let section = ref object.sections[cast(u32, it.section) - 1]
            if section.flags & HasComdat and
               section.selection == .None and
               it.kind == cast(u8, ClassOf.Static) and
               it.value == 0 and
               extra
            {
                const Selections: [8] Selection = [.None, .Single, .Any, .SameSize, .Same, .Associative, .Largest, .Newest]

                let selection = bytes[next + 14]
                if selection == 0 or selection >= Selections.count
                {
                    try refuse(Format.toString("'%' has a shared section of an unknown kind", object.name))
                }

                section.selection = Selections[selection]
                section.parent    = Math.readLittleEndian!{u16}(bytes, next + 12) | (isLarge ? cast(u32, Math.readLittleEndian!{u16}(bytes, next + 16)) << 16 : 0)
                if section.selection == .Associative
                {
                    if section.parent == 0 or section.parent > object.sections.count
                    {
                        try refuse(Format.toString("'%' has a section that follows none", object.name))
                    }

                    section.parent -= 1
                }
            }
            else if section.selection != .None and section.leader == NoValue
            {
                section.leader = cast(u32, i)
            }
        }

        i += 1 + extra
    }
}
