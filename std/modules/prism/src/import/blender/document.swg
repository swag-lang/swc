#global namespace Blender

using Core, Core.Math, Core.Errors

const Signature = "BLENDER"

struct Block
{
    code:      u64
    size:      u64
    address:   u64
    structure: u64
    count:     u64
    offset:    u64
    owner:     u64
}

// A typed view describes byte offsets. Serialized pointers are keys into the block index.
struct Record
{
    structure: u64
    offset:    u64
    owner:     u64
}

private struct DataKey
{
    owner, address: u64
}

// One file of the document. The main one comes first, then every linked library, whose bytes and
// data-blocks follow those of the files loaded before it.
struct Segment
{
    start:      u64        // Offset of its bytes.
    firstBlock: u64
    version:    u64
    path:       String     // Relative to the directory of the main file, empty for it.
    directory:  String     // The one of `path`, against which its relative paths are read.
}

// A library block is named by its index instead of the address its file stored: addresses of two
// files can be equal.
private const HandleBit     = 1_u64 << 63
private const DanglingBit   = 1_u64 << 62

struct Document
{
    reader:               ByteReader
    schema:               Schema
    blocks:               Array!{Block}
    version:              u64     // Blender version that wrote the file, 405 for 4.5.
    private byAddress:    HashTable!{u64, u64}
    private byOwner:      HashTable!{DataKey, u64}
    segments:             Array!{Segment}     // Empty until a library is linked.
    private byLibraryAddress: HashTable!{DataKey, u64}     // Keyed by segment and stored address.
    private redirects:    HashTable!{u64, u64}     // Each resolved placeholder block to the data-block it stands for.
    private storage:      Array!{u8}     // Every file of the document, once a library is linked.
    private pointerBytes: u64
    private largeBlocks:  bool
}

// A block's four-byte ASCII code is independent of the file's byte order.
func blockCode(text: string)->u64
{
    var code: u64
    for byte in text
    {
        code = code << 8 | byte
    }

    return code << ((4 - text.count) * 8)
}

impl Document
{
    private mtd readHeader() fail
    {
        if not .reader.matches(0, Signature) or not .reader.has(0, 12)
        {
            fail invalidError("Blender file header is missing or truncated")
        }

        let bytes = .reader.bytes
        if bytes[7] == '_' or bytes[7] == '-'
        {
            .pointerBytes = bytes[7] == '_' ? 4 : 8
            if bytes[8] != 'v' and bytes[8] != 'V'
            {
                fail invalidError("Blender header has an invalid byte order")
            }

            .reader.bigEndian = bytes[8] == 'V'
            .reader.offset    = 12
            for index in 9 until 12
            {
                if bytes[index] < '0' or bytes[index] > '9'
                {
                    fail invalidError("Blender header has an invalid version")
                }

                .version = .version * 10 + (bytes[index] - '0')
            }

            return
        }

        if not .reader.matches(7, "17-01v") or not .reader.has(0, 17)
        {
            fail UnsupportedFormatError{"unsupported Blender file header version"}
        }

        for index in 13 until 17
        {
            if bytes[index] < '0' or bytes[index] > '9'
            {
                fail invalidError("Blender header has an invalid version")
            }

            .version = .version * 10 + (bytes[index] - '0')
        }

        .pointerBytes  = 8
        .largeBlocks   = true
        .reader.offset = 17
    }

    mtd read() fail
        where ends .blocks
        where ends .byAddress
        where ends .byOwner
        where ends .schema.byType
        where ends .schema.structures
    {
        try .readHeader()
        var dna: Block
        var sawEnd = false
        var owner  = 0_u64
        while .reader.offset < .reader.bytes.count
        {
            let code = .reader.offset
            try .reader.skip(4)
            var block = Block{code: blockCode(cast(string, .reader.bytes[code until code + 4]))}
            if .largeBlocks
            {
                block.structure = try .reader.read(4)
                block.address   = try .reader.read(8)
                block.size      = try .reader.read(8)
                block.count     = try .reader.read(8)
                if block.size > Swag.S64.Max or block.count > Swag.S64.Max
                {
                    fail invalidError("Blender block has a negative size or record count")
                }
            }
            else
            {
                block.size      = try .reader.read(4)
                block.address   = try .reader.read(.pointerBytes)
                block.structure = try .reader.read(4)
                block.count     = try .reader.read(4)
                if block.size > Swag.S32.Max or block.count > Swag.S32.Max
                {
                    fail invalidError("Blender block has a negative size or record count")
                }
            }

            block.offset = .reader.offset
            try .reader.skip(block.size)

            if block.code == #run blockCode("ENDB")
            {
                if block.size
                {
                    fail invalidError("Blender end marker contains unexpected data")
                }

                sawEnd = true
                break
            }

            if block.code == #run blockCode("DNA1")
            {
                if dna.offset
                {
                    fail invalidError("Blender file contains more than one SDNA block")
                }

                dna = block
            }

            if block.code & 0xFFFF == 0
            {
                owner = .blocks.count + 1
            }

            block.owner = owner
            if block.address
            {
                discard .byAddress.add(block.address, .blocks.count, updateValue: false)
                if block.code == #run blockCode("DATA")
                {
                    discard .byOwner.add({owner, block.address}, .blocks.count, updateValue: false)
                }
            }

            .blocks.add(block)
            if .blocks.count % 4096 == 0
            {
                try checkImportCancellation("Blender")
            }
        }

        if not sawEnd or not dna.offset
        {
            fail invalidError("Blender file is missing its SDNA block or end marker")
        }

        let block = dna
        var data  = ByteReader{bytes: .reader.bytes[block.offset until block.offset + block.size],
                               bigEndian: .reader.bigEndian}
        try .schema.read(ref data, .pointerBytes)
    }

    // The segment that holds the byte at `offset`, 0 for the main file.
    mtd const segmentOf(offset: u64)->u64
    {
        var index = .segments.count
        while index > 1 and offset < .segments[index - 1].start
        {
            index -= 1
        }

        return index ? index - 1 : 0
    }

    // The version of Blender that wrote the file holding `record`.
    mtd const versionOf(record: Record)->u64
        => .segments.isEmpty() ? .version : .segments[.segmentOf(record.offset)].version

    // The directory of the file holding `record`, relative to that of the main file.
    mtd const directoryOf(record: Record)->string
    {
        if .segments.isEmpty()
        {
            return ""
        }

        return .segments[.segmentOf(record.offset)].directory.toString()
    }

    mtd const isMainBlock(block: Block)->bool => .segments.count < 2 or block.offset < .segments[1].start

    // Adds the data-blocks of `library`, a file read on its own, after those of the document.
    mtd append(library: *Document, path: string) fail
    {
        if library.pointerBytes != .pointerBytes or library.reader.bigEndian != .reader.bigEndian
        {
            fail UnsupportedFormatError{"Blender linked library has another memory layout"}
        }

        if .segments.isEmpty()
        {
            .storage.add(.reader.bytes)
            .segments.add({version: .version})
        }

        let segment       = .segments.count
        let base          = .storage.count
        let firstBlock    = .blocks.count
        let structureBase = .schema.structures.count
        let typeBase      = .schema.byType.count
        let directory = Path.directoryName(path) orelse ""
        .segments.add({base, firstBlock, library.version, String.from(path), String.from(directory)})
        .storage.add(library.reader.bytes)
        .reader.bytes = .storage.toSlice()

        for ref structure in library.schema.structures
        {
            for ref field in structure.fields
            {
                field.typeIndex += typeBase
            }

            .schema.structures.add(#move structure)
        }

        for structure in library.schema.byType
        {
            .schema.byType.add(structure == Swag.U64.Max ? structure : structure + structureBase)
        }

        for source, index in library.blocks
        {
            var block: Block = source
            let target = firstBlock + index
            block.offset    += base
            block.structure = block.structure < library.schema.structures.count ? block.structure + structureBase : Swag.U64.Max
            block.owner     = block.owner ? block.owner + firstBlock : 0
            if block.address
            {
                discard .byLibraryAddress.add({segment, block.address}, target, updateValue: false)
                if block.code == #run blockCode("DATA")
                {
                    discard .byOwner.add({block.owner, block.address}, target, updateValue: false)
                }

                block.address = HandleBit | target
            }

            .blocks.add(block)
        }
    }

    // Makes every pointer to the placeholder block `placeholder` name the data-block `target`.
    mtd redirect(placeholder, target: u64)
    {
        discard .redirects.add(placeholder, HandleBit | target)
    }

    // Turns an address stored at `offset` into the one that names its block in the document.
    private mtd const translate(offset, owner, address: u64)->u64
    {
        if not address or .segments.isEmpty()
        {
            return address
        }

        let segment = .segmentOf(offset)
        if not segment
        {
            if not .byOwner.contains({owner, address})
            {
                if let entry = .byAddress.tryFind(address)
                {
                    if let target = .redirects.tryFind(entry.value)
                    {
                        return target.value
                    }
                }
            }

            return address
        }

        if let entry = .byOwner.tryFind({owner, address})
        {
            return HandleBit | entry.value
        }

        if let entry = .byLibraryAddress.tryFind({segment, address})
        {
            if let target = .redirects.tryFind(entry.value)
            {
                return target.value
            }

            return HandleBit | entry.value
        }

        return address | DanglingBit
    }

    mtd const blockAt(address: u64, owner = 0_u64)->maybe *const Block
        where result from .blocks
    {
        if address & HandleBit and not .segments.isEmpty()
        {
            let index = address & ~HandleBit
            if index < .blocks.count
            {
                return ref .blocks[index]
            }

            return null
        }

        if owner
        {
            if let entry = .byOwner.tryFind({owner, address})
            {
                return ref .blocks[entry.value]
            }
        }

        if let entry = .byAddress.tryFind(address)
        {
            return ref .blocks[entry.value]
        }

        return null
    }

    mtd const requireBlock(address: u64, owner = 0_u64)->Block fail
    {
        if let block = .blockAt(address, owner)
        {
            return deref block
        }

        fail invalidError("Blender data pointer does not name a stored block")
    }

    mtd const record(block: Block, type: string, index = 0_u64)->Record fail
    {
        if block.structure >= .schema.structures.count
        {
            fail invalidError("Blender block refers to an invalid SDNA type")
        }

        let structure = ref .schema.structures[block.structure]
        if structure.name != type or
           index >= block.count or
           structure.size == 0 or
           index >= block.size / structure.size
        {
            fail invalidError("Blender block does not hold its expected structure")
        }

        return {block.structure, block.offset + index * structure.size, block.owner}
    }

    mtd const field(record: Record, name: string)->Field fail
    {
        if let field = .schema.find(record.structure, name)
        {
            return deref field
        }

        let structure = .schema.structures[record.structure].name.toString()
        fail invalidError(Format.toString("Blender SDNA structure % is missing the field %", structure, name).toString())
    }

    mtd const fieldAny(record: Record, name, oldName: string)->Field fail
    {
        if let field = .schema.find(record.structure, name)
        {
            return deref field
        }

        return try .field(record, oldName)
    }

    mtd const fieldOffset(record: Record, field: Field, size: u64)->u64 fail
    {
        if field.size != size
        {
            fail invalidError(Format.toString("Blender SDNA field % has % instead of %", field.name, Format.byteSize(field.size), Format.byteSize(size)).toString())
        }

        return record.offset + field.offset
    }

    mtd const count(record: Record, name, oldName: string)->u64 fail
    {
        let field = try .fieldAny(record, name, oldName)
        let count = .reader.number(try .fieldOffset(record, field, 4), 4)
        if count > Swag.S32.Max
        {
            fail invalidError("Blender data count is negative")
        }

        return count
    }

    mtd const pointer(record: Record, field: Field)->u64 fail
    {
        if not field.isPointer
        {
            fail invalidError("Blender SDNA field does not store a pointer")
        }

        let address = .reader.number(try .fieldOffset(record, field, .pointerBytes), .pointerBytes)
        return .translate(record.offset, record.owner, address)
    }

    // The pointers of an inline array of them.
    mtd const pointersOf(record: Record, field: Field)->Array!{u64} fail
    {
        if not field.isPointer
        {
            fail invalidError("Blender SDNA field does not store pointers")
        }

        let start = try .fieldOffset(record, field, field.size)
        var result: #returntype
        for index in field.size / .pointerBytes
        {
            let address = .reader.number(start + index * .pointerBytes, .pointerBytes)
            result.add(.translate(record.offset, record.owner, address))
        }

        return result
    }

    mtd const pointerIf(record: Record, name: string)->u64 fail
    {
        if let field = .schema.find(record.structure, name)
        {
            return try .pointer(record, deref field)
        }

        return 0
    }

    mtd const numberIf(record: Record, name: string, fallback = 0_u64)->u64 fail
    {
        if let field = .schema.find(record.structure, name)
        {
            if field.isPointer or
               (field.size != 1 and
                field.size != 2 and
                field.size != 4 and
                field.size != 8)
            {
                fail invalidError("Blender integer field has an unexpected representation")
            }

            return .reader.number(record.offset + field.offset, field.size)
        }

        return fallback
    }

    mtd const floatIf(record: Record, name: string, fallback: f32)->f32 fail
    {
        if let field = .schema.find(record.structure, name)
        {
            let value = .reader.floatAt(try .fieldOffset(record, deref field, 4))
            return Math.isFinite(value) ? value : fallback
        }

        return fallback
    }

    mtd const first(record: Record, list: string)->u64 fail
    {
        let embedded = try .embedded(record, try .field(record, list))
        return try .pointer(embedded, try .field(embedded, "first"))
    }

    mtd const pointerArrayEntry(block: Block, index: u64)->u64 fail
    {
        if index >= block.size / .pointerBytes
        {
            fail invalidError("Blender pointer array is truncated")
        }

        let address = .reader.number(block.offset + index * .pointerBytes, .pointerBytes)
        return .translate(block.offset, block.owner, address)
    }

    mtd const embedded(record: Record, field: Field)->Record fail
    {
        let structure = .schema.byType[field.typeIndex]
        if field.isPointer or
           structure == Swag.U64.Max or
           .schema.structures[structure].size != field.size
        {
            fail invalidError("Blender SDNA field does not store an embedded structure")
        }

        return {structure, record.offset + field.offset, record.owner}
    }

    mtd const name(record: Record, field: Field)->String fail
    {
        if field.isPointer
        {
            fail invalidError("Blender SDNA name is not an inline string")
        }

        return .reader.name(record.offset + field.offset, field.size)
    }

    mtd const idName(record: Record)->String fail
    {
        let id    = try .embedded(record, try .field(record, "id"))
        let field = try .field(id, "name")
        if field.size < 2 or field.isPointer
        {
            fail invalidError("Blender data-block identifier is incomplete")
        }

        // Every ID name starts with its two-character data-block code.
        return .reader.name(id.offset + field.offset + 2, field.size - 2)
    }
}
