#global namespace Usd

using Core, Swag

private const CancellationSpecs = 4096_u64

// Builds a layer from the specs of a crate.
private struct CrateReader
{
    file:          CrateFile
    layer:         Layer
    specs:         Array!{u32}     // Spec of each path, `NoPrim` for none.
    firstChild:    Array!{u32}     // First child of each path with a spec, `NoPrim` for none.
    nextSibling:   Array!{u32}
    slots:         Array!{u32}     // Path of the child each token names, while its siblings are put in order.
    propertyCount: u64
    unknownTypes:  Array!{u32}     // Type codes already recorded in `Layer.ignored`.
}

// A prim or the content of a variant to read.
private struct PendingPrim
{
    path:    u32
    parent:  u32     // Prim, `NoPrim` for the root.
    set:     u32 = NoPrim     // Variant set of `parent` this is a content of, `NoPrim` for a child prim.
    variant: u32 = NoPrim     // Variant of that set.
}

func isCrate(head: [..] const u8)->bool => Utf8.startsWith(head, CrateSignature)

// Reads a crate. `identifier` is the path of the layer, for messages and anchoring.
func readCrate(bytes: [..] const u8, identifier: string, limits: ReadLimits = {})->Layer fail
{
    var reader = CrateReader{file: try CrateFile.open(bytes, limits), layer: {identifier: identifier}}
    try reader.indexSpecs()
    try reader.readPrims()
    reader.layer.decodedBytes = reader.file.charged
    return #move reader.layer
}

private impl CrateReader
{
    // Finds the spec of each path, and links the ones that share a parent.
    mtd indexSpecs() fail
    {
        let count = .file.paths.count
        try .file.charge(count * 12 + .file.tokens.count * 4)
        .specs.resize(count)
        .firstChild.resize(count)
        .nextSibling.resize(count)
        .slots.resize(.file.tokens.count)
        .specs.fill(NoPrim)
        .firstChild.fill(NoPrim)
        .nextSibling.fill(NoPrim)
        .slots.fill(NoPrim)

        var primCount = 1_u64
        for spec, index in .file.specs
        {
            if .specs[spec.path] != NoPrim
            {
                fail invalidError("USD crate has two specs for one path")
            }

            .specs[spec.path] = cast(u32, index)
            if spec.type == cast(u32, CrateSpecType.Prim) or spec.type == cast(u32, CrateSpecType.Variant)
            {
                primCount += 1
            }
        }

        // Prims are large to move, so their array does not grow while it is filled.
        .layer.prims.reserve(Math.min(primCount, .file.limits.maxValueBytes / #sizeof(Prim) + 1))

        // Linking from the last one keeps the children in the order of the paths.
        for index in reversed(count)
        {
            let path = .file.paths[index]
            if .specs[index] == NoPrim or not path.depth
            {
                continue
            }

            .nextSibling[index]      = .firstChild[path.parent]
            .firstChild[path.parent] = cast(u32, index)
        }
    }

    // Returns the fields of the spec of `path`.
    mtd fieldsOf(path: u32)->[..] const u32 fail
    {
        let sets  = .file.fieldSets.toSlice()
        let start = cast(u64, .file.specs[.specs[path]].fieldSet)
        var end   = start
        while sets[end] != CrateEndOfFieldSet
        {
            end += 1
        }

        // Specs share field sets: their length is what the work done for each one depends on.
        try .file.charge((end - start) * #sizeof(CrateField))
        return sets[start until end]
    }

    // Returns the paths of the children `names` lists, in that order, among the properties or the
    // other children of `path`. As in OpenUSD, a spec its parent does not list does not exist.
    mtd childrenOf(path: u32, names: Array!{u32}, areProperties: bool)->Array!{u32} fail
    {
        var result: #returntype
        var child = .firstChild[path]
        while child != NoPrim
        {
            if .file.paths[child].isProperty == areProperties
            {
                .slots[.file.paths[child].token] = child
            }

            child = .nextSibling[child]
        }

        // Taking a child out of its slot ignores a name listed twice.
        for name in names where .slots[name] != NoPrim
        {
            result.add(.slots[name])
            .slots[name] = NoPrim
        }

        child = .firstChild[path]
        while child != NoPrim
        {
            .slots[.file.paths[child].token] = NoPrim
            child = .nextSibling[child]
        }

        return result
    }

    mtd const specType(path: u32)->u32 => .file.specs[.specs[path]].type

    // Reads every prim from the root, parents first.
    mtd readPrims() fail
    {
        var pending: Array!{PendingPrim}
        for path, index in .file.paths where path.isDefined and not path.depth
        {
            if .specs[index] == NoPrim
            {
                fail invalidError("USD crate has no root")
            }

            if not pending.isEmpty()
            {
                fail invalidError("USD crate has two roots")
            }

            pending.add({cast(u32, index), NoPrim})
        }

        if pending.isEmpty()
        {
            fail invalidError("USD crate has no root")
        }

        while not pending.isEmpty()
        {
            try .readPrim(pending.popBack(), ref pending)
            if .layer.prims.count % CancellationSpecs == 0
            {
                try checkImportCancellation("USD")
            }
        }
    }

    // Reads one prim, and adds what it contains to `pending`.
    mtd readPrim(item: PendingPrim, pending: *Array!{PendingPrim}) fail
    {
        if .layer.prims.count >= .file.limits.maxPrims or .layer.prims.count >= NoPrim
        {
            fail limitError("USD crate exceeds the limit of % prims", .file.limits.maxPrims)
        }

        try .file.charge(#sizeof(Prim))
        let index  = cast(u32, .layer.prims.count)
        let isRoot = item.parent == NoPrim
        var prim: Prim
        prim.parent = item.parent

        // A prim that does not say what it is only adds to weaker opinions, as a variant does.
        if not isRoot
        {
            prim.specifier = .Over
        }

        if item.set != NoPrim
        {
            .layer.prims[item.parent].variantSets[item.set].variants[item.variant].prim = index
        }
        else if not isRoot
        {
            prim.name = try .file.ownText(.file.tokens[.file.paths[item.path].token])
            .layer.prims[item.parent].children.add(index)
        }

        var childNames:    Array!{u32}
        var propertyNames: Array!{u32}
        var setNames:      Array!{u32}
        for fieldIndex in try .fieldsOf(item.path)
        {
            let field = .file.fields[fieldIndex]
            let name  = .file.tokens[field.token]
            switch name
            {
            case "primChildren":
                childNames = try .file.tokenIndices(field.rep)

            case "properties":
                propertyNames = try .file.tokenIndices(field.rep)

            case "variantSetChildren":
                setNames = try .file.tokenIndices(field.rep)

            default:
                let isKnown = isRoot ? try .readRootField(name, field.rep) : try .readPrimField(ref prim, name, field.rep)
                if not isKnown
                {
                    try .readMetadata(isRoot ? ref .layer.metadata : ref prim.metadata, name, field.rep)
                }
            }

            try .reportUnknown(item.path, name)
        }

        try .readProperties(ref prim, item.path, propertyNames)
        let contents = try .readVariantSets(ref prim, index, item.path, setNames)
        .layer.prims.add(#move prim)

        // The last one added is read first.
        for content in contents.reversed()
        {
            pending.add(content)
        }

        let children = try .childrenOf(item.path, childNames, false)
        for child in children.reversed() where .specType(child) == cast(u32, CrateSpecType.Prim)
        {
            pending.add({child, index})
        }
    }

    // Reads the names of the variants of a prim, and returns their contents.
    mtd readVariantSets(prim: *Prim, index, path: u32, setNames: Array!{u32})->Array!{PendingPrim} fail
    {
        var result: #returntype
        if setNames.isEmpty()
        {
            return result
        }

        // A set is the child `{name=}` of its prim, and each of its variants the child `{name=variant}`.
        var elements: HashTable!{string, u32}
        var child = .firstChild[path]
        while child != NoPrim
        {
            let name = .file.tokens[.file.paths[child].token]
            if Utf8.startsWith(name, "{")
            {
                discard elements.add(name, child)
            }

            child = .nextSibling[child]
        }

        for setToken in setNames
        {
            let setName = .file.tokens[setToken]
            let entry   = elements.tryFind(Format.toString("{%=}", setName).toString())
            if not entry
            {
                continue
            }

            let setIndex = cast(u32, prim.variantSets.count)
            var set: VariantSet
            set.name = try .file.ownText(setName)
            for fieldIndex in try .fieldsOf(entry.value)
            {
                let field = .file.fields[fieldIndex]
                if .file.tokens[field.token] != "variantChildren"
                {
                    continue
                }

                for variantToken in try .file.tokenIndices(field.rep)
                {
                    try .file.charge(#sizeof(Variant))
                    let variantName = .file.tokens[variantToken]
                    let variantPath = elements.tryFind(Format.toString("{%=%}", setName, variantName).toString())
                    if not variantPath
                    {
                        continue
                    }

                    result.add({variantPath.value, index, setIndex, cast(u32, set.variants.count)})
                    set.variants.add(Variant{try .file.ownText(variantName)})
                }
            }

            try .file.charge(#sizeof(VariantSet))
            prim.variantSets.add(#move set)
        }

        return result
    }

    // Reads a field of the root that has a member of its own. Returns false for the others.
    mtd readRootField(name: string, rep: CrateRep)->bool fail
    {
        switch name
        {
        case "subLayers":
            let assets = try .file.texts(rep)
            .layer.subLayers.resize(Math.max(.layer.subLayers.count, assets.count))
            for asset, index in assets
            {
                .layer.subLayers[index].asset = deref asset
            }

        case "subLayerOffsets":
            let offsets = try .file.layerOffsets(rep)
            .layer.subLayers.resize(Math.max(.layer.subLayers.count, offsets.count))
            for offset, index in offsets
            {
                .layer.subLayers[index].offset = deref offset
            }

        default:
            return false
        }

        return true
    }

    // Reads a field of a prim that has a member of its own. Returns false for the others.
    mtd readPrimField(prim: *Prim, name: string, rep: CrateRep)->bool fail
    {
        switch name
        {
        case "specifier":
            if not rep.isInlined() or rep.payload() > 2
            {
                fail invalidError("USD crate prim has an unknown specifier")
            }

            prim.specifier = rep.payload() == 0 ? Specifier.Def : rep.payload() == 1 ? Specifier.Over : Specifier.Class

        case "typeName":
            prim.typeName = try .file.text(rep)

        case "apiSchemas":
            prim.apiSchemas = try .file.textListOp(rep, .TokenListOp, .Token)

        case "references":
            prim.references = try .file.referenceListOp(rep)

        case "payload":
            prim.payloads = try .file.referenceListOp(rep)

        case "inheritPaths":
            prim.inherits = try .file.textListOp(rep, .PathListOp, .Path)

        case "specializes":
            prim.specializes = try .file.textListOp(rep, .PathListOp, .Path)

        case "variantSetNames":
            prim.variantSetNames = try .file.textListOp(rep, .StringListOp, .String)

        case "variantSelection":
            prim.variantSelections = try .file.variantSelections(rep)

        case "primOrder":
            prim.childOrder = try .file.texts(rep)

        case "propertyOrder":
            prim.propertyOrder = try .file.texts(rep)

        default:
            return false
        }

        return true
    }

    // Keeps a field without a member of its own, unless its value is of a type this module ignores.
    mtd readMetadata(fields: *Array!{Field}, name: string, rep: CrateRep) fail
    {
        var value = try .file.value(rep)
        if value.type == .Invalid
        {
            return
        }

        try .file.charge(#sizeof(Field))
        var field: Field
        field.name  = try .file.ownText(name)
        field.value = #move value
        fields.add(#move field)
    }

    // Records that a value of the field `name` of `path` is of an unknown type, once for each type.
    mtd reportUnknown(path: u32, name: string) fail
    {
        let code = .file.unknownType
        .file.unknownType = NoValueType
        if code == NoValueType or .unknownTypes.contains(code)
        {
            return
        }

        .unknownTypes.add(code)
        let owner = try .file.pathText(path)
        .layer.ignored.add(Format.toString("values of the unknown type % are left out, as \"%\" of <%>", code, name, owner))
    }

    mtd readProperties(prim: *Prim, path: u32, names: Array!{u32}) fail
    {
        let children = try .childrenOf(path, names, true)
        .propertyCount += children.count
        if .propertyCount > .file.limits.maxProperties
        {
            fail limitError("USD crate exceeds the limit of % properties", .file.limits.maxProperties)
        }

        try .file.charge(children.count * #sizeof(Property))
        prim.properties.reserve(children.count)
        for child in children
        {
            let type = .specType(child)
            let isRelationship = type == cast(u32, CrateSpecType.Relationship)
            if not isRelationship and type != cast(u32, CrateSpecType.Attribute)
            {
                continue
            }

            var property: Property
            property.name = try .file.ownText(.file.tokens[.file.paths[child].token])
            property.isRelationship = isRelationship
            for fieldIndex in try .fieldsOf(child)
            {
                let field = .file.fields[fieldIndex]
                try .readPropertyField(ref property, .file.tokens[field.token], field.rep)
                try .reportUnknown(child, .file.tokens[field.token])
            }

            prim.properties.add(#move property)
        }
    }

    mtd readPropertyField(property: *Property, name: string, rep: CrateRep) fail
    {
        switch name
        {
        case "typeName":    property.typeName = try .file.text(rep)
        case "default":     property.value = try .file.value(rep)
        case "timeSamples": property.samples = try .file.timeSamples(rep)
        case "custom":      property.custom = rep.payload() != 0

        // A relationship is always uniform, which says nothing.
        case "variability": property.uniform = not property.isRelationship and rep.payload() != 0
        case "targetPaths", "connectionPaths": property.targets = try .file.textListOp(rep, .PathListOp, .Path)

        // The specs of targets and connections, which nothing here reads.
        case "targetChildren", "connectionChildren": break
        default: try .readMetadata(ref property.metadata, name, rep)
        }
    }
}
