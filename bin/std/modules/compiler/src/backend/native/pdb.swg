#global internal
#global namespace Pe

using Core

// Describes a section of the program, in the order of the file.
struct DebugSection
{
    name:     string
    flags:    u32
    address:  u32
    size:     u32
    offset:   u32
    fileSize: u32
}

// Links a program to its debug information. A debugger refuses a file whose number is another one.
struct DebugIdentity
{
    bytes: [16] u8
}

const DebugAge = 1_u32

// Names the parts of the file, whose first five places are fixed.
private enum Part: u16
{
    Old
    Identity
    Types
    Programs
    Ids
    Names
    Module
    Globals
    Publics
    Records
    Sections
    IdHashes
    TypeHashes
}

private const NameTableMark = 0xEFFE_EFFE_u32
private const NoPart        = 0xFFFF_u16
private const TextSection   = 1_u16
private const TypeBuckets   = 0x3_FFFF_u32     // Lists of the types, by the number that finds them

private struct NamedRecord
{
    name:   string
    offset: u32
}

private struct PdbWriter
{
    program:  *const Native.Program
    sections: [..] const DebugSection
    data:     u32                      // Address of the module data
    view:     CodeView
    parts:    [13] Array!{u8}
    globals:  Array!{NamedRecord}
    publics:  Array!{NamedRecord}
    paths:    Array!{String}
    fileAt:   Array!{u32}     // Place of the name of each source
    symbols:  u32             // Size of the symbols of the module
    lines:    u32             // Size of its lines
}

// Writes the `.pdb` file of a program or of a library: its functions and the line of each place of the code.
//
// Everything is in one object, as the program was compiled in one piece. `data` is the address of the module data.
// The number of the file comes from its content: the same program always gives the same file.
func buildPdb(program: *const Native.Program, sections: [..] const DebugSection, data: u32, identity: *DebugIdentity)->Array!{u8}
{
    var writer = PdbWriter{program: program, sections: sections, data: data, view: CodeView.of(program, TextSection)}
    for ref source in program.sources
    {
        writer.paths.add(pathOf(source.file))
    }

    writer.writeNames()
    writer.writeModule()
    writer.writeGlobals()
    writer.writeTypes()
    writer.writeIds()
    writer.writePrograms()
    writer.writeSections()

    var state: Hash.Sha256
    for ref part in writer.parts
    {
        state.update(part.toSlice())
    }

    let digest = state.finalize()
    Memory.copy(ref identity.bytes, ref digest, #sizeof(DebugIdentity))
    writer.writeIdentity(identity)
    return writer.assemble()
}

// Returns a path as a debugger of Windows compares it.
func pathOf(file: *const SourceFile)->String
{
    var path = file.path
    if path.length > 1 and path[1] == ':'
    {
        path.replace("/", "\\")
    }

    return path
}

private func align(bytes: *Array!{u8}, size: u64)
{
    while bytes.count & (size - 1)
    {
        bytes.add(0_u8)
    }
}

// Returns the number of a name, as the tables of the file compute it.
func hashOf(name: string)->u32
{
    let bytes  = cast([..] const u8, name)
    var result = 0_u32
    var at     = 0_u64
    while at + 4 <= bytes.count
    {
        result ^= Math.readLittleEndian!{u32}(bytes, at)
        at     += 4
    }

    if at + 2 <= bytes.count
    {
        result ^= Math.readLittleEndian!{u16}(bytes, at)
        at     += 2
    }

    if at < bytes.count
    {
        result ^= bytes[at]
    }

    // The case of a letter changes nothing.
    result |= 0x2020_2020
    result ^= result >> 11
    return result ^ (result >> 16)
}

private impl PdbWriter
{
    mtd part(which: Part)->*Array!{u8} => ref .parts[cast(u16, which)]

    ////////////////////////////////////////////////////////////////////////////////////////////////
    // Names of the sources

    mtd writeNames()
    {
        var names: Array!{u8}
        names.add(0_u8)
        for ref path in .paths
        {
            .fileAt.add(cast(u32, names.count))
            addText(ref names, path.toString())
        }

        let bytes = .part(.Names)
        bytes.addLittleEndian(NameTableMark)
        bytes.addLittleEndian(1_u32)
        bytes.addLittleEndian(cast(u32, names.count))
        bytes.add(names.toSlice())

        // Each name takes the first free place after its own.
        let count = .paths.count
        var table: Array!{u32}
        table.resize(count * 2 + 1)
        for ref path, i in .paths
        {
            var place = hashOf(path.toString()) % table.count
            while table[place]
            {
                place = (place + 1) % table.count
            }

            table[place] = .fileAt[i]
        }

        bytes.addLittleEndian(cast(u32, table.count))
        for at in table
        {
            bytes.addLittleEndian(at)
        }

        bytes.addLittleEndian(cast(u32, count))
    }

    ////////////////////////////////////////////////////////////////////////////////////////////////
    // Functions and lines

    mtd writeModule()
    {
        const Signature     = 4_u32
        let bytes = .part(.Module)
        bytes.addLittleEndian(Signature)

        var fields: Array!{SymbolField}
        .view.writeCompiler(bytes, .program.debugName)
        for range, i in .program.code.functions where range.size
        {
            .addFunction(range, i, .view.writeFunction(bytes, ref fields, range, i))
        }

        var content: Array!{u8}
        content.addLittleEndian(FirstRecord + 5)
        discard addSymbol(bytes, .Build, content.toSlice())
        .symbols = cast(u32, bytes.count)

        var lines: Array!{u8}
        .view.writeLines(ref lines, ref fields)
        .view.writeFiles(ref lines, .fileAt.toSlice())
        bytes.add(lines.toSlice())
        .lines = cast(u32, lines.count)
        bytes.addLittleEndian(0_u32)
    }

    // Lets a debugger find a function by its name and by its place, from its record at `start`.
    mtd addFunction(range: Native.Range, index: u64, start: u32)
    {
        const IsFunction = 2_u32

        let whole   = .program.module.functions[index].name.toString()
        let name    = whole.count > MaxName ? whole[until MaxName] : whole
        var content: Array!{u8}
        let records = .part(.Records)
        content.addLittleEndian(IsFunction)
        content.addLittleEndian(range.start)
        content.addLittleEndian(TextSection)
        addText(ref content, name)
        .publics.add(NamedRecord{name, addSymbol(records, .Public, content.toSlice())})

        content.clear()
        content.addLittleEndian(0_u32)
        content.addLittleEndian(start)
        content.addLittleEndian(1_u16)
        addText(ref content, name)
        .globals.add(NamedRecord{name, addSymbol(records, .Reference, content.toSlice())})
    }

    // Describes the variables of the module, each one in the section that holds it.
    mtd writeGlobals()
    {
        var fields: Array!{SymbolField}
        for ref it in .program.module.shown.globals where it.type != NoValue
        {
            let address = .data + cast(u32, it.offset)
            var section = 0_u64
            for ref other, i in .sections where other.address <= address
            {
                section = i
            }

            let place = .view.writeGlobal(.part(.Records), ref fields, it, cast(u16, section + 1), address - .sections[section].address)
            let name  = it.name.toString()
            .globals.add(NamedRecord{name.count > MaxName ? name[until MaxName] : name, place})
        }
    }

    ////////////////////////////////////////////////////////////////////////////////////////////////
    // Types

    // Writes the header of a list of types, which the numbers of its records follow in `hashes`.
    mtd writeTypeHeader(which: Part, count, size: u32, hashes: u16)
    {
        const Version    = 20_040_203_u32
        const HeaderSize = 56_u32

        let bytes = .part(which)
        bytes.addLittleEndian(Version)
        bytes.addLittleEndian(HeaderSize)
        bytes.addLittleEndian(FirstRecord)
        bytes.addLittleEndian(FirstRecord + count)
        bytes.addLittleEndian(size)
        bytes.addLittleEndian(hashes)
        bytes.addLittleEndian(NoPart)
        for value in [4_u32, TypeBuckets, 0, count * 4, count * 4, count * 8, count * 12, 0]
        {
            // The size of a number, how many there are, then the place and the size of the three lists.
            bytes.addLittleEndian(value)
        }
    }

    mtd writeTypes()
    {
        .view.settleTypes()
        .writeTypeHeader(.Types, cast(u32, .view.typePlaces.count), cast(u32, .view.types.count), .view.types.isEmpty() ? NoPart : cast(u16, Part.TypeHashes))
        .part(.Types).add(.view.types.toSlice())
        .writeNumbers(.TypeHashes, .view.typeHashes.toSlice(), .view.typePlaces.toSlice())
    }

    // Writes the number that finds each record, then its place.
    mtd writeNumbers(which: Part, hashes, places: [..] const u32)
    {
        let bytes = .part(which)
        for hash in hashes
        {
            bytes.addLittleEndian(hash % TypeBuckets)
        }

        for place, i in places
        {
            bytes.addLittleEndian(FirstRecord + cast(u32, i))
            bytes.addLittleEndian(place)
        }
    }

    // Writes how the program was made: a directory, a tool, a source, this file, then a command.
    mtd writeIds()
    {
        const TextId  = 0x1605_u16
        const BuildId = 0x1603_u16

        // Fills the end of a record with bytes that tell how many are left.
        func add(bytes: *Array!{u8}, kind: u16, content: [..] const u8)
        {
            let size = (content.count + 4 + 3) & ~3_u64
            bytes.addLittleEndian(cast(u16, size - 2))
            bytes.addLittleEndian(kind)
            bytes.add(content)
            while bytes.count & 3
            {
                bytes.add(cast(u8, 0xF0 + 4 - (bytes.count & 3)))
            }
        }

        var ids:    Array!{u8}
        var places: Array!{u32}
        let source = .paths[0].toString()
        for value in [Path.directoryName(source) orelse "", "", source, .program.debugName, ""]
        {
            var content: Array!{u8}
            content.addLittleEndian(0_u32)
            addText(ref content, value)
            places.add(cast(u32, ids.count))
            add(ref ids, TextId, content.toSlice())
        }

        var build: Array!{u8}
        build.addLittleEndian(5_u16)
        for i in 5_u32
        {
            build.addLittleEndian(FirstRecord + i)
        }

        places.add(cast(u32, ids.count))
        add(ref ids, BuildId, build.toSlice())

        let count = cast(u32, places.count)
        .writeTypeHeader(.Ids, count, cast(u32, ids.count), cast(u16, Part.IdHashes))
        .part(.Ids).add(ids.toSlice())

        var hashes: Array!{u32}
        for place, i in places
        {
            hashes.add(checkOf(ids[place until i + 1 < places.count ? places[i + 1] : cast(u32, ids.count)]))
        }

        .writeNumbers(.IdHashes, hashes.toSlice(), places.toSlice())
    }

    ////////////////////////////////////////////////////////////////////////////////////////////////
    // Tables

    mtd writePrograms()
    {
        const Version         = 19_990_903_u32
        const ContribVersion  = 0xEFFE_0000_u32 + 19_970_605
        const ToolVersion     = 0x8E32_u16
        const LibraryVersion  = 35_726_u16
        const Machine         = 0x8664_u16
        const SectionHeaderAt = 5_u32     // Place in the list of the optional parts

        // Tells which part of a section the only object holds.
        func contribution(bytes: *Array!{u8}, start, size, flags: u32)
        {
            bytes.addLittleEndian(cast(u32, TextSection))
            bytes.addLittleEndian(start)
            bytes.addLittleEndian(size)
            bytes.addLittleEndian(flags)
            bytes.addLittleEndian(0_u32)
            bytes.addLittleEndian(0_u64)
        }

        let program = .program
        let flags   = .sections[0].flags

        var modules: Array!{u8}
        modules.addLittleEndian(0_u32)
        contribution(ref modules, 0, cast(u32, program.code.text.count), flags)
        modules.addLittleEndian(0_u16)
        modules.addLittleEndian(cast(u16, Part.Module))
        modules.addLittleEndian(.symbols)
        modules.addLittleEndian(0_u32)
        modules.addLittleEndian(.lines)
        modules.addLittleEndian(cast(u16, .paths.count))
        modules.addLittleEndian(0_u16)
        modules.addLittleEndian(0_u32)
        modules.addLittleEndian(0_u64)
        addText(ref modules, program.debugName)
        addText(ref modules, program.debugName)
        align(ref modules, 4)

        var parts: Array!{u8}
        parts.addLittleEndian(ContribVersion)
        contribution(ref parts, 0, cast(u32, program.code.text.count), flags)

        var map: Array!{u8}
        let count = cast(u16, .sections.count + 1)
        map.addLittleEndian(count)
        map.addLittleEndian(count)
        for i in cast(u64, count)
        {
            // The last one is for the values that are not addresses. The rights are at the top of the flags.
            let isLast = i == .sections.count
            let rights = isLast ? 0_u32 : .sections[i].flags >> 28
            let access = (rights & 4 ? 1_u16 : 0) | (rights & 8 ? 2_u16 : 0) | (rights & 2 ? 4_u16 : 0) | 8
            map.addLittleEndian(isLast ? 0x0208_u16 : access)
            map.addLittleEndian(0_u32)
            map.addLittleEndian(cast(u16, i + 1))
            map.addLittleEndian(Swag.U32.Max)
            map.addLittleEndian(0_u32)
            map.addLittleEndian(isLast ? Swag.U32.Max : .sections[i].size)
        }

        var files: Array!{u8}
        files.addLittleEndian(1_u16)
        files.addLittleEndian(cast(u16, .paths.count))
        files.addLittleEndian(0_u16)
        files.addLittleEndian(cast(u16, .paths.count))
        var at = 0_u32
        for ref path in .paths
        {
            files.addLittleEndian(at)
            at += cast(u32, path.length + 1)
        }

        for ref path in .paths
        {
            addText(ref files, path.toString())
        }

        align(ref files, 4)

        // An empty table of names, for a function of Visual Studio that this program does not use.
        var edits: Array!{u8}
        edits.addLittleEndian(NameTableMark)
        edits.addLittleEndian(1_u32)
        edits.addLittleEndian(1_u32)
        edits.add(0_u8)
        edits.addLittleEndian(1_u32)
        edits.addLittleEndian(0_u64)

        var others: Array!{u8}
        for i in 11_u32
        {
            others.addLittleEndian(i == SectionHeaderAt ? cast(u16, Part.Sections) : NoPart)
        }

        let bytes = .part(.Programs)
        bytes.addLittleEndian(Swag.U32.Max)
        bytes.addLittleEndian(Version)
        bytes.addLittleEndian(DebugAge)
        for value in [cast(u16, Part.Globals), ToolVersion, cast(u16, Part.Publics), LibraryVersion, cast(u16, Part.Records), 0_u16]
        {
            bytes.addLittleEndian(value)
        }

        for size in [modules.count, parts.count, map.count, files.count, 0_u64, 0_u64, others.count, edits.count]
        {
            bytes.addLittleEndian(cast(u32, size))
        }

        bytes.addLittleEndian(0_u16)
        bytes.addLittleEndian(Machine)
        bytes.addLittleEndian(0_u32)
        for list in [modules.toSlice(), parts.toSlice(), map.toSlice(), files.toSlice(), edits.toSlice(), others.toSlice()]
        {
            bytes.add(list)
        }

        .writeHashes(.part(.Globals), ref .globals)
        .writePublics()
    }

    // Writes the table that finds the functions by their names, then the list that finds them by their addresses:
    // the functions are already in the order of the code.
    mtd writePublics()
    {
        var hashes: Array!{u8}
        .writeHashes(ref hashes, ref .publics)
        let bytes = .part(.Publics)
        bytes.addLittleEndian(cast(u32, hashes.count))
        bytes.addLittleEndian(cast(u32, .publics.count * 4))
        for 5
        {
            bytes.addLittleEndian(0_u32)
        }

        bytes.add(hashes.toSlice())
        for ref it in .publics
        {
            bytes.addLittleEndian(it.offset)
        }
    }

    mtd const writeHashes(bytes: *Array!{u8}, list: *const Array!{NamedRecord})
    {
        const Buckets    = 4096_u32
        const Words      = Buckets / 32 + 1
        const Version    = 0xEFFE_0000_u32 + 19_990_810
        const RecordSize = 12_u32     // Of a record once a debugger has read it

        // The shortest name comes first in a list, then the order ignores the case of the letters.
        var order: Array!{struct { bucket, index: u32 }}
        for ref it, i in deref list
        {
            order.add({hashOf(it.name) % Buckets, cast(u32, i)})
        }

        order.sort(func|list|(a, b)
        {
            if a.bucket != b.bucket
            {
                return a.bucket <=> b.bucket
            }

            let left  = list[a.index].name
            let right = list[b.index].name
            if left.count != right.count
            {
                return left.count <=> right.count
            }

            for i in left.count
            {
                let x = Latin1.toLower(left[i])
                let y = Latin1.toLower(right[i])
                if x != y
                {
                    return x <=> y
                }
            }

            return a.index <=> b.index
        })

        var words:  [Words] u32
        var firsts: Array!{u32}
        for ref it, i in order where i == 0 or order[i - 1].bucket != it.bucket
        {
            words[it.bucket / 32] |= 1_u32 << (it.bucket % 32)
            firsts.add(cast(u32, i) * RecordSize)
        }

        bytes.addLittleEndian(Swag.U32.Max)
        bytes.addLittleEndian(Version)
        bytes.addLittleEndian(cast(u32, order.count * 8))
        bytes.addLittleEndian(cast(u32, (Words + firsts.count) * 4))
        for ref it in order
        {
            bytes.addLittleEndian(list[it.index].offset + 1)
            bytes.addLittleEndian(1_u32)
        }

        for word in words
        {
            bytes.addLittleEndian(word)
        }

        for at in firsts
        {
            bytes.addLittleEndian(at)
        }
    }

    mtd writeSections()
    {
        let bytes = .part(.Sections)
        for ref it in .sections
        {
            let end = bytes.count + 8
            bytes.add(cast([..] const u8, it.name))
            bytes.resize(end)
            for value in [it.size, it.address, it.fileSize, it.offset, 0_u32, 0_u32, 0_u32, it.flags]
            {
                bytes.addLittleEndian(value)
            }
        }
    }

    mtd writeIdentity(identity: *const DebugIdentity)
    {
        const Version   = 20_000_404_u32
        const HasIds    = 20_140_508_u32
        const NamesPart = "/names"
        const Capacity  = 4_u32

        let bytes = .part(.Identity)
        bytes.addLittleEndian(Version)
        bytes.add(identity.bytes[until 4])
        bytes.addLittleEndian(DebugAge)
        bytes.add(identity.bytes)

        // A table that finds the parts without a fixed place by their names. It only has one.
        bytes.addLittleEndian(cast(u32, NamesPart.count + 1))
        addText(bytes, NamesPart)
        for value in [1_u32, Capacity, 1, 1_u32 << (hashOf(NamesPart) % Capacity), 0, 0, cast(u32, Part.Names), HasIds]
        {
            bytes.addLittleEndian(value)
        }
    }

    ////////////////////////////////////////////////////////////////////////////////////////////////
    // Container

    // Puts the parts in blocks, with the list of the blocks of each one.
    mtd assemble()->Array!{u8}
    {
        const BlockSize = 4096_u64
        const Magic     = "Microsoft C/C++ MSF 7.00\r\n\x1ADS\0\0\0"

        func blocksOf(size: u64)->u64 => (size + BlockSize - 1) / BlockSize

        // The second and the third block of each group of 4096 tell which blocks are free.
        func next(block: *u64)->u64
        {
            while deref block % BlockSize == 1 or deref block % BlockSize == 2
            {
                deref block += 1
            }

            deref block += 1
            return deref block - 1
        }

        func place(blocks: *Array!{u32}, size: u64, block: *u64)
        {
            for blocksOf(size)
            {
                blocks.add(cast(u32, next(block)))
            }
        }

        func write(file: [*] u8, blocks: [..] const u32, content: [..] const u8)
        {
            for block, i in blocks
            {
                let start = i * BlockSize
                Memory.copy(file + block * BlockSize, content.buffer + start, Math.min(BlockSize, content.count - start))
            }
        }

        var block = 3_u64
        var used: Array!{u32}
        for ref part in .parts
        {
            place(ref used, part.count, ref block)
        }

        var directory: Array!{u8}
        directory.addLittleEndian(cast(u32, .parts.count))
        for ref part in .parts
        {
            directory.addLittleEndian(cast(u32, part.count))
        }

        for it in used
        {
            directory.addLittleEndian(it)
        }

        var list: Array!{u32}
        place(ref list, directory.count, ref block)
        Swag.assert(list.count <= BlockSize / 4)
        let root = next(ref block)

        var file: #returntype
        file.resize(block * BlockSize)
        let bytes = file.storage()
        var first = 0_u64
        for ref part in .parts where part.count != 0
        {
            let count = blocksOf(part.count)
            write(bytes, used[first until first + count], part.toSlice())
            first += count
        }

        write(bytes, list.toSlice(), directory.toSlice())
        for it, i in list
        {
            Math.writeLittleEndian(bytes + root * BlockSize + i * 4, it)
        }

        var header: Array!{u8}
        header.add(cast([..] const u8, Magic))
        for value in [BlockSize, 1, block, directory.count, 0, root]
        {
            header.addLittleEndian(cast(u32, value))
        }

        Memory.copy(bytes, header.storage(), header.count)

        // A bit is set for a free block. The blocks that follow the last one are free.
        for group in (block + BlockSize - 1) / BlockSize
        {
            let start = (group * BlockSize + 1) * BlockSize
            for i in BlockSize * 2 where start + i < file.count
            {
                let from = (group * BlockSize + i) * 8
                bytes[start + i] = i >= BlockSize or from >= block ? 0xFF_u8 : from + 8 <= block ? 0_u8 : cast(u8, (0xFF_u32 << cast(u32, block - from)) & 0xFF)
            }
        }

        return file
    }
}

// Returns the number that finds a type by its bytes: a CRC-32 that starts from zero.
func checkOf(bytes: [..] const u8)->u32
{
    var result = 0_u32
    for byte in bytes
    {
        result ^= byte
        for 8
        {
            result = (result >> 1) ^ (result & 1 ? 0xEDB8_8320_u32 : 0)
        }
    }

    return result
}
