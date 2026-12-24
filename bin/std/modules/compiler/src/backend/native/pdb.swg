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
}

private enum SymbolKind: u16
{
    End       = 0x0006
    Object    = 0x1101
    Public    = 0x110E
    Function  = 0x1110
    Reference = 0x1125
    Compiler  = 0x113C
    Build     = 0x114C
}

private const NameTableMark = 0xEFFE_EFFE_u32
private const NoPart        = 0xFFFF_u16
private const TextSection   = 1_u16
private const MaxName       = 4096_u64     // The size of a record is a number of two bytes

private struct NamedRecord
{
    name:   string
    offset: u32
}

private struct PdbWriter
{
    program:  *const Native.Program
    sections: [..] const DebugSection
    places:   Native.SourcePlaces
    parts:    [12] Array!{u8}
    globals:  Array!{NamedRecord}
    publics:  Array!{NamedRecord}
    paths:    Array!{String}
    fileAt:   Array!{u32}     // Place of the name of each source
    symbols:  u32             // Size of the symbols of the module
    lines:    u32             // Size of its lines
}

// Writes the `.pdb` file of a program or of a library: its functions and the line of each place of the code.
//
// Everything is in one object, as the program was compiled in one piece. The IR has no name for a variable, so
// nothing describes them. The number of the file comes from its content: the same program always gives the same
// file.
func buildPdb(program: *const Native.Program, sections: [..] const DebugSection, identity: *DebugIdentity)->Array!{u8}
{
    var writer = PdbWriter{program: program, sections: sections, places: Native.SourcePlaces.of(program)}
    for ref source in program.sources
    {
        writer.paths.add(pathOf(source.file))
    }

    writer.writeNames()
    writer.writeModule()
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
private func pathOf(file: *const SourceFile)->String
{
    var path = file.path
    if path.length > 1 and path[1] == ':'
    {
        path.replace("/", "\\")
    }

    return path
}

private func text(bytes: *Array!{u8}, value: string)
{
    bytes.add(cast([..] const u8, value))
    bytes.add(0_u8)
}

private func align(bytes: *Array!{u8}, size: u64)
{
    while bytes.count & (size - 1)
    {
        bytes.add(0_u8)
    }
}

// Adds a record, after its size and its kind.
private func record(bytes: *Array!{u8}, kind: SymbolKind, content: [..] const u8)->u32
{
    let start = cast(u32, bytes.count)
    let size  = (content.count + 4 + 3) & ~3_u64
    bytes.addLittleEndian(cast(u16, size - 2))
    bytes.addLittleEndian(cast(u16, kind))
    bytes.add(content)
    align(bytes, 4)
    return start
}

// Returns the number of a name, as the tables of the file compute it.
private func hashOf(name: string)->u32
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
        result ^= at < bytes.count ? cast(u32, bytes[at]) << 16 : 0
    }
    else if at < bytes.count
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

    mtd const nameOf(function: u64)->string
    {
        let name = .program.module.functions[function].name.toString()
        return name.count > MaxName ? name[until MaxName] : name
    }

    ////////////////////////////////////////////////////////////////////////////////////////////////
    // Names of the sources

    mtd writeNames()
    {
        var names: Array!{u8}
        names.add(0_u8)
        for ref path in .paths
        {
            .fileAt.add(cast(u32, names.count))
            text(ref names, path.toString())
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
        const LinePart      = 0xF2_u32
        const FilePart      = 0xF4_u32
        const FileEntrySize = 8_u32
        const Language      = 1_u32     // C++, the one that a debugger knows best
        const Machine       = 0xD0_u16
        const FirstId       = 0x1000_u32

        let bytes = .part(.Module)
        bytes.addLittleEndian(Signature)

        var content: Array!{u8}
        content.addLittleEndian(0_u32)
        text(ref content, .program.debugName)
        discard record(bytes, .Object, content.toSlice())

        content.clear()
        content.addLittleEndian(Language)
        content.addLittleEndian(Machine)
        for version in [1_u16, 0, 0, 0, 1, 0, 0, 0]
        {
            // The part that reads the language, then the one that writes the code.
            content.addLittleEndian(version)
        }

        text(ref content, "Swag compiler module")
        discard record(bytes, .Compiler, content.toSlice())

        var lines: Array!{u8}
        for range, i in .program.code.functions where range.size
        {
            .writeFunction(range, i)
            let size = lines.count
            lines.addLittleEndian(LinePart)
            lines.addLittleEndian(0_u32)
            if .writeLines(ref lines, range)
            {
                Math.writeLittleEndian(lines.storage() + size + 4, cast(u32, lines.count - size - 8))
            }
            else
            {
                lines.resize(size)
            }
        }

        content.clear()
        content.addLittleEndian(FirstId + 5)
        discard record(bytes, .Build, content.toSlice())
        .symbols = cast(u32, bytes.count)

        // Nothing checks that a source is still the same: no number follows its name.
        lines.addLittleEndian(FilePart)
        lines.addLittleEndian(cast(u32, .paths.count) * FileEntrySize)
        for at in .fileAt
        {
            lines.addLittleEndian(at)
            lines.addLittleEndian(0_u32)
        }

        bytes.add(lines.toSlice())
        .lines = cast(u32, lines.count)
        bytes.addLittleEndian(0_u32)
    }

    mtd writeFunction(range: Native.Range, index: u64)
    {
        const IsFunction = 2_u32

        // A debugger stops after what the function saves for its caller.
        var body = 0_u32
        for ref row in .places.rowsOf(range) where row.isBodyStart
        {
            body = row.at - range.start
        }

        let name  = .nameOf(index)
        let bytes = .part(.Module)
        var content: Array!{u8}
        for value in [0_u32, 0, 0, range.size, body, range.size, 0, range.start]
        {
            // The scope that holds it, its end, the next one, its size, its body, its type, then its place.
            content.addLittleEndian(value)
        }

        content.addLittleEndian(TextSection)
        content.add(0_u8)
        text(ref content, name)
        let start = record(bytes, .Function, content.toSlice())
        let end   = record(bytes, .End, [])
        Math.writeLittleEndian(bytes.storage() + start + 8, end)

        let records = .part(.Records)
        content.clear()
        content.addLittleEndian(IsFunction)
        content.addLittleEndian(range.start)
        content.addLittleEndian(TextSection)
        text(ref content, name)
        .publics.add(NamedRecord{name, record(records, .Public, content.toSlice())})

        content.clear()
        content.addLittleEndian(0_u32)
        content.addLittleEndian(start)
        content.addLittleEndian(1_u16)
        text(ref content, name)
        .globals.add(NamedRecord{name, record(records, .Reference, content.toSlice())})
    }

    // Writes the lines of a function, one block for each part that comes from one source. Returns whether some of
    // its code comes from the sources.
    mtd writeLines(lines: *Array!{u8}, range: Native.Range)->bool
    {
        const FileEntrySize = 8_u32
        const IsStatement   = 0x8000_0000_u32
        const Hidden        = 0x00FE_EFEE_u32     // Steps go through this code without a stop
        const MaxLine       = 0x00FF_FFFF_u32

        let first = .places.startOf(range)
        if not first.file
        {
            return false
        }

        lines.addLittleEndian(range.start)
        lines.addLittleEndian(TextSection)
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

    ////////////////////////////////////////////////////////////////////////////////////////////////
    // Types

    // Writes the header of a list of types, which the numbers of its records follow in `hashes`.
    mtd writeTypeHeader(which: Part, count, size: u32, hashes: u16)
    {
        const Version    = 20_040_203_u32
        const HeaderSize = 56_u32
        const First      = 0x1000_u32
        const Buckets    = 0x3_FFFF_u32

        let bytes = .part(which)
        bytes.addLittleEndian(Version)
        bytes.addLittleEndian(HeaderSize)
        bytes.addLittleEndian(First)
        bytes.addLittleEndian(First + count)
        bytes.addLittleEndian(size)
        bytes.addLittleEndian(hashes)
        bytes.addLittleEndian(NoPart)
        for value in [4_u32, Buckets, 0, count * 4, count * 4, count * 8, count * 12, 0]
        {
            // The size of a number, how many there are, then the place and the size of the three lists.
            bytes.addLittleEndian(value)
        }
    }

    // Writes how the program was made: a directory, a tool, a source, this file, then a command.
    mtd writeIds()
    {
        const TextId  = 0x1605_u16
        const BuildId = 0x1603_u16
        const First   = 0x1000_u32
        const Buckets = 0x3_FFFF_u32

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
            text(ref content, value)
            places.add(cast(u32, ids.count))
            add(ref ids, TextId, content.toSlice())
        }

        var build: Array!{u8}
        build.addLittleEndian(5_u16)
        for i in 5_u32
        {
            build.addLittleEndian(First + i)
        }

        places.add(cast(u32, ids.count))
        add(ref ids, BuildId, build.toSlice())

        let count = cast(u32, places.count)
        .writeTypeHeader(.Types, 0, 0, NoPart)
        .writeTypeHeader(.Ids, count, cast(u32, ids.count), cast(u16, Part.IdHashes))
        .part(.Ids).add(ids.toSlice())

        // The number of each record, then its place.
        let hashes = .part(.IdHashes)
        for place, i in places
        {
            let end = i + 1 < places.count ? places[i + 1] : cast(u32, ids.count)
            hashes.addLittleEndian(checkOf(ids[place until end]) % Buckets)
        }

        for place, i in places
        {
            hashes.addLittleEndian(First + cast(u32, i))
            hashes.addLittleEndian(place)
        }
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
        text(ref modules, program.debugName)
        text(ref modules, program.debugName)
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
            text(ref files, path.toString())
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
        text(bytes, NamesPart)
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
private func checkOf(bytes: [..] const u8)->u32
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
