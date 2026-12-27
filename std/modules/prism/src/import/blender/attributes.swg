#global namespace Blender

using Core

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
}

private struct AttributeSpec
{
    name:    string
    size:    u64
    domain:  u64
    type:    u64
    oldType: u64
}

private const AttributeSpecs = [AttributeSpec{"position", 12, 0, 7, 48},
                                AttributeSpec{".corner_vert", 4, 3, 3, 11},
                                AttributeSpec{"", 8, 3, 6, 49}]

impl Document
{
    // Blender 5 uses generic attributes; Blender 4 stores the same data in custom-data layers.
    mtd const attribute(mesh: Record, kind: AttributeKind, count: u64)->AttributeData fail
    {
        let spec = AttributeSpecs[cast(u64, kind)]
        if let field = .schema.find(mesh.structure, "attribute_storage")
        {
            let storage = try .embedded(mesh, deref field)
            if kind == .Uv
            {
                if let nameField = .schema.find(mesh.structure, "default_uv_map_attribute")
                {
                    let address = try .pointer(mesh, deref nameField)
                    if address
                    {
                        let block = try .requireBlock(address, mesh.owner)
                        let name  = .reader.name(block.offset, block.size)
                        if name.count
                        {
                            var preferred = spec
                            preferred.name = name.toString()
                            let data = try .genericAttribute(storage, preferred, count)
                            if data.offset
                            {
                                return data
                            }
                        }
                    }
                }
            }

            let data = try .genericAttribute(storage, spec, count)
            if data.offset
            {
                return data
            }
        }

        let domain = spec.domain == 0 ? try .fieldAny(mesh, "vert_data", "vdata")
                     : try .fieldAny(mesh, "corner_data", "ldata")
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
            if domain != spec.domain or type != spec.type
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
