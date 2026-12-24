#global internal
#global namespace Elf

using Core

private enum InputType: u32
{
    Program     = 1
    Symbols     = 2
    Rela        = 4
    Zeros       = 8
    Constructor = 14     // Addresses of functions to run at the start
    Destructor  = 15     // Addresses of functions to run at the end
    Group       = 17     // Sections that only one object gives
    Unwind      = 0x7000_0001
}

private const Undefined = 0_u16
private const Absolute  = 0xFFF1_u16
private const Common    = 0xFFF2_u16

private struct InputSection
{
    name:     string = ""
    type:     u32
    flags:    u64
    offset:   u64
    size:     u64
    link:     u32
    info:     u32
    align:    u64
    isPlaced: bool                  // It is in a part of the program
    isLeft:   bool                  // Another object gave the same one already
    part:     Native.LinkedPart
    place:    u32
}

private struct InputSymbol
{
    name:    string
    kind:    u8
    binding: u8
    section: u16
    value:   u64
    size:    u64
}

private struct InputObject
{
    name:     string        = ""
    bytes:    [..] const u8 = []
    sections: Array!{InputSection}
    symbols:  Array!{InputSymbol}
    isTaken:  bool
}

private struct Definition
{
    object: u32
    symbol: u32
    rank:   u8      // A common one, a weak one, then a normal one
}

// Describes a symbol of a shared library.
private struct LibrarySymbol
{
    library: u32
    size:    u64
    isData:  bool
}

private struct Linker
{
    program:     *Native.Program
    out:         *Native.Linked
    libraries:   [..] const NativeArchive
    objects:     Array!{InputObject}
    providers:   HashTable!{string, u32}              // Object that defines each symbol of the archives
    definitions: HashTable!{string, Definition}
    groups:      HashTable!{string, bool}
    offered:     HashTable!{string, LibrarySymbol}
    imports:     HashTable!{string, u32}
    commons:     HashTable!{string, u32}              // Place of each one in the data
    slots:       HashTable!{u64, u32}                 // Slot with the address of a byte of a part
    stubs:       HashTable!{u32, u32}                 // Jump to each import
    copies:      HashTable!{u32, u32}                 // Copy of the variable of each import
    waiting:     Array!{u32}                          // Taken objects whose symbols are not looked for yet
    order:       Array!{u32}                          // Taken objects
    frames:      HashTable!{u32, u32}                 // Function that each field of the frames refers to
    start:       u32                                  // Function that runs the constructors
    stop:        u32                                  // Function that runs the destructors of a library that is unloaded
    handle:      u32                                  // Bytes that name the program for the functions that run at its end
}

private const BindGlobal = 1_u8
private const BindWeak   = 2_u8

private const KindData    = 1_u8
private const KindSection = 3_u8
private const KindThread  = 6_u8
private const KindChoice  = 10_u8     // A function that returns the function to call

private func refuse(message: String) fail
{
    fail Errors.BadParameterError{Errors.mkString(message.toString())}
}

// Takes from the archives the objects that the program needs, and resolves their symbols.
//
// An import of the program whose library is one of the archives then refers to a slot of the linked data. What the
// objects need from the shared libraries becomes an import.
func linkObjects(program: *Native.Program, archives, libraries: [..] const NativeArchive, out: *Native.Linked) fail
{
    var linker = Linker{program: program, out: out, libraries: libraries}
    for ref archive in archives
    {
        for ref member in try Native.membersOf(archive)
        {
            try linker.read(member)
        }
    }

    for i in libraries.count
    {
        try linker.readLibrary(cast(u32, i))
    }

    try linker.take(archives)
    try linker.placeSections()
    linker.keepImports(archives)
    try linker.writeFields()
    try linker.writeStart()
    linker.resolveProgram(archives)
}

// Returns the name that the programs linked with a shared library look for, `file` when it states none, or nothing when
// it is not a library.
func nameOfLibrary(bytes: [..] const u8, file: string)->String
{
    const NameTag = 14_u64

    if bytes.count < HeaderSize or cast(string, bytes[until 4]) != "\x7FELF"
    {
        // `libm.so` can be a text for the linker of C.
        return {}
    }

    var object = InputObject{name: file, bytes: bytes}
    catch readSections(ref object)
    {
        return {}
    }

    for ref section in object.sections where section.type == cast(u32, SectionType.Dynamic) and section.link < object.sections.count
    {
        for i in section.size / DynamicSize
        {
            let at = section.offset + i * DynamicSize
            if Math.readLittleEndian!{u64}(bytes, at) == NameTag
            {
                return String.from(textAt(ref object, ref object.sections[section.link], cast(u32, Math.readLittleEndian!{u64}(bytes, at + 8))))
            }
        }
    }

    return String.from(file)
}

private impl Linker
{
    ////////////////////////////////////////////////////////////////////////////////////////////////
    // Reading

    mtd read(file: *const NativeArchive) fail
    {
        const Relocatable = 1_u16
        const MachineX64  = 62_u16

        let bytes = file.bytes
        if bytes.count < HeaderSize or
           cast(string, bytes[until 4]) != "\x7FELF" or
           bytes[4] != 2 or
           Math.readLittleEndian!{u16}(bytes, 16) != Relocatable or
           Math.readLittleEndian!{u16}(bytes, 18) != MachineX64
        {
            try refuse(Format.toString("'%' is not an object for Linux on x86-64", file.name))
        }

        var object = InputObject{name: file.name, bytes: bytes}
        try readSections(ref object)
        for ref section in object.sections where section.type == cast(u32, InputType.Symbols)
        {
            try readSymbols(ref object, section)
        }

        let index = cast(u32, .objects.count)
        for ref it in object.symbols where it.binding != 0 and it.section != Undefined and it.name.count
        {
            if not .providers.contains(it.name)
            {
                .providers.add(it.name, index)
            }
        }

        .objects.add(#move object)
    }

    // Lists what a shared library offers.
    mtd readLibrary(index: u32) fail
    {
        let file  = ref .libraries[index]
        let bytes = file.bytes
        if bytes.count < HeaderSize or cast(string, bytes[until 4]) != "\x7FELF"
        {
            try refuse(Format.toString("'%' is not a shared library for Linux", file.name))
        }

        var object = InputObject{name: file.name, bytes: bytes}
        try readSections(ref object)
        for ref section in object.sections where section.type == cast(u32, SectionType.DynamicSymbols)
        {
            try readSymbols(ref object, section)
        }

        for ref it in object.symbols where it.binding != 0 and it.section != Undefined and it.name.count
        {
            let isData = it.kind == KindData
            if let known = .offered.tryFind(it.name)
            {
                // A library can have several versions of a variable, and the last one is as large as any other.
                if known.value.library == index
                {
                    known.value.size = Math.max(known.value.size, it.size)
                }

                continue
            }

            .offered.add(it.name, LibrarySymbol{index, it.size, isData})
        }
    }

    ////////////////////////////////////////////////////////////////////////////////////////////////
    // Choosing the objects

    mtd take(archives: [..] const NativeArchive) fail
    {
        for ref it in .program.imports where isFrom(archives, it.library) and not isMade(it.symbol)
        {
            let provider = .providers.tryFind(it.symbol)
            if not provider
            {
                try refuse(Format.toString("the archive '%' does not define '%'", it.library, it.symbol))
                continue
            }

            try .takeObject(provider.value)
        }

        while not .waiting.isEmpty()
        {
            let index = .waiting.popBack()
            for i in .objects[index].symbols.count
            {
                let it = .objects[index].symbols[i]
                if it.section != Undefined or it.binding != BindGlobal or .definitions.contains(it.name)
                {
                    continue
                }

                if let provider = .providers.tryFind(it.name)
                {
                    try .takeObject(provider.value)
                }
            }
        }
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
        let object = ref .objects[index]
        for ref section in object.sections where section.type == cast(u32, InputType.Group)
        {
            const IsShared = 1_u32

            let words = section.size / 4
            let mark  = section.info < object.symbols.count ? object.symbols[section.info].name : ""
            if words == 0 or Math.readLittleEndian!{u32}(object.bytes, section.offset) & IsShared == 0
            {
                continue
            }

            if not .groups.contains(mark)
            {
                .groups.add(mark, true)
                continue
            }

            for i in 1 until words
            {
                let member = Math.readLittleEndian!{u32}(object.bytes, section.offset + i * 4)
                if member < object.sections.count
                {
                    object.sections[member].isLeft = true
                }
            }
        }

        for ref it, i in object.symbols where it.binding != 0 and it.section != Undefined and it.name.count
        {
            if it.section < object.sections.count and object.sections[it.section].isLeft
            {
                continue
            }

            let rank  = it.section == Common ? 0_u8 : it.binding == BindWeak ? 1 : 2
            let found = Definition{index, cast(u32, i), cast(u8, rank)}
            let known = .definitions.tryFind(it.name)
            if not known
            {
                .definitions.add(it.name, found)
                continue
            }

            if rank == 2 and known.value.rank == 2
            {
                try refuse(Format.toString("'%' and '%' both define '%'", .objects[known.value.object].name, object.name, it.name))
            }

            // The largest of the common ones holds them all.
            let old = ref .objects[known.value.object].symbols[known.value.symbol]
            if rank > known.value.rank or (rank == 0 and known.value.rank == 0 and it.size > old.size)
            {
                known.value = found
            }
        }
    }

    ////////////////////////////////////////////////////////////////////////////////////////////////
    // Placing

    mtd placeSections() fail
    {
        const Allocated = 0x2_u64
        const Writable  = 0x1_u64
        const Runs      = 0x4_u64
        const Thread    = 0x400_u64

        for index in .order
        {
            let object = ref .objects[index]
            for ref section in object.sections where section.flags & Allocated != 0 and not section.isLeft
            {
                if section.flags & Thread and section.size
                {
                    try refuse(Format.toString("'%' has variables of threads, which this compiler cannot link", object.name))
                }

                if section.align > Native.LinkedAlign
                {
                    try refuse(Format.toString("the section '%' of '%' needs an alignment of % bytes", section.name, object.name, section.align))
                }

                let isUnwind = section.type == cast(u32, InputType.Unwind) or section.name == ".eh_frame"
                section.part     = isUnwind ? .Frames : section.flags & Runs ? .Text : section.flags & Writable ? .Data : .Constants
                section.place    = .out.room(section.part, Math.max(section.align, 1), section.size)
                section.isPlaced = true
                if section.type != cast(u32, InputType.Zeros) and section.size
                {
                    Memory.copy(.out.part(section.part).storage() + section.place, object.bytes.buffer + section.offset, section.size)
                }
            }
        }

        .handle = .out.room(.Data, 8, 8)
    }

    // Leaves the functions of the archives out of the imports. The others keep their order.
    mtd keepImports(archives: [..] const NativeArchive)
    {
        for ref it in .program.imports where not isFrom(archives, it.library)
        {
            .imports.add(it.symbol, cast(u32, .imports.count))
        }
    }

    ////////////////////////////////////////////////////////////////////////////////////////////////
    // Symbols

    // Returns the place of a symbol of an object, or nothing when no object of the program has it.
    mtd placeOf(object: u32, symbol: u32)->Native.LinkedPlace fail
    {
        let it = .objects[object].symbols[symbol]
        if it.section == Absolute
        {
            return Native.LinkedPlace{.Nothing, .Data, 0, it.value}
        }

        let isInside = it.section != Undefined and it.section < .objects[object].sections.count
        if it.binding == 0
        {
            return isInside ? try .placeInside(object, it) : {}
        }

        if it.name == "__dso_handle"
        {
            return Native.LinkedPlace{.Part, .Data, 0, .handle}
        }

        if let found = .definitions.tryFind(it.name)
        {
            let owner = ref .objects[found.value.object].symbols[found.value.symbol]
            if owner.section == Absolute
            {
                return Native.LinkedPlace{.Nothing, .Data, 0, owner.value}
            }

            if owner.section != Common
            {
                return try .placeInside(found.value.object, owner)
            }

            if not .commons.contains(it.name)
            {
                .commons.add(it.name, .out.room(.Data, Math.clamp(owner.value, 1_u64, Native.LinkedAlign), owner.size))
            }

            return Native.LinkedPlace{.Part, .Data, 0, .commons[it.name]}
        }

        return try .importOf(it, .objects[object].name)
    }

    mtd placeInside(object: u32, symbol: *const InputSymbol)->Native.LinkedPlace fail
    {
        if symbol.kind == KindChoice
        {
            try refuse(Format.toString("'%' chooses the function '%' when the program starts, which this compiler cannot link", .objects[object].name, symbol.name))
        }

        if symbol.section >= .objects[object].sections.count
        {
            try refuse(Format.toString("'%' has too many sections", .objects[object].name))
        }

        let section = ref .objects[object].sections[symbol.section]
        return section.isPlaced ? Native.LinkedPlace{.Part, section.part, 0, section.place + symbol.value} : {}
    }

    mtd importOf(symbol: *const InputSymbol, user: string)->Native.LinkedPlace fail
    {
        if let known = .imports.tryFind(symbol.name)
        {
            return Native.LinkedPlace{.Import, .Data, known.value, 0}
        }

        let found = .offered.tryFind(symbol.name)
        if not found
        {
            if symbol.binding == BindWeak
            {
                return {}
            }

            try refuse(Format.toString("'%' needs '%', which no archive and no library defines", user, symbol.name))
            return {}
        }

        let library = .libraries[found.value.library].name
        let index   = cast(u32, .imports.count)
        if not .program.libraries.contains(library)
        {
            .program.libraries.add(library)
        }

        // `resolveProgram` puts it at its place.
        .imports.add(symbol.name, index)
        .program.added.add(Native.Import{symbol.name, library})
        return Native.LinkedPlace{.Import, .Data, index, 0}
    }

    // Returns the slot with an address.
    mtd slotOf(place: Native.LinkedPlace)->Native.LinkedPlace
    {
        if place.target == .Import
        {
            return Native.LinkedPlace{.Slot, .Data, place.index, 0}
        }

        // An absolute number has a slot too: its key is after every place.
        let key = (place.target == .Nothing ? 0xFF_u64 : cast(u64, place.part)) << 56 | place.offset
        if not .slots.contains(key)
        {
            let slot = .out.room(.Data, 8, 8)
            .slots.add(key, slot)
            if place.target == .Nothing
            {
                Math.writeLittleEndian(.out.part(.Data).storage() + slot, place.offset)
            }
            else
            {
                .out.add(.Data, .Address, slot, place)
            }
        }

        return Native.LinkedPlace{.Part, .Data, 0, .slots[key]}
    }

    // Returns the place near the program that stands for an import: a jump to a function, or the copy of a variable.
    mtd nearOf(place: Native.LinkedPlace, name: string)->Native.LinkedPlace fail
    {
        if place.target != .Import
        {
            return place
        }

        let offered = .offered.tryFind(name)
        if offered and offered.value.isData
        {
            if .program.output == .SharedLibrary
            {
                try refuse(Format.toString("the variable '%' is reached as if it were in the program: build the archive with -fPIC", name))
            }

            if not .copies.contains(place.index)
            {
                const CopyAlign = 32_u64

                let copy = .out.room(.Data, CopyAlign, offered.value.size)
                .copies.add(place.index, copy)
                .out.copies.add(Native.LinkedCopy{place.index, copy, offered.value.size})
            }

            return Native.LinkedPlace{.Part, .Data, 0, .copies[place.index]}
        }

        if not .stubs.contains(place.index)
        {
            .stubs.add(place.index, .addJump(place.index))
        }

        return Native.LinkedPlace{.Part, .Text, 0, .stubs[place.index]}
    }

    mtd addJump(import: u32)->u32
    {
        let stub = .out.room(.Text, 8, 6)
        let code = .out.part(.Text).storage() + stub
        code[0] = 0xFF
        code[1] = 0x25
        .out.add(.Text, .Distance, stub + 2, Native.LinkedPlace{.Slot, .Data, import, 0}, -4)
        return stub
    }

    ////////////////////////////////////////////////////////////////////////////////////////////////
    // Fields

    mtd writeFields() fail
    {
        for index in .order
        {
            for i in .objects[index].sections.count
            {
                let list = .objects[index].sections[i]
                if list.type != cast(u32, InputType.Rela) or list.info >= .objects[index].sections.count
                {
                    continue
                }

                let section = .objects[index].sections[list.info]
                if section.isPlaced
                {
                    try .writeFields(index, list, section)
                }
            }

            for section in .objects[index].sections where section.isPlaced and section.part == .Frames
            {
                .listFrames(index, section)
            }
        }
    }

    mtd writeFields(object: u32, list, section: InputSection) fail
    {
        let bytes = .objects[object].bytes
        for i in list.size / RelaSize
        {
            let at     = list.offset + i * RelaSize
            let offset = Math.readLittleEndian!{u64}(bytes, at)
            let info   = Math.readLittleEndian!{u64}(bytes, at + 8)
            let addend = Math.readLittleEndian!{s64}(bytes, at + 16)
            let symbol = cast(u32, info >> 32)
            let type   = cast(u32, info & 0xFFFF_FFFF)
            if symbol >= .objects[object].symbols.count or offset + 4 > section.size
            {
                try refuse(Format.toString("'%' has a wrong list of addresses", .objects[object].name))
            }

            let place = try .placeOf(object, symbol)
            let name  = .objects[object].symbols[symbol].name
            let field = section.place + cast(u32, offset)
            if section.part == .Frames and place.target == .Part and place.part == .Text
            {
                .frames.add(field, cast(u32, cast(s64, place.offset) + addend))
            }

            switch type
            {
            case 0:  break
            case 1:  .out.add(section.part, .Address, field, place, addend)
            case 2, 4: .out.add(section.part, .Distance, field, try .nearOf(place, name), addend)
            case 24: .out.add(section.part, .Distance8, field, try .nearOf(place, name), addend)
            case 9, 41, 42: .out.add(section.part, .Distance, field, .slotOf(place), addend)
            case 10, 11:
                if .program.isRelocatable
                {
                    try refuse(Format.toString("'%' only works in a program with a fixed address: build it with -fPIC", .objects[object].name))
                }

                .out.add(section.part, .Address4, field, try .nearOf(place, name), addend)

            default:
                try refuse(Format.toString("'%' has an address of kind %, which this compiler cannot link", .objects[object].name, type))
            }
        }
    }

    // Lists the records of the functions that the program has.
    mtd listFrames(object: u32, section: InputSection)
    {
        const FunctionField = 8_u32

        let bytes = .objects[object].bytes
        var at    = 0_u32
        while at + 8 <= section.size
        {
            let size = Math.readLittleEndian!{u32}(bytes, section.offset + at)
            if size == 0 or size == Swag.U32.Max
            {
                break
            }

            if Math.readLittleEndian!{u32}(bytes, section.offset + at + 4) != 0
            {
                let field = section.place + at + FunctionField
                if let function = .frames.tryFind(field)
                {
                    .out.frames.add(Native.LinkedFrame{section.place + at, function.value})
                }
            }

            at += size + 4
        }
    }

    ////////////////////////////////////////////////////////////////////////////////////////////////
    // Start

    // Writes the function that calls the constructors, and lets the C library call the destructors.
    mtd writeStart() fail
    {
        var functions: Array!{u32}     // Places of their addresses in the data
        for index in .order
        {
            for ref section in .objects[index].sections where section.isPlaced and section.type == cast(u32, InputType.Destructor)
            {
                for i in section.size / 8
                {
                    functions.add(section.place + cast(u32, i * 8))
                }
            }
        }

        // Its jump is in the text too, before the function.
        var add: Native.LinkedPlace
        if not functions.isEmpty()
        {
            let symbol = InputSymbol{name: "__cxa_atexit", binding: BindGlobal}
            add = try .nearOf(try .importOf(ref symbol, "the end of the program"), symbol.name)
        }

        let text = .out.part(.Text)
        .start = .out.room(.Text, 16, 0)
        text.add([0x48_u8, 0x83, 0xEC, 0x08])                          // sub rsp, 8
        for i in functions.count
        {
            // The last one that is added runs first: the objects end in the opposite order of their starts.
            .addLoad([0x48_u8, 0x8B, 0x3D], functions[i])     // mov rdi, [function]
            text.add([0x31_u8, 0xF6])                         // xor esi, esi
            .addLoad([0x48_u8, 0x8D, 0x15], .handle)          // lea rdx, [handle]
            text.add(0xE8_u8)                                 // call __cxa_atexit
            text.addLittleEndian(0_u32)
            .out.add(.Text, .Distance, cast(u32, text.count - 4), add, -4)
        }

        for place in .constructors()
        {
            text.add([0x31_u8, 0xFF, 0x31, 0xF6, 0x31, 0xD2])          // No argument
            .addLoad([0xFF_u8, 0x15], place)                           // call [function]
        }

        text.add([0x48_u8, 0x83, 0xC4, 0x08, 0xC3])                    // add rsp, 8, then ret
        if .program.output == .SharedLibrary
        {
            try .writeStop()
        }
    }

    // Writes the function that runs what the objects of a library left for its end.
    //
    // The C library only knows that the library goes away when it is told so. It would call these functions at the end of
    // the process otherwise, where nothing is left of them.
    mtd writeStop() fail
    {
        const Leave = "__cxa_finalize"

        let text = .out.part(.Text)
        .stop = .out.room(.Text, 16, 0)
        if .imports.contains("__cxa_atexit")
        {
            // The jump to the import can come before the function too.
            let symbol = InputSymbol{name: Leave, binding: BindGlobal}
            let leave  = try .nearOf(try .importOf(ref symbol, "the end of the library"), Leave)
            .stop = .out.room(.Text, 16, 0)
            .addLoad([0x48_u8, 0x8D, 0x3D], .handle)     // lea rdi, [handle]
            text.add([0x48_u8, 0x83, 0xEC, 0x08])        // sub rsp, 8
            text.add(0xE8_u8)                            // call __cxa_finalize
            text.addLittleEndian(0_u32)
            .out.add(.Text, .Distance, cast(u32, text.count - 4), leave, -4)
            text.add([0x48_u8, 0x83, 0xC4, 0x08])        // add rsp, 8
        }

        text.add(0xC3_u8)                                // ret
    }

    // Adds an instruction that reads a place of the data.
    mtd addLoad(code: [..] const u8, place: u32)
    {
        let text = .out.part(.Text)
        text.add(code)
        text.addLittleEndian(0_u32)
        .out.add(.Text, .Distance, cast(u32, text.count - 4), Native.LinkedPlace{.Part, .Data, 0, place}, -4)
    }

    // Lists the places of the addresses of the constructors, in the order that they run.
    mtd constructors()->Array!{u32}
    {
        const Default = 65536_u32

        struct Listed
        {
            priority: u32
            rank:     u32     // Keeps the order of the objects
            place:    u32
        }

        var list: Array!{Listed}
        for index in .order
        {
            for ref section in .objects[index].sections where section.isPlaced and section.type == cast(u32, InputType.Constructor)
            {
                // `.init_array.100` runs before `.init_array`.
                let bytes    = cast([..] const u8, section.name)
                var priority = 0_u32
                for digit in bytes where digit >= '0' and digit <= '9'
                {
                    priority = priority % 100_000 * 10 + (digit - '0')
                }

                for i in section.size / 8
                {
                    list.add(Listed{bytes[bytes.count - 1] == 'y' ? Default : priority, cast(u32, list.count), section.place + cast(u32, i * 8)})
                }
            }
        }

        list.sort(func(a, b) => a.priority != b.priority ? a.priority <=> b.priority : a.rank <=> b.rank)
        var result: #returntype
        for it in list
        {
            result.add(it.place)
        }

        return result
    }

    ////////////////////////////////////////////////////////////////////////////////////////////////
    // Program

    // Makes the code of the program refer to the slots of the functions of the archives.
    mtd resolveProgram(archives: [..] const NativeArchive)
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

            var place = Native.LinkedPlace{.Part, .Text, 0, it.symbol == Native.LinkedStart ? .start : .stop}
            if not isMade(it.symbol)
            {
                let found = .definitions[it.symbol]
                let owner = ref .objects[found.object].symbols[found.symbol]
                place     = Native.LinkedPlace{.Part, .objects[found.object].sections[owner.section].part, 0, .objects[found.object].sections[owner.section].place + owner.value}
            }

            slots[slots.count - 1] = cast(u32, .slotOf(place).offset)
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
        .out.frames.sort(func(a, b) => a.function <=> b.function)
    }
}

private func isMade(name: string)->bool => name == Native.LinkedStart or name == Native.LinkedStop

private func isFrom(archives: [..] const NativeArchive, library: string)->bool
{
    for ref it in archives where it.name == library
    {
        return true
    }

    return false
}

private func readSections(object: *InputObject) fail
{
    let bytes = object.bytes
    let table = Math.readLittleEndian!{u64}(bytes, 40)
    let count = cast(u64, Math.readLittleEndian!{u16}(bytes, 60))
    let names = cast(u64, Math.readLittleEndian!{u16}(bytes, 62))
    if table > bytes.count or table + count * SectionSize > bytes.count or (count and names >= count)
    {
        try refuse(Format.toString("'%' ends before its sections", object.name))
    }

    object.sections.reserve(count)
    for i in count
    {
        let at = table + i * SectionSize
        object.sections.add(InputSection{
            type: Math.readLittleEndian!{u32}(bytes, at + 4),
            flags: Math.readLittleEndian!{u64}(bytes, at + 8),
            offset: Math.readLittleEndian!{u64}(bytes, at + 24),
            size: Math.readLittleEndian!{u64}(bytes, at + 32),
            link: Math.readLittleEndian!{u32}(bytes, at + 40),
            info: Math.readLittleEndian!{u32}(bytes, at + 44),
            align: Math.readLittleEndian!{u64}(bytes, at + 48)})
    }

    for ref section, i in object.sections
    {
        if section.type != 0 and section.type != cast(u32, InputType.Zeros) and (section.offset > bytes.count or section.size > bytes.count - section.offset)
        {
            try refuse(Format.toString("'%' ends inside a section", object.name))
        }

        section.name = textAt(object, ref object.sections[names], Math.readLittleEndian!{u32}(bytes, table + i * SectionSize))
    }
}

private func readSymbols(object: *InputObject, section: *const InputSection) fail
{
    if section.link >= object.sections.count
    {
        try refuse(Format.toString("'%' has symbols without names", object.name))
    }

    let bytes = object.bytes
    let names = object.sections[section.link]
    let count = section.size / SymbolSize
    object.symbols.reserve(count)
    for i in count
    {
        let at   = section.offset + i * SymbolSize
        let info = bytes[at + 4]
        object.symbols.add(InputSymbol{
            name: textAt(object, ref names, Math.readLittleEndian!{u32}(bytes, at)),
            kind: info & 15,
            binding: info >> 4,
            section: Math.readLittleEndian!{u16}(bytes, at + 6),
            value: Math.readLittleEndian!{u64}(bytes, at + 8),
            size: Math.readLittleEndian!{u64}(bytes, at + 16)})
    }
}

private func textAt(object: *const InputObject, names: *const InputSection, offset: u32)->string
{
    if offset >= names.size
    {
        return ""
    }

    let bytes = object.bytes[names.offset + offset until names.offset + names.size]
    let end   = Utf8.indexOf(bytes, 0_u8)
    return cast(string, bytes[until end == Swag.U64.Max ? bytes.count : end])
}
