#global namespace ThreeMf

using Core, Core.Math

const CoreNamespace         = "http://schemas.microsoft.com/3dmanufacturing/core/2015/02"
const MaterialsNamespace    = "http://schemas.microsoft.com/3dmanufacturing/material/2015/02"
const ProductionNamespace   = "http://schemas.microsoft.com/3dmanufacturing/production/2015/06"
const TriangleSetsNamespace = "http://schemas.microsoft.com/3dmanufacturing/trianglesets/2021/07"

// An index that names no property.
const NoProperty = Swag.U32.Max

// A resource identifier that names nothing: identifiers are positive.
const NoResource = 0_u32

// Objects, property groups and textures of one model part. Each costs far more memory than the
// few bytes that declare it.
private const MaxResources = 262144_u64

private const MaxNameBytes       = 4096_u64
private const MaxPropertyLayers  = 16_u64      // Property groups one multiproperties element combines.
private const MaxConstituents    = 256_u64     // Base materials one compositematerials element mixes.
private const MaxIgnoredFeatures = 64_u64      // Names kept in [[Prism.Scene.ignoredExtensions]].

// Elements read between two checks for cancellation.
private const CancellationElements = 65536_u64

enum PropertyKind
{
    Base          // Base materials: a name and a display color, constant over a triangle.
    Colors        // One color per corner. Composite materials are mixed into colors as they are read.
    TexCoords     // One texture coordinate per corner.
    Multi         // Layers taken from other groups.
}

// How a group draws, once the importer resolved the scene material it needs.
struct Look
{
    material:     u32 = NoMaterial
    firstLayer:   u32     // First layer of a multiproperties group that shows.
    textureLayer: u32 = NoProperty     // Layer of a multiproperties group read as its texture.
    hasColors:    bool
    hasTexCoords: bool
    isResolved:   bool
}

// A resource whose members triangles name by index.
struct PropertyGroup
{
    kind:       PropertyKind
    names:      Array!{String}      // Name of each base material.
    colors:     Array!{Vector4}     // Linear color of each base material or color.
    materials:  Array!{u32}         // Scene material of each base material, created at its first use.
    texCoords:  Array!{Vector2}     // Coordinates with a top origin, as the scene stores them.
    texture:    u32                 // Identifier of the texture that `texCoords` read.
    layers:     Array!{u32}         // Identifier of the group each layer reads, bottom first.
    multiplies: Array!{bool}        // Whether each layer multiplies those below instead of covering them.
    indices:    Array!{u32}         // Property of each layer, for every member of a multiproperties group.
    look:       Look
}

impl PropertyGroup
{
    mtd const count()->u64
    {
        switch #complete .kind
        {
        case .Base, .Colors: return .colors.count
        case .TexCoords:     return .texCoords.count
        case .Multi:         return .indices.count / .layers.count
        }
    }
}

// An image a texture coordinate group reads.
struct TextureResource
{
    path:     String     // Name of the image in the package.
    sampler:  Sampler
    material: u32 = NoMaterial     // Scene material that shows the image, created at its first use.
    image:    u32 = NoImage
}

// Three vertices, with the property of each corner. `group` and `properties` are absent when
// the triangle takes the property of its object.
struct Triangle
{
    vertices:   [3] u32
    group:      u32
    properties: [3] u32
}

// Places an object, as a component of another or as an item of the build.
struct Placement
{
    path:         String     // Model part that holds the object, or empty for the one that places it.
    object:       u32
    transform:    Matrix4x4
    hasTransform: bool
}

struct Object
{
    id:          u32
    name:        String
    isHidden:    bool     // Whether the object only informs the producer, and never prints.
    isComposite: bool     // Whether `components` replaces the mesh.
    components:  Array!{Placement}
    positions:   Array!{Vector3}
    triangles:   Array!{Triangle}
    group:       u32 = NoResource     // Property group of the triangles that name none.
    property:    u32 = NoProperty
    mesh:        u32 = NoMesh     // Scene mesh, once built.
    isBuilt:     bool
    isPlacing:   bool     // Whether its components are being placed, to detect cycles.
}

private enum ResourceKind
{
    Object
    Group
    Texture
}

private struct ResourceRef
{
    kind:  ResourceKind
    index: u32
}

// One model part: its resources, and what its build places.
struct Model
{
    path:      String
    unit:      f32 = 0.001     // Size of a unit in meters.
    objects:   Array!{Object}
    groups:    Array!{PropertyGroup}
    textures:  Array!{TextureResource}
    items:     Array!{Placement}
    resources: HashTable!{u32, ResourceRef}
}

impl Model
{
    // Returns the index in `objects` of the object `id`, or fails.
    mtd const objectIndex(id: u32)->u32 fail
        => try .resourceIndex(id, .Object, "object")

    mtd groupOf(id: u32)->*PropertyGroup fail
        => ref .groups[try .resourceIndex(id, .Group, "property group")]

    mtd textureOf(id: u32)->*TextureResource fail
        => ref .textures[try .resourceIndex(id, .Texture, "texture")]

    private mtd const resourceIndex(id: u32, kind: ResourceKind, label: string)->u32 fail
    {
        let found = .resources.tryFind(id)
        if not found or found.value.kind != kind
        {
            fail invalidError("3MF model \"%\" has no % with the identifier %", .path, label, id)
        }

        return found.value.index
    }
}

// Returns the next word of a list separated by white space, and the byte after it.
func nextWord(list: string, offset: u64)->{value: string, next: u64}
{
    var start = offset
    while start < list.count and Latin1.isSpace(list[start])
    {
        start += 1
    }

    var end = start
    while end < list.count and not Latin1.isSpace(list[end])
    {
        end += 1
    }

    return {list[start until end], end}
}

// Returns the package name of a part given by its absolute path.
func partName(path: string)->string => Utf8.startsWith(path, "/") ? path[1 to] : path

// Reads one model part into a [[Prism.ThreeMf.Model]].
private struct ModelReader
{
    xml:     XmlReader
    model:   Model
    options: ImportOptions
    ignored: *Array!{String}
}

// Reads the model part `path` from its bytes.
//
// `ignored` receives what the part uses and the importer does not read. Fails when the document is
// malformed, or requires an extension the importer does not read.
func readModel(bytes: [..] const u8, path: string, options: ImportOptions, ignored: *Array!{String})->Model fail
{
    var reader = ModelReader{xml: try XmlReader.open(bytes, path), options: options, ignored: ignored}
    reader.model.path = path
    try reader.readModel()
    return #move reader.model
}

private impl ModelReader
{
    mtd readModel() fail
    {
        discard try .xml.next()
        if not .xml.isElement(CoreNamespace, "model")
        {
            fail invalidError("3MF part \"%\" is not a 3MF model", .model.path)
        }

        .model.unit = try .unitSize(.xml.attribute("unit") orelse "millimeter")
        try .checkRequiredExtensions(.xml.attribute("requiredextensions") orelse "")

        let depth = .xml.depth()
        while try .xml.nextChild(depth)
        {
            if .xml.isElement(CoreNamespace, "resources")
            {
                try .readResources()
            }
            else if .xml.isElement(CoreNamespace, "build")
            {
                try .readPlacements("item", ref .model.items)
            }
            else
            {
                .ignoreElement()
            }
        }

        // Nothing but comments can follow the root element.
        discard try .xml.next()
    }

    mtd const unitSize(name: string)->f32 fail
    {
        switch name
        {
        case "micron":     return 0.000001
        case "millimeter": return 0.001
        case "centimeter": return 0.01
        case "inch":       return 0.0254
        case "foot":       return 0.3048
        case "meter":      return 1
        }

        fail invalidError("3MF model \"%\" has the unknown unit \"%\"", .model.path, name)
    }

    mtd const checkRequiredExtensions(prefixes: string) fail
    {
        var word = nextWord(prefixes, 0)
        while word.value.count
        {
            let space = .xml.namespaceOf(word.value)
            if not space
            {
                fail invalidError("3MF model \"%\" requires the extension \"%\", whose namespace is not declared", .model.path, word.value)
            }

            switch space
            {
            case CoreNamespace, MaterialsNamespace, ProductionNamespace, TriangleSetsNamespace: break
            default: fail unsupportedError("3MF model \"%\" requires the extension \"%\", which Prism does not read", .model.path, space)
            }

            word = nextWord(prefixes, word.next)
        }
    }

    // Records the current element, which the importer skips, unless the core defines it.
    mtd ignoreElement()
    {
        switch .xml.space
        {
        case CoreNamespace, TriangleSetsNamespace, "": return
        case MaterialsNamespace: ignoreFeature(.ignored, Format.toString("%/%", MaterialsNamespace, .xml.name))
        default: ignoreFeature(.ignored, .xml.space)
        }
    }

    mtd readResources() fail
    {
        let depth = .xml.depth()
        while try .xml.nextChild(depth)
        {
            let isMaterials = .xml.space == MaterialsNamespace
            if .xml.isElement(CoreNamespace, "object")
            {
                try .readObject()
            }
            else if .xml.isElement(CoreNamespace, "basematerials")
            {
                try .readBaseMaterials()
            }
            else if isMaterials and .xml.name == "colorgroup"
            {
                try .readColors()
            }
            else if isMaterials and .xml.name == "texture2d"
            {
                try .readTexture()
            }
            else if isMaterials and .xml.name == "texture2dgroup"
            {
                try .readTexCoords()
            }
            else if isMaterials and .xml.name == "compositematerials"
            {
                try .readComposites()
            }
            else if isMaterials and .xml.name == "multiproperties"
            {
                try .readMultiProperties()
            }
            else
            {
                .ignoreElement()
            }
        }
    }

    // Returns the identifier of the current resource, which no other resource has yet.
    mtd const newId()->u32 fail
    {
        let id = try .readU32("id")
        if id == NoResource or .model.resources.contains(id)
        {
            fail invalidError("3MF model \"%\" has a resource whose identifier % is zero or already used", .model.path, id)
        }

        if .model.resources.count == MaxResources
        {
            fail limitError("3MF model \"%\" exceeds the limit of % resources", .model.path, MaxResources)
        }

        return id
    }

    // Publishes a group once it is complete, so that it cannot refer to itself.
    mtd addGroup(id: u32, group: #move PropertyGroup)
    {
        .model.resources.add(id, ResourceRef{.Group, cast(u32, .model.groups.count)})
        .model.groups.add(#move group)
    }

    mtd readObject() fail
    {
        var object: Object
        object.id       = try .newId()
        object.name     = try .readName(.xml.attribute("name") orelse "")
        object.group    = .xml.attribute("pid") ? try .readU32("pid") : NoResource
        object.property = .xml.attribute("pindex") ? try .readU32("pindex") : 0

        let type = .xml.attribute("type") orelse "model"
        switch type
        {
        case "model", "solidsupport", "support", "surface": break
        case "other": object.isHidden = true
        default:      fail invalidError("3MF object % of model \"%\" has the unknown type \"%\"", object.id, .model.path, type)
        }

        let depth = .xml.depth()
        while try .xml.nextChild(depth)
        {
            if .xml.isElement(CoreNamespace, "mesh")
            {
                try .readMesh(ref object)
            }
            else if .xml.isElement(CoreNamespace, "components")
            {
                object.isComposite = true
                try .readPlacements("component", ref object.components)
            }
            else
            {
                .ignoreElement()
            }
        }

        if object.isComposite and not object.positions.isEmpty()
        {
            fail invalidError("3MF object % of model \"%\" has both a mesh and components", object.id, .model.path)
        }

        .model.resources.add(object.id, ResourceRef{.Object, cast(u32, .model.objects.count)})
        .model.objects.add(#move object)
    }

    mtd readMesh(object: *Object) fail
    {
        let depth = .xml.depth()
        while try .xml.nextChild(depth)
        {
            if .xml.isElement(CoreNamespace, "vertices")
            {
                try .readVertices(object)
            }
            else if .xml.isElement(CoreNamespace, "triangles")
            {
                try .readTriangles(object)
            }
            else
            {
                .ignoreElement()
            }
        }
    }

    mtd readVertices(object: *Object) fail
    {
        let depth = .xml.depth()
        while try .xml.nextChild(depth)
        {
            if not .xml.isElement(CoreNamespace, "vertex")
            {
                continue
            }

            if object.positions.count == Swag.U32.Max
            {
                fail limitError("3MF object % of model \"%\" has more vertices than an index can name", object.id, .model.path)
            }

            object.positions.add({try .readF32("x"), try .readF32("y"), try .readF32("z")})
            if object.positions.count % CancellationElements == 0
            {
                try checkImportCancellation("3MF")
            }
        }
    }

    mtd readTriangles(object: *Object) fail
    {
        let depth = .xml.depth()
        while try .xml.nextChild(depth)
        {
            if not .xml.isElement(CoreNamespace, "triangle")
            {
                continue
            }

            var triangle = Triangle{vertices: [try .readU32("v1"), try .readU32("v2"), try .readU32("v3")]}
            for ref property in triangle.properties
            {
                deref property = NoProperty
            }

            // Without a first property, the triangle takes the one of its object and names no other.
            if .xml.attribute("p1")
            {
                let first = try .readU32("p1")
                triangle.group      = .xml.attribute("pid") ? try .readU32("pid") : object.group
                triangle.properties = [first,
                                       .xml.attribute("p2") ? try .readU32("p2") : first,
                                       .xml.attribute("p3") ? try .readU32("p3") : first]
            }

            object.triangles.add(triangle)
            if object.triangles.count % CancellationElements == 0
            {
                try checkImportCancellation("3MF")
            }
        }
    }

    // Reads the components of an object or the items of the build, elements named `name`.
    mtd readPlacements(name: string, placements: *Array!{Placement}) fail
    {
        let depth = .xml.depth()
        while try .xml.nextChild(depth)
        {
            if not .xml.isElement(CoreNamespace, name)
            {
                .ignoreElement()
                continue
            }

            // Each placement needs at least one node.
            if placements.count == .options.maxNodes
            {
                fail limitError("3MF scene exceeds the limit of % nodes", .options.maxNodes)
            }

            var placement: Placement
            placement.object = try .readU32("objectid")
            placement.path   = partName(.xml.attribute("path", ProductionNamespace) orelse "")
            if let transform = .xml.attribute("transform")
            {
                placement.transform    = try .parseTransform(transform)
                placement.hasTransform = true
            }

            placements.add(#move placement)
        }
    }

    // Reads the first three columns of a matrix for row vectors, the convention of
    // [[Core.Math.Matrix4x4]] too.
    mtd const parseTransform(text: string)->Matrix4x4 fail
    {
        var result = Matrix4x4.createIdentity()
        var word   = nextWord(text, 0)
        for row in 4
        {
            for column in 3
            {
                result.m[row, column] = try .parseF32(word.value, "transform")
                word = nextWord(text, word.next)
            }
        }

        if word.value.count
        {
            fail invalidError("3MF model \"%\" has a transform of more than 12 values", .model.path)
        }

        return result
    }

    mtd readBaseMaterials() fail
    {
        let id = try .newId()
        .ignoreDisplayProperties()
        var group = PropertyGroup{kind: .Base}
        let depth = .xml.depth()
        while try .xml.nextChild(depth)
        {
            if .xml.isElement(CoreNamespace, "base")
            {
                group.names.add(try .readName(.xml.attribute("name") orelse ""))
                group.colors.add(try .readColor("displaycolor"))
                group.materials.add(NoMaterial)
            }
        }

        .addGroup(id, #move group)
    }

    mtd readColors() fail
    {
        let id = try .newId()
        .ignoreDisplayProperties()
        var group = PropertyGroup{kind: .Colors}
        let depth = .xml.depth()
        while try .xml.nextChild(depth)
        {
            if .xml.isElement(MaterialsNamespace, "color")
            {
                group.colors.add(try .readColor("color"))
            }
        }

        .addGroup(id, #move group)
    }

    mtd readTexCoords() fail
    {
        let id = try .newId()
        .ignoreDisplayProperties()
        var group = PropertyGroup{kind: .TexCoords, texture: try .readU32("texid")}
        let depth = .xml.depth()
        while try .xml.nextChild(depth)
        {
            if .xml.isElement(MaterialsNamespace, "tex2coord")
            {
                // V goes up from the bottom of the image. Prism's coordinates start at the top.
                group.texCoords.add({try .readF32("u"), 1 - try .readF32("v")})
            }
        }

        .addGroup(id, #move group)
    }

    // Mixes the display colors of base materials, the only look a composite has on a screen.
    mtd readComposites() fail
    {
        let id = try .newId()
        .ignoreDisplayProperties()
        let base = try .model.groupOf(try .readU32("matid"))
        if base.kind != .Base
        {
            fail invalidError("3MF model \"%\" mixes composite materials from a group that is not of base materials", .model.path)
        }

        var constituents: Array!{Vector4}
        for index in try .parseIndices(try .requireAttribute("matindices"), "matindices", MaxConstituents)
        {
            if index >= base.count()
            {
                fail invalidError("3MF model \"%\" has a composite material that names the missing base material %", .model.path, index)
            }

            constituents.add(base.colors[index])
        }

        if constituents.isEmpty()
        {
            fail invalidError("3MF model \"%\" has composite materials without base materials", .model.path)
        }

        var group = PropertyGroup{kind: .Colors}
        let depth = .xml.depth()
        while try .xml.nextChild(depth)
        {
            if .xml.isElement(MaterialsNamespace, "composite")
            {
                group.colors.add(try .mixColors(constituents.toSlice(), try .requireAttribute("values")))
            }
        }

        .addGroup(id, #move group)
    }

    // Returns the average of `colors` weighted by the list `values`, in which missing weights are
    // zero. Weights that are all zero count as equal.
    mtd const mixColors(colors: [..] const Vector4, values: string)->Vector4 fail
    {
        var sum:    Vector4
        var plain:  Vector4
        var weight: f32
        var word = nextWord(values, 0)
        for color in colors
        {
            if word.value.count
            {
                let share = try .parseF32(word.value, "values")
                if share < 0 or share > 1
                {
                    fail invalidError("3MF model \"%\" has a composite share % outside 0 to 1", .model.path, share)
                }

                sum    += color * share
                weight += share
                word   = nextWord(values, word.next)
            }

            plain += color
        }

        return weight > 0 ? sum * (1 / weight) : plain * (1 / cast(f32, colors.count))
    }

    mtd readMultiProperties() fail
    {
        let id    = try .newId()
        var group = PropertyGroup{kind: .Multi}
        group.layers = try .parseIndices(try .requireAttribute("pids"), "pids", MaxPropertyLayers)
        if group.layers.isEmpty()
        {
            fail invalidError("3MF model \"%\" has multiproperties without layers", .model.path)
        }

        // The methods start at the second layer, and default to a mix.
        group.multiplies.resize(group.layers.count)
        let methods = .xml.attribute("blendmethods") orelse ""
        var word    = nextWord(methods, 0)
        for layer in 1 until group.layers.count
        {
            if word.value.count and word.value != "mix" and word.value != "multiply"
            {
                fail invalidError("3MF model \"%\" has the unknown blend method \"%\"", .model.path, word.value)
            }

            group.multiplies[layer] = word.value == "multiply"
            word = nextWord(methods, word.next)
        }

        let depth = .xml.depth()
        while try .xml.nextChild(depth)
        {
            if .xml.name != "multi" or (.xml.space != MaterialsNamespace and .xml.space != CoreNamespace)
            {
                continue
            }

            let indices = try .requireAttribute("pindices")
            var index   = nextWord(indices, 0)
            for group.layers.count
            {
                group.indices.add(index.value.count ? try .parseU32(index.value, "pindices") : 0)
                index = nextWord(indices, index.next)
            }
        }

        .addGroup(id, #move group)
    }

    mtd readTexture() fail
    {
        let id   = try .newId()
        let type = try .requireAttribute("contenttype")
        if type != "image/png" and type != "image/jpeg"
        {
            fail unsupportedError("3MF model \"%\" has a texture of the type \"%\", neither PNG nor JPEG", .model.path, type)
        }

        with var texture: TextureResource
        {
            .path = partName(try me.requireAttribute("path"))
            .sampler.wrapS = try me.wrapMode("tilestyleu")
            .sampler.wrapT = try me.wrapMode("tilestylev")
            if (me.xml.attribute("filter") orelse "auto") == "nearest"
            {
                .sampler.magFilter = .Nearest
                .sampler.minFilter = .Nearest
            }
        }

        .model.resources.add(id, ResourceRef{.Texture, cast(u32, .model.textures.count)})
        .model.textures.add(#move texture)
    }

    mtd const wrapMode(name: string)->TextureWrap fail
    {
        let style = .xml.attribute(name) orelse "wrap"
        switch style
        {
        case "wrap":   return .Repeat
        case "mirror": return .MirroredRepeat

        // Outside the image, `none` only differs from `clamp` by its alpha, which a texture that
        // covers nothing ignores.
        case "clamp", "none": return .ClampToEdge
        }

        fail invalidError("3MF model \"%\" has the unknown tile style \"%\"", .model.path, style)
    }

    mtd ignoreDisplayProperties()
    {
        if .xml.attribute("displaypropertiesid") or .xml.attribute("displaypropertiesid", MaterialsNamespace)
        {
            ignoreFeature(.ignored, Format.toString("%/displaypropertiesid", MaterialsNamespace))
        }
    }
}

// Attribute values of the current element.
private impl ModelReader
{
    mtd const requireAttribute(name: string)->string fail
    {
        let value = .xml.attribute(name)
        if not value
        {
            fail invalidError("3MF model \"%\" has a <%> element without the attribute %", .model.path, .xml.name, name)
        }

        return value
    }

    mtd const readName(name: string)->String fail
    {
        if name.count > MaxNameBytes
        {
            fail limitError("3MF model \"%\" has a name that exceeds the limit of % bytes", .model.path, MaxNameBytes)
        }

        return name
    }

    mtd const readU32(name: string)->u32 fail => try .parseU32(try .requireAttribute(name), name)
    mtd const readF32(name: string)->f32 fail => try .parseF32(try .requireAttribute(name), name)

    mtd const parseU32(token, name: string)->u32 fail
    {
        return catch StrConv.toU32(token)
        {
            fail invalidError("3MF model \"%\" has the invalid % \"%\" in a <%> element", .model.path, name, token, .xml.name)
        }
    }

    mtd const parseF32(token, name: string)->f32 fail
    {
        let parsed = catch StrConv.parseF32Invariant(token) orelse {0, 0, true}
        if parsed.eat != token.count or parsed.ovf or not Math.isFinite(parsed.value)
        {
            fail invalidError("3MF model \"%\" has the invalid % \"%\" in a <%> element", .model.path, name, token, .xml.name)
        }

        return parsed.value
    }

    mtd const parseIndices(list, name: string, limit: u64)->Array!{u32} fail
    {
        var result: #returntype
        var word = nextWord(list, 0)
        while word.value.count
        {
            if result.count == limit
            {
                fail limitError("3MF model \"%\" exceeds the limit of % values in %", .model.path, limit, name)
            }

            result.add(try .parseU32(word.value, name))
            word = nextWord(list, word.next)
        }

        return result
    }

    // Returns the linear value of an sRGB color written `#RRGGBB` or `#RRGGBBAA`.
    mtd const readColor(name: string)->Vector4 fail
    {
        let text     = try .requireAttribute(name)
        var channels = [0_u8, 0, 0, 255]
        var isValid  = (text.count == 7 or text.count == 9) and text[0] == '#'
        if isValid
        {
            for digit in text[1 to]
            {
                isValid = isValid and Latin1.isHexDigit(digit)
            }
        }

        if not isValid
        {
            fail invalidError("3MF model \"%\" has the invalid color \"%\"", .model.path, text)
        }

        for channel in text.count / 2
        {
            let high = hexDigitValue(text[1 + channel * 2])
            channels[channel] = (high << 4) | hexDigitValue(text[2 + channel * 2])
        }

        return Pixel.Color{r: channels[0], g: channels[1], b: channels[2], a: channels[3]}.toLinear()
    }
}

// Records once in `ignored` that the importer did not read `feature`.
func ignoreFeature(ignored: *Array!{String}, feature: string)
{
    for known in deref ignored where deref known == feature
    {
        return
    }

    if ignored.count < MaxIgnoredFeatures and feature.count <= MaxNameBytes
    {
        ignored.add(feature)
    }
}
