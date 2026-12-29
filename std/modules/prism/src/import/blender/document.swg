#global #[Swag.StrictSafety]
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

struct Document
{
    reader:               ByteReader
    schema:               Schema
    blocks:               Array!{Block}
    version:              u64     // Blender version that wrote the file, 405 for 4.5.
    private byAddress:    HashTable!{u64, u64}
    private byOwner:      HashTable!{DataKey, u64}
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

    mtd const blockAt(address: u64, owner = 0_u64)->maybe *const Block
        where result from .blocks
    {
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

        fail invalidError("Blender SDNA structure is missing a required field")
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
            fail invalidError("Blender SDNA field has an unexpected size")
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

        return .reader.number(try .fieldOffset(record, field, .pointerBytes), .pointerBytes)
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

        return .reader.number(block.offset + index * .pointerBytes, .pointerBytes)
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
