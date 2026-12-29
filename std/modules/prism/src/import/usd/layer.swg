#global #[Swag.StrictSafety]
#global namespace Usd

using Core

// How a prim specification contributes to the prim of its path.
enum Specifier: u8
{
    Def
    Over
    Class
}

// An edit of a list that composition applies over the weaker opinions.
//
// An explicit list replaces them. Otherwise `deleted` items leave, then `added` ones join at the
// end when absent, `prepended` ones move to the front and `appended` ones to the back, and
// `ordered` reorders what is there.
struct ListOp!{T}
{
    isExplicit: bool
    explicit:   Array!{T}
    added:      Array!{T}
    prepended:  Array!{T}
    appended:   Array!{T}
    deleted:    Array!{T}
    ordered:    Array!{T}
}

impl ListOp
{
    // Reports whether the list op says nothing. An explicit empty list says something.
    mtd const isEmpty()->bool => not .isExplicit and
                                 .added.isEmpty() and
                                 .prepended.isEmpty() and
                                 .appended.isEmpty() and
                                 .deleted.isEmpty() and
                                 .ordered.isEmpty()
}

// Maps the time codes of a referenced layer: `outer = inner * scale + offset`.
struct LayerOffset
{
    offset: f64
    scale:  f64 = 1
}

// A reference or a payload arc.
struct Reference
{
    asset:      String     // Asset path as authored, empty for an arc inside the same layer stack.
    primPath:   String     // Absolute path of the target prim, empty for the default prim.
    offset:     LayerOffset
    customData: Array!{DictionaryEntry}
}

struct SubLayer
{
    asset:  String
    offset: LayerOffset
}

struct VariantSelection
{
    variantSet: String
    variant:    String     // Empty to select nothing.
}

// One variant of a set: its content is a prim of the layer, which no `children` list names.
struct Variant
{
    name: String
    prim: u32 = NoPrim
}

struct VariantSet
{
    name:     String
    variants: Array!{Variant}
}

// An attribute or a relationship of a prim.
struct Property
{
    name:           String     // Full name with its namespaces, such as `primvars:st`.
    typeName:       String     // USDA type of an attribute, role included, such as `point3f[]`; empty for a relationship.
    isRelationship: bool
    custom:         bool
    uniform:        bool                // Whether the attribute is declared `uniform`, so it cannot vary in time.
    value:          Value               // Default value; `Invalid` when none is authored, `ValueBlock` for `None`.
    samples:        TimeSamples         // Time samples, empty when none are authored.
    targets:        ListOp!{String}     // Targets of a relationship, or connections of an attribute, as absolute paths.
    metadata:       Array!{Field}       // Every other field, such as `interpolation` or `colorSpace`.
}

// A prim specification of a layer. The first prim of a layer is its root, `/`, without a name.
struct Prim
{
    name:              String
    typeName:          String     // Schema, such as `Mesh`; empty when not authored.
    specifier:         Specifier = .Def
    parent:            u32       = NoPrim     // Enclosing prim. For the content of a variant, the prim that owns the variant set.
    children:          Array!{u32}            // Child prims in authored order.
    properties:        Array!{Property}
    metadata:          Array!{Field}     // Fields with no member of their own here, such as `kind`, `active`, `instanceable`, `hidden`.
    apiSchemas:        ListOp!{String}
    references:        ListOp!{Reference}
    payloads:          ListOp!{Reference}
    inherits:          ListOp!{String}
    specializes:       ListOp!{String}
    variantSetNames:   ListOp!{String}
    variantSelections: Array!{VariantSelection}
    variantSets:       Array!{VariantSet}
    childOrder:        Array!{String}     // `reorder nameChildren`.
    propertyOrder:     Array!{String}     // `reorder properties`.

    // Only in a composed layer: the prim whose subtree this instance shares. An instance has its
    // own properties and no children; its descendants are those of the prototype.
    prototype: u32 = NoPrim
}

// One USD layer in memory, whichever file format it comes from.
//
// A composed stage is a layer too: composition resolves every arc and leaves plain `Def` prims.
struct Layer
{
    identifier: String            // Asset path the layer was read from, for messages and anchoring.
    metadata:   Array!{Field}     // Layer metadata: `defaultPrim`, `upAxis`, `metersPerUnit`, `timeCodesPerSecond`, `doc`...
    subLayers:  Array!{SubLayer}
    ignored:    Array!{String}     // What its reader left out, one message each.
    prims:      Array!{Prim}       // Every prim specification, parents before children; `prims[0]` is the root.
    decodedBytes: u64              // What its reader decoded, against `ReadLimits.maxValueBytes`.
}

// Bounds what a reader builds, so a hostile file cannot exhaust memory.
struct ReadLimits
{
    maxPrims:      u64 = 4 * 1024 * 1024            // Prim specifications.
    maxProperties: u64 = 32 * 1024 * 1024           // Properties over all prims.
    maxValueBytes: u64 = 2 * 1024 * 1024 * 1024     // Decoded bytes over all values.
    maxDepth:      u32 = 256     // Nesting of prims, dictionaries and variants.
}

impl ReadLimits
{
    // Returns the limits of an import.
    //
    // Every prim with a place in the scene is a node, but materials, shaders, subsets and the
    // variants that are not selected are prims too: 16 for each allowed node, and 65536 more, are
    // far beyond what authored scenes hold. A prim has 8 properties on average. Values are the
    // bytes of the files once decoded, which compression divides by less than 4, and 64 MB more.
    func ofImport(options: ImportOptions)->ReadLimits
    {
        const BasePrims      = 65536_u64
        const BaseValueBytes = 64_u64 * 1024 * 1024

        // The limits of the options have no maximum.
        func scale(count, factor, base: u64)->u64
        {
            return count > (Swag.U64.Max - base) / factor ? Swag.U64.Max : count * factor + base
        }

        var result: #returntype
        result.maxPrims      = scale(options.maxNodes, 16, BasePrims)
        result.maxProperties = scale(result.maxPrims, 8, 0)
        result.maxValueBytes = scale(options.maxInputBytes, 4, BaseValueBytes)
        return result
    }
}

func findField(fields: [..] const Field, name: string)->maybe *const Value
    where result from fields
{
    for ref field in fields where field.name == name
    {
        return ref field.value
    }

    return null
}

impl Layer
{
    func create(identifier: string = "")->Layer
    {
        var result: #returntype
        result.identifier = identifier
        result.prims.add(Prim{})
        return result
    }

    mtd const field(name: string)->maybe *const Value => findField(.metadata.toSlice(), name)

    // Appends a prim under `parent` and returns its index.
    mtd addPrim(parent: u32, name, typeName: string, specifier: Specifier = .Def)->u32
        where ends .prims
    {
        let index = cast(u32, .prims.count)
        var prim: Prim
        prim.name      = name
        prim.typeName  = typeName
        prim.specifier = specifier
        prim.parent    = parent
        .prims.add(#move prim)
        .prims[parent].children.add(index)
        return index
    }

    // Returns the absolute path of prim `index`, with `{set=variant}` for the content of a variant.
    mtd const pathOf(index: u32)->String
    {
        if index == 0 or index >= .prims.count
        {
            return "/"
        }

        let parent = .prims[index].parent
        for ref set in .prims[parent].variantSets
        {
            for ref variant in set.variants where variant.prim == index
            {
                var owner = .pathOf(parent)
                for part in ["{", set.name.toString(), "=", variant.name.toString(), "}"]
                {
                    owner += part
                }

                return owner
            }
        }

        var result = parent ? .pathOf(parent) : String{}
        if not result.endsWith("}")
        {
            result += "/"
        }

        result += .prims[index].name
        return result
    }

    // Returns the prim at the absolute path `path`, or `NoPrim`. Variant contents are not searched.
    mtd const findPrim(path: string)->u32
    {
        var current = 0_u32
        var start   = 1_u64
        for end in 1 to path.count
        {
            if end != path.count and path[end] != '/'
            {
                continue
            }

            if end == start
            {
                return path == "/" ? 0 : NoPrim
            }

            var next = NoPrim
            for child in .prims[current].children where .prims[child].name == path[start until end]
            {
                next = child
                break
            }

            if next == NoPrim
            {
                return NoPrim
            }

            current = next
            start   = end + 1
        }

        return path.count ? current : NoPrim
    }
}

impl Prim
{
    mtd const property(name: string)->maybe *const Property
    {
        for ref property in .properties where property.name == name
        {
            return property
        }

        return null
    }

    mtd const field(name: string)->maybe *const Value => findField(.metadata.toSlice(), name)

    // Appends an attribute holding `value`.
    mtd addAttribute(name, typeName: string, value: Value, uniform = false)
        where ends .properties
    {
        var property: Property
        property.name     = name
        property.typeName = typeName
        property.uniform  = uniform
        property.value    = value
        .properties.add(#move property)
    }
}

func invalidError(format: string, values: ...)->Errors.InvalidFormatError
    where result from nothing
{
    return Errors.InvalidFormatError{Errors.mkString(Format.toString(format, values))}
}

func unsupportedError(format: string, values: ...)->Errors.UnsupportedFormatError
    where result from nothing
{
    return Errors.UnsupportedFormatError{Errors.mkString(Format.toString(format, values))}
}

func limitError(format: string, values: ...)->Errors.OverflowError
    where result from nothing
{
    return Errors.OverflowError{Errors.mkString(Format.toString(format, values))}
}
