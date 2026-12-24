#global internal
#global namespace Pe

using Core

private const MachineX64 = 0x8664_u16

private struct ArchiveWriter
{
    library: string
    members: Array!{Array!{u8}}
    names:   Array!{Native.ArchiveName}
}

// Writes the archive that lets the linker of another language use the functions of a shared library.
//
// Three objects hold the parts of the table of the imports that all these functions share, then a short record
// names each of them.
func writeImportLibrary(library: string, symbols: [..] const string)->Array!{u8}
{
    var writer = ArchiveWriter{library: library}
    writer.addDescriptor()
    writer.addEnd()
    writer.addLastSlot()
    for symbol in symbols
    {
        writer.addImport(symbol)
    }

    return Native.writeArchive(library, writer.members.toSlice(), ref writer.names, .Pe)
}

private impl ArchiveWriter
{
    mtd name(prefix, text: string, suffix = "")
    {
        .names.add(Native.ArchiveName{String.join(prefix, text, suffix), cast(u32, .members.count)})
    }

    // Returns the name of the library without its extension, which the names of its parts hold.
    mtd const stem()->string => Path.fileNameWithoutExtension(.library) orelse ""

    mtd addImport(symbol: string)
    {
        const IsByName = 4_u16

        .name("", symbol)
        .name("__imp_", symbol)
        var bytes: Array!{u8}
        bytes.addLittleEndian(0xFFFF_0000_u32)     // Marks a record that is not an object
        bytes.addLittleEndian(0_u16)
        bytes.addLittleEndian(MachineX64)
        bytes.addLittleEndian(0_u32)
        bytes.addLittleEndian(cast(u32, symbol.count + .library.count + 2))
        bytes.addLittleEndian(0_u16)
        bytes.addLittleEndian(IsByName)
        for text in [symbol, .library]
        {
            bytes.add(cast([..] const u8, text))
            bytes.add(0_u8)
        }

        .members.add(#move bytes)
    }

    // Adds the row of the library in the table of the imports, with its name.
    mtd addDescriptor()
    {
        const NameAt   = 12_u32
        const LookupAt = 0_u32
        const SlotsAt  = 16_u32

        .name("__IMPORT_DESCRIPTOR_", .stem())
        var name: Array!{u8}
        name.add(cast([..] const u8, .library))
        name.add(0_u8)
        if name.count & 1
        {
            name.add(0_u8)
        }

        var row: Array!{u8}
        row.resize(20)
        var object: PartWriter
        object.add(".idata$2", 4, row.toSlice(), [PartField{NameAt, 2}, PartField{LookupAt, 3}, PartField{SlotsAt, 4}])
        object.add(".idata$6", 2, name.toSlice())
        object.symbol(Format.toString("__IMPORT_DESCRIPTOR_%", .stem()), 1, .External)
        object.symbol(".idata$2", 1, .Section)
        object.symbol(".idata$6", 2, .Static)
        object.symbol(".idata$4", 0, .Section)
        object.symbol(".idata$5", 0, .Section)
        object.symbol("__NULL_IMPORT_DESCRIPTOR", 0, .External)
        object.symbol(Format.toString("\x7F%_NULL_THUNK_DATA", .stem()), 0, .External)
        .members.add(object.write())
    }

    // Adds the row that ends this table.
    mtd addEnd()
    {
        .name("", "__NULL_IMPORT_DESCRIPTOR")
        var row: Array!{u8}
        row.resize(20)
        var object: PartWriter
        object.add(".idata$3", 4, row.toSlice())
        object.symbol("__NULL_IMPORT_DESCRIPTOR", 1, .External)
        .members.add(object.write())
    }

    // Adds the slot that ends those of the library.
    mtd addLastSlot()
    {
        .name("\x7F", .stem(), "_NULL_THUNK_DATA")
        var slot: Array!{u8}
        slot.resize(8)
        var object: PartWriter
        object.add(".idata$5", 8, slot.toSlice())
        object.add(".idata$4", 8, slot.toSlice())
        object.symbol(Format.toString("\x7F%_NULL_THUNK_DATA", .stem()), 1, .External)
        .members.add(object.write())
    }
}

////////////////////////////////////////////////////////////////////////////////////////////////
// Objects

private enum PartStorage: u8
{
    External = 2
    Static   = 3
    Section  = 104
}

private struct PartField
{
    offset: u32
    symbol: u32
}

// Writes a small object, which only holds data and distances from the start of the file.
private struct PartWriter
{
    headers:  Array!{u8}
    contents: Array!{u8}     // The bytes and the fields of the sections, which follow the headers
    symbols:  Array!{u8}
    names:    Array!{u8}
    sections: u16
    count:    u32     // Number of symbols
}

private const MaxPartHeaders = 20 + 40 * 2_u64

private impl PartWriter
{
    mtd add(name: string, alignment: u32, bytes: [..] const u8, fields: [..] const PartField = [])
    {
        const DataFlags   = 0xC000_0040_u32     // Data that is read and written
        const ImageOffset = 3_u16

        let start = MaxPartHeaders + .contents.count
        .contents.add(bytes)
        let list = MaxPartHeaders + .contents.count
        for field in fields
        {
            .contents.addLittleEndian(field.offset)
            .contents.addLittleEndian(field.symbol)
            .contents.addLittleEndian(ImageOffset)
        }

        .headers.add(cast([..] const u8, name))
        .headers.addLittleEndian(0_u64)
        .headers.addLittleEndian(cast(u32, bytes.count))
        .headers.addLittleEndian(cast(u32, start))
        .headers.addLittleEndian(fields.count ? cast(u32, list) : 0_u32)
        .headers.addLittleEndian(0_u32)
        .headers.addLittleEndian(cast(u16, fields.count))
        .headers.addLittleEndian(0_u16)
        .headers.addLittleEndian(DataFlags | (Swag.trailingZeros(alignment) + 1) << 20)
        .sections += 1
    }

    mtd symbol(name: string, section: u16, storage: PartStorage)
    {
        if name.count <= 8
        {
            let end = .symbols.count + 8
            .symbols.add(cast([..] const u8, name))
            .symbols.resize(end)
        }
        else
        {
            .symbols.addLittleEndian(0_u32)
            .symbols.addLittleEndian(cast(u32, .names.count + 4))
            .names.add(cast([..] const u8, name))
            .names.add(0_u8)
        }

        .symbols.addLittleEndian(0_u32)
        .symbols.addLittleEndian(section)
        .symbols.addLittleEndian(0_u16)
        .symbols.add(cast(u8, storage))
        .symbols.add(0_u8)
        .count += 1
    }

    mtd write()->Array!{u8}
    {
        var bytes: Array!{u8}
        bytes.addLittleEndian(MachineX64)
        bytes.addLittleEndian(.sections)
        bytes.addLittleEndian(0_u32)
        bytes.addLittleEndian(cast(u32, MaxPartHeaders + .contents.count))
        bytes.addLittleEndian(.count)
        bytes.addLittleEndian(0_u32)
        bytes.add(.headers.toSlice())
        bytes.resize(MaxPartHeaders)
        bytes.add(.contents.toSlice())
        bytes.add(.symbols.toSlice())
        bytes.addLittleEndian(cast(u32, .names.count + 4))
        bytes.add(.names.toSlice())
        return bytes
    }
}
