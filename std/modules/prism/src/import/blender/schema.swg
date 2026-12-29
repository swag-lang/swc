#global namespace Blender

using Core

// Blender's own names stay under a hundred bytes and its largest structure has a few hundred
// fields. Each field copies its name, and each lookup walks the fields of a structure.
private const MaxSdnaNameBytes = 256_u64
private const MaxSdnaFields    = 4096_u64

struct Field
{
    name:      String
    typeIndex: u64
    offset:    u64
    size:      u64
    isPointer: bool
}

struct Structure
{
    name:   String
    size:   u64
    fields: Array!{Field}
}

struct Schema
{
    structures: Array!{Structure}
    byType:     Array!{u64}
}

impl Schema
{
    mtd read(reader: *ByteReader, pointerBytes: u64) fail
    {
        func readNames(reader: *ByteReader)->Array!{String} fail
        {
            let count = try reader.read(4)
            if count > Swag.U16.Max + 1_u64 or count > reader.bytes.count - reader.offset
            {
                fail invalidError("Blender SDNA string table exceeds its block")
            }

            var result: #returntype
            result.reserve(count)
            for index in count
            {
                var name = try reader.text()
                if name.length > MaxSdnaNameBytes
                {
                    fail limitError("Blender SDNA name is too long")
                }

                result.add(#move name)
                if index % 4096 == 0
                {
                    try checkImportCancellation("Blender")
                }
            }

            try reader.skip((4 - reader.offset % 4) % 4)
            return result
        }

        try reader.consumeMagic("SDNA")
        try reader.consumeMagic("NAME")
        let names = try readNames(reader)
        try reader.consumeMagic("TYPE")
        let types = try readNames(reader)
        try reader.consumeMagic("TLEN")
        var sizes: Array!{u64}
        sizes.reserve(types.count)
        for _ in types.count
        {
            sizes.add(try reader.read(2))
        }

        try reader.skip((4 - reader.offset % 4) % 4)
        try reader.consumeMagic("STRC")
        let structureCount = try reader.read(4)
        if structureCount > types.count or structureCount > (reader.bytes.count - reader.offset) / 4
        {
            fail invalidError("Blender SDNA structure count exceeds its table")
        }

        .byType.resize(types.count)
        .byType.fill(Swag.U64.Max)
        .structures.reserve(structureCount)
        for structureIndex in structureCount
        {
            let typeIndex  = try reader.read(2)
            let fieldCount = try reader.read(2)
            if typeIndex >= types.count or
               .byType[typeIndex] != Swag.U64.Max or
               fieldCount > (reader.bytes.count - reader.offset) / 4
            {
                fail invalidError("Blender SDNA structure has an invalid type or field count")
            }

            if fieldCount > MaxSdnaFields
            {
                fail limitError("Blender SDNA structure has too many fields")
            }

            .byType[typeIndex] = structureIndex
            var structure = Structure{name: types[typeIndex], size: sizes[typeIndex]}
            structure.fields.reserve(fieldCount)
            var offset = 0_u64
            for _ in fieldCount
            {
                let fieldType = try reader.read(2)
                let nameIndex = try reader.read(2)
                if fieldType >= types.count or nameIndex >= names.count
                {
                    fail invalidError("Blender SDNA field refers to an invalid type or name")
                }

                let name  = names[nameIndex].toString()
                var field = try parseField(name, fieldType, sizes[fieldType], pointerBytes)
                if field.size > structure.size - offset
                {
                    fail invalidError("Blender SDNA field exceeds its structure size")
                }

                field.offset = offset
                offset       += field.size
                structure.fields.add(#move field)
            }

            if offset != structure.size
            {
                fail invalidError("Blender SDNA fields do not cover the declared structure size")
            }

            .structures.add(#move structure)
            if structureIndex % 256 == 0
            {
                try checkImportCancellation("Blender")
            }
        }
    }

    mtd const find(structure: u64, name: string)->maybe *const Field
        where result from .structures
    {
        for ref field in .structures[structure].fields where field.name == name
        {
            return field
        }

        return null
    }
}

// SDNA includes explicit padding fields. Array dimensions multiply the element size, and
// pointers in the stored layout use the pointer width of the writing Blender executable.
private func parseField(name: string, typeIndex, typeSize, pointerBytes: u64)->Field fail
{
    var start     = 0_u64
    var isPointer = false
    while start < name.count and (name[start] == '*' or name[start] == '(')
    {
        isPointer = isPointer or name[start] == '*'
        start     += 1
    }

    var end = start
    while end < name.count and name[end] != '[' and name[end] != ')'
    {
        end += 1
    }

    let identifier = name[start until end]
    var size       = isPointer ? pointerBytes : typeSize
    while end < name.count and name[end] == '['
    {
        end += 1
        let first    = end
        var elements = 0_u64
        while end < name.count and name[end] >= '0' and name[end] <= '9'
        {
            if elements > Swag.U16.Max / 10
            {
                fail invalidError("Blender SDNA array dimension is too large")
            }

            elements = elements * 10 + cast(u64, name[end] - '0')
            end      += 1
        }

        if end == first or
           end == name.count or
           name[end] != ']' or
           (elements > 0 and size > Swag.U16.Max / elements)
        {
            fail invalidError("Blender SDNA contains an invalid array dimension")
        }

        size *= elements
        end  += 1
    }

    return {name: String.from(identifier), typeIndex: typeIndex, size: size, isPointer: isPointer}
}
