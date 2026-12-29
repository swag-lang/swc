#global #[Swag.StrictSafety]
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

// Numbers of Blender's custom-data layer types and generic attribute types.
private const CustomFloat2Layer     = 49_u64
private const CustomLoopUvLayer     = 16_u64
private const CustomLoopNormalLayer = 41_u64
private const GenericFloat2         = 6_u64

enum AttributeKind
{
    Position
    CornerVertex
    SharpFace
    MaterialIndex
    SharpEdge
    CornerEdge
    EdgeVertices
    EdgeCrease
    VertexCrease
}

enum AttributeDomain
{
    Point  = 0
    Edge   = 1
    Face   = 2
    Corner = 3
}

// A named UV map of the mesh. The render map comes first in [[Document.uvSets]].
struct UvSet
{
    name:    String
    data:    AttributeData
    corners: Array!{u64}     // Offset of each corner for a legacy face layer, empty when `data` gives them.
}

// Normals that the file authors for its corners. `values` is `offset == 0` when there are none.
struct CustomNormals
{
    values: AttributeData
    domain: AttributeDomain
    free:   bool     // Three floats per element; otherwise Blender's two shorts per corner.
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

// Prism's renderer and Blender itself use a handful of maps per mesh.
private const MaxUvSets = 8_u64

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
                                AttributeSpec{"sharp_face", 1, .Face, 0, 50},
                                AttributeSpec{"material_index", 4, .Face, 3, 11},
                                AttributeSpec{"sharp_edge", 1, .Edge, 0, 50},
                                AttributeSpec{".corner_edge", 4, .Corner, 3, 11},
                                AttributeSpec{".edge_verts", 8, .Edge, 4, 46},
                                AttributeSpec{"crease_edge", 4, .Edge, 5, 10},
                                AttributeSpec{"crease_vert", 4, .Point, 5, 10}]
private const ColorSpecs = [AttributeSpec{"", 16, .Point, 10, 47},
                            AttributeSpec{"", 16, .Corner, 10, 47},
                            AttributeSpec{"", 4, .Point, 9, 17},
                            AttributeSpec{"", 4, .Corner, 9, 17}]

impl Document
{
    // Blender 5 uses generic attributes; Blender 4 stores the same data in custom-data layers.
    mtd const attribute(mesh: Record, kind: AttributeKind, count: u64)->AttributeData fail
    {
        return try .attributeData(mesh, AttributeSpecs[cast(u64, kind)], count)
    }

    // Returns the UV maps of a mesh, the render map first, then the others as the file stores them.
    mtd const uvSets(mesh: Record, corners: u64, scene: *Scene)->Array!{UvSet} fail
        where ends scene.ignoredExtensions
    {
        var result: #returntype
        var preferred = try .attributeName(mesh, "default_uv_map_attribute")
        if let field = .schema.find(mesh.structure, "attribute_storage")
        {
            let storage = try .embedded(mesh, deref field)
            try .genericUvSets(storage, corners, ref result)
        }

        if result.isEmpty()
        {
            let domain = try .embedded(mesh, try .fieldAny(mesh, "corner_data", "ldata"))
            try .customUvSets(domain, corners, ref result, ref preferred)
        }

        for set, index in result where preferred.count and set.name == preferred
        {
            if index
            {
                let render = result[index]
                var reordered: Array!{UvSet}
                reordered.add(render)
                for other, position in result where position != index
                {
                    reordered.add(other)
                }

                result = #move reordered
            }

            break
        }

        if result.count > MaxUvSets
        {
            scene.noteIgnored("Blender UV maps beyond the eighth")
            result.resize(MaxUvSets)
        }

        return result
    }

    // Returns the edited corner normals, in the two layouts Blender stores them.
    mtd const customNormals(mesh: Record, vertices, faces, corners: u64)->CustomNormals fail
    {
        // Normals that replace the computed ones are stored as three floats on any domain.
        let free = [AttributeSpec{"custom_normal", 12, .Point, 7, 48},
                    AttributeSpec{"custom_normal", 12, .Face, 7, 48},
                    AttributeSpec{"custom_normal", 12, .Corner, 7, 48}]
        for spec in free
        {
            let count = spec.domain == .Point ? vertices : spec.domain == .Face ? faces : corners
            let data  = try .attributeData(mesh, spec, count)
            if data.offset
            {
                return {data, spec.domain, true}
            }
        }

        // Adjustments of the computed normals are two shorts per corner. Blender before 4.5
        // keeps them in a layer of their own.
        let adjusted = [AttributeSpec{"custom_normal", 4, .Corner, 2, CustomLoopNormalLayer},
                        AttributeSpec{"", 4, .Corner, 2, CustomLoopNormalLayer}]
        for spec in adjusted
        {
            let data = try .attributeData(mesh, spec, corners)
            if data.offset
            {
                return {data, .Corner, false}
            }
        }

        return {}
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
        case .Edge:   domain = try .fieldAny(mesh, "edge_data", "edata")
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

            return try .genericValues(item, spec.size, count)

        }

        return {}
    }

    // Returns the values of one generic attribute, one `elementSize` element per `count` or a single one.
    private mtd const genericValues(item: Record, elementSize, count: u64)->AttributeData fail
    {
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
        if slots > values.size / elementSize
        {
            fail invalidError("Blender attribute data is truncated")
        }

        return AttributeData{values.offset, slots == 1 ? 0 : elementSize}
    }

    private mtd const genericUvSets(storage: Record, corners: u64, result: *Array!{UvSet}) fail
    {
        let entries = try .count(storage, "dna_attributes_num", "dna_attributes_num")
        if not entries
        {
            return
        }

        let address = try .pointer(storage, try .field(storage, "dna_attributes"))
        let block   = try .requireBlock(address, storage.owner)
        for index in entries
        {
            let item   = try .record(block, "Attribute", index)
            let domain = .reader.number(try .fieldOffset(item, try .field(item, "domain"), 1), 1)
            let type   = .reader.number(try .fieldOffset(item, try .field(item, "data_type"), 2), 2)
            if domain != cast(u64, AttributeDomain.Corner) or type != GenericFloat2
            {
                continue
            }

            let nameAddress = try .pointer(item, try .field(item, "name"))
            let nameBlock   = try .requireBlock(nameAddress, item.owner)
            let name        = .reader.name(nameBlock.offset, nameBlock.size)
            // Names that start with a dot hold editor state, such as pinned UVs.
            if name.count and name[0] != '.'
            {
                result.add({name, try .genericValues(item, 8, corners)})
            }
        }
    }

    private mtd const customUvSets(data: Record, corners: u64, result: *Array!{UvSet}, preferred: *String) fail
    {
        let entries = try .count(data, "totlayer", "totlayer")
        if not entries
        {
            return
        }

        let address = try .pointer(data, try .field(data, "layers"))
        let block   = try .requireBlock(address, data.owner)
        var first   = Swag.U64.Max
        var render  = 0_u64
        for index in entries
        {
            let layer = try .record(block, "CustomDataLayer", index)
            let type  = .reader.number(try .fieldOffset(layer, try .field(layer, "type"), 4), 4)
            if type != CustomFloat2Layer and type != CustomLoopUvLayer
            {
                continue
            }

            if first == Swag.U64.Max
            {
                // The render map is an index relative to the first layer of this type.
                first  = index
                render = .reader.number(try .fieldOffset(layer, try .field(layer, "active_rnd"), 4), 4)
            }

            let name = try .name(layer, try .field(layer, "name"))
            if name.count and name[0] != '.'
            {
                let pointer = try .pointer(layer, try .field(layer, "data"))
                let values  = try .requireBlock(pointer, layer.owner)
                let stride  = type == CustomLoopUvLayer ? .schema.structures[(try .record(values, "MLoopUV")).structure].size : 8_u64
                if stride < 8 or corners > values.size / stride
                {
                    fail invalidError("Blender UV data is truncated")
                }

                if index - first == render and not preferred.count
                {
                    deref preferred = name
                }

                result.add({name: name, data: {values.offset, stride}})
            }
        }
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
            if type != spec.oldType or
               (spec.name.count and try .name(layer, try .field(layer, "name")) != spec.name)
            {
                continue
            }

            let pointer = try .pointer(layer, try .field(layer, "data"))
            let values  = try .requireBlock(pointer, layer.owner)
            if count > values.size / spec.size
            {
                fail invalidError("Blender custom-data layer is truncated")
            }

            return AttributeData{values.offset, spec.size}
        }

        return {}
    }
}
