#global namespace Blender

using Core, Core.Math

struct AttributeData
{
    offset: u64
    stride: u64
}

impl AttributeData
{
    #[Swag.Inline]
    mtd const at(index: u64)->u64 => .offset + index * .stride
}

enum AttributeKind
{
    Position
    CornerVertex
    Uv
    SharpFace
    MaterialIndex
}

private enum AttributeDomain
{
    Point  = 0
    Face   = 2
    Corner = 3
}

struct ColorAttribute
{
    data:     AttributeData
    isCorner: bool
    isByte:   bool
}

impl ColorAttribute
{
    mtd const read(reader: *const ByteReader, vertex, corner: u64)->Vector4 fail
    {
        let offset = .data.at(.isCorner ? corner : vertex)
        if .isByte
        {
            let bytes = reader.bytes
            return Pixel.Color{r: bytes[offset], g: bytes[offset + 1],
                               b: bytes[offset + 2], a: bytes[offset + 3]}.toLinear()
        }

        let color = Vector4{reader.floatAt(offset), reader.floatAt(offset + 4),
                            reader.floatAt(offset + 8), reader.floatAt(offset + 12)}
        if not color.isFinite()
        {
            fail invalidError("Blender color attribute value is not finite")
        }

        return color
    }
}

private struct AttributeSpec
{
    name:    string
    size:    u64
    domain:  AttributeDomain
    type:    u64
    oldType: u64
}

private const AttributeSpecs = [AttributeSpec{"position", 12, .Point, 7, 48},
                                AttributeSpec{".corner_vert", 4, .Corner, 3, 11},
                                AttributeSpec{"", 8, .Corner, 6, 49},
                                AttributeSpec{"sharp_face", 1, .Face, 0, 50},
                                AttributeSpec{"material_index", 4, .Face, 3, 11}]
private const ColorSpecs = [AttributeSpec{"", 16, .Point, 10, 47},
                            AttributeSpec{"", 16, .Corner, 10, 47},
                            AttributeSpec{"", 4, .Point, 9, 17},
                            AttributeSpec{"", 4, .Corner, 9, 17}]

impl Document
{
    // Blender 5 uses generic attributes; Blender 4 stores the same data in custom-data layers.
    mtd const attribute(mesh: Record, kind: AttributeKind, count: u64)->AttributeData fail
    {
        let spec = AttributeSpecs[cast(u64, kind)]
        if kind == .Uv
        {
            let name = try .attributeName(mesh, "default_uv_map_attribute")
            if name.count
            {
                var preferred: AttributeSpec = spec
                preferred.name = name.toString()
                let data = try .attributeData(mesh, preferred, count)
                if data.offset
                {
                    return data
                }
            }
        }

        return try .attributeData(mesh, spec, count)
    }

    mtd const colorAttribute(mesh: Record, vertices, corners: u64)->ColorAttribute fail
    {
        // Prefer Blender's render color over the color selected for editing.
        for nameField in ["default_color_attribute", "active_color_attribute"]
        {
            let name = try .attributeName(mesh, nameField)
            if name.count
            {
                let preferred = try .colorNamed(mesh, name.toString(), vertices, corners)
                if preferred.data.offset
                {
                    return preferred
                }
            }
        }

        return try .colorNamed(mesh, "", vertices, corners)
    }

    private mtd const colorNamed(mesh: Record, name: string, vertices, corners: u64)->ColorAttribute fail
    {
        for original in ColorSpecs
        {
            var spec: AttributeSpec = original
            spec.name = name
            let isCorner = spec.domain == .Corner
            let data     = try .attributeData(mesh, spec, isCorner ? corners : vertices)
            if data.offset
            {
                return {data: data, isCorner: isCorner, isByte: spec.size == 4}
            }
        }

        return {}
    }

    private mtd const attributeName(mesh: Record, name: string)->String fail
    {
        if let field = .schema.find(mesh.structure, name)
        {
            let address = try .pointer(mesh, deref field)
            if address
            {
                let block = try .requireBlock(address, mesh.owner)
                return .reader.name(block.offset, block.size)
            }
        }

        return {}
    }

    private mtd const attributeData(mesh: Record, spec: AttributeSpec, count: u64)->AttributeData fail
    {
        if let field = .schema.find(mesh.structure, "attribute_storage")
        {
            let storage = try .embedded(mesh, deref field)
            let data    = try .genericAttribute(storage, spec, count)
            if data.offset
            {
                return data
            }
        }

        var domain: Field
        switch spec.domain
        {
        case .Point:  domain = try .fieldAny(mesh, "vert_data", "vdata")
        case .Face:   domain = try .fieldAny(mesh, "face_data", "pdata")
        case .Corner: domain = try .fieldAny(mesh, "corner_data", "ldata")
        }

        return try .customAttribute(try .embedded(mesh, domain), spec, count)
    }

    private mtd const genericAttribute(storage: Record, spec: AttributeSpec, count: u64)->AttributeData fail
    {
        let entries = try .count(storage, "dna_attributes_num", "dna_attributes_num")
        if not entries
        {
            return {}
        }

        let address = try .pointer(storage, try .field(storage, "dna_attributes"))
        let block   = try .requireBlock(address, storage.owner)
        for index in entries
        {
            let item   = try .record(block, "Attribute", index)
            let domain = .reader.number(try .fieldOffset(item, try .field(item, "domain"), 1), 1)
            let type   = .reader.number(try .fieldOffset(item, try .field(item, "data_type"), 2), 2)
            if domain != cast(u64, spec.domain) or type != spec.type
            {
                continue
            }

            if spec.name.count
            {
                let nameAddress = try .pointer(item, try .field(item, "name"))
                let name        = try .requireBlock(nameAddress, item.owner)
                if name.size <= spec.name.count or
                   not .reader.matches(name.offset, spec.name) or
                   .reader.bytes[name.offset + spec.name.count] != 0
                {
                    continue
                }
            }

            let storageType = .reader.number(try .fieldOffset(item, try .field(item, "storage_type"), 1), 1)
            let dataAddress = try .pointer(item, try .field(item, "data"))
            let dataBlock   = try .requireBlock(dataAddress, item.owner)
            var slots       = count
            var data: Record
            switch storageType
            {
            case 0:
                data = try .record(dataBlock, "AttributeArray")
                let stored = .reader.number(try .fieldOffset(data, try .field(data, "size"), 8), 8)
                if stored != count
                {
                    fail invalidError("Blender attribute count does not match its mesh domain")
                }

                if let field = .schema.find(data.structure, "is_single")
                {
                    if .reader.number(try .fieldOffset(data, deref field, 1), 1)
                    {
                        // Some writers duplicate a constant across a full array for older Blender.
                        slots = 1
                    }
                }

            case 1:
                data  = try .record(dataBlock, "AttributeSingle")
                slots = 1

            default:
                fail invalidError("Blender attribute has an invalid storage type")
            }

            let pointer = try .pointer(data, try .field(data, "data"))
            let values  = try .requireBlock(pointer, data.owner)
            if slots > values.size / spec.size
            {
                fail invalidError("Blender attribute data is truncated")
            }

            return AttributeData{values.offset, slots == 1 ? 0 : spec.size}
        }

        return {}
    }

    private mtd const customAttribute(data: Record, spec: AttributeSpec, count: u64)->AttributeData fail
    {
        let entries = try .count(data, "totlayer", "totlayer")
        if not entries
        {
            return {}
        }

        let address = try .pointer(data, try .field(data, "layers"))
        let block   = try .requireBlock(address, data.owner)
        for index in entries
        {
            let layer      = try .record(block, "CustomDataLayer", index)
            let type       = .reader.number(try .fieldOffset(layer, try .field(layer, "type"), 4), 4)
            let isLegacyUv = spec.oldType == 49 and type == 16
            if (type != spec.oldType and not isLegacyUv) or
               (spec.name.count and try .name(layer, try .field(layer, "name")) != spec.name)
            {
                continue
            }

            let pointer = try .pointer(layer, try .field(layer, "data"))
            let values  = try .requireBlock(pointer, layer.owner)
            let stride  = isLegacyUv ? .schema.structures[(try .record(values, "MLoopUV")).structure].size
                          : spec.size
            if stride < spec.size or count > values.size / stride
            {
                fail invalidError("Blender custom-data layer is truncated")
            }

            if spec.oldType != 49
            {
                return AttributeData{values.offset, stride}
            }

            // The render map is an index relative to the first layer of this type.
            let active = .reader.number(try .fieldOffset(layer, try .field(layer, "active_rnd"), 4), 4)
            if active and active < entries - index
            {
                let selected     = try .record(block, "CustomDataLayer", index + active)
                let selectedType = .reader.number(try .fieldOffset(selected, try .field(selected, "type"), 4), 4)
                if selectedType == type
                {
                    let selectedAddress = try .pointer(selected, try .field(selected, "data"))
                    let selectedValues  = try .requireBlock(selectedAddress, selected.owner)
                    if count > selectedValues.size / stride
                    {
                        fail invalidError("Blender UV data is truncated")
                    }

                    return AttributeData{selectedValues.offset, stride}
                }
            }

            return AttributeData{values.offset, stride}
        }

        return {}
    }
}
