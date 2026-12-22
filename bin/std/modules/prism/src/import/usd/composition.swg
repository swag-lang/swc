#global namespace Usd

using Core

// Steps that the value clips of a stage can take: each clip of each prim, and each sample.
private const MaxClipWork = 1_u64 << 28

// Prims composed between two checks for cancellation.
private const CancellationPrims = 256_u64

// A composed stage.
struct Composition
{
    layer:    Layer     // Plain prims without any arc, only the ones that are defined and active.
    missing:  Array!{String}     // What the stage does without, one message each: unreadable layers, missing prims, cycles.
    variants: Array!{MaterialVariant}     // Its other looks, from the variant sets that only choose materials.
}

// Reads a layer in any format, recognized by its content.
//
// `identifier` is the path of the file. A package stands for its first layer, whose identifier
// becomes `model.usdz[root.usdc]`.
func readLayer(bytes: [..] const u8, identifier: string, limits: ReadLimits = {})->Layer fail
{
    if not isPackage(bytes)
    {
        return isCrate(bytes) ? try readCrate(bytes, identifier, limits) : try readText(bytes, identifier, limits)
    }

    let package = try Package.open(bytes)
    let name    = package.defaultLayer()
    let content = unwrap try package.read(name)
    if isPackage(content)
    {
        fail unsupportedError("USD package \"%\" has another package as its first file", identifier)
    }

    return try readLayer(content, String.join(identifier, "[", name, "]"), limits)
}

// Resolves every composition arc of the layer `root` and returns the stage it describes.
//
// `root.identifier` is the path of the layer relative to the directory `source` serves, which is
// its file name for a document read from a file, and its path in the package for the first layer of
// one. The asset paths of the result are relative to that directory too.
//
// Opinions combine from the strongest to the weakest: the layer and its sublayers, inherited
// classes, variants, references, payloads, then specialized classes. Payloads are always loaded.
// A layer or a prim that an arc cannot reach is left out and listed in `Composition.missing`.
//
// Instances of the same content share the prims of the first one through [[Prim.prototype]].
func compose(root: Layer, source: IAssetSource, limits: ReadLimits = {})->Composition fail
{
    if root.prims.isEmpty()
    {
        fail invalidError("USD layer \"%\" has no root prim", root.identifier)
    }

    var layers   = LayerSet.create(ref root, source, limits)
    var composer = Composer{layers: ref layers, indexer: Indexer.create(ref layers), limits: limits}
    let stack    = try layers.stackOf(0)
    composer.stage = Layer.create(root.identifier)
    for message in root.ignored
    {
        layers.report("layer \"%\": %", root.identifier, deref message)
    }

    // The composed prims are already where relocates move them.
    for ref field in root.metadata where field.name != "layerRelocates"
    {
        composer.stage.metadata.add(Field{field.name, try composer.resolveValue(field.value, Opinion{variables: layers.stacks[stack].variables})})
    }

    let index = composer.indexer.rootIndex(stack)
    try composer.composeChildren(ref index, 0, 0)

    var variants: Array!{MaterialVariant}
    for ref choice in composer.indexer.choices where not choice.isDefault
    {
        if (variants.count + 1) * composer.stage.prims.count > limits.maxPrims
        {
            layers.report("USD material variants beyond the first %", variants.count)
            break
        }

        var other = Composer{layers: ref layers, indexer: Indexer.create(ref layers), limits: limits, readsLook: true}
        other.stage = Layer.create()
        other.indexer.forced = deref choice
        try other.composeChildren(ref index, 0, 0)

        // Two sets can have variants of one name.
        var name = choice.name
        for ref known in variants where known.name == name
        {
            name = String.join(choice.variantSet, ":", choice.name)
            break
        }

        variants.add(MaterialVariant{name, changedBindings(ref composer.stage, ref other.stage)})
    }

    return {#move composer.stage, #move layers.missing, #move variants}
}

// The specification of a prim in one layer, seen from the stage.
private struct Opinion
{
    layer:      u32     // Index in `LayerSet`.
    prim:       u32
    rootMap:    u32     // Index in `Indexer.maps`.
    variables:  u32     // Index in `LayerSet.variableSets`.
    offset:     LayerOffset
    order:      u32      // Place of its site among those of the prim, in the order of strength.
    stackLayer: u32      // Index in the layers of the site.
    isDirect:   bool     // Whether it comes from a class that the prim itself inherits, and not a prim around it.
}

// Every specification of one property, chained from the strongest to the weakest.
private struct PropertyOpinion
{
    opinion:  u64
    property: u64
    next:     u64 = Swag.U64.Max
}

// The opinions of one property, as indices in the array of links.
private struct PropertyChain
{
    first: u64
    last:  u64
}

#[Swag.NoCopy]
private struct Composer
{
    layers:        *LayerSet
    indexer:       Indexer
    limits:        ReadLimits
    stage:         Layer
    prototypes:    HashTable!{String, u32}     // First instance of each content.
    propertyCount: u64
    valueBytes:    u64
    clipSets:      Array!{ClipSet}       // Value clips of the prims around the current one.
    primClips:     Array!{PrimClips}     // What they give the current prim, strongest first.
    clipWork:      u64
    readsLook:     bool     // Whether only the properties that choose materials matter.
}

private impl Composer
{
    mtd const primOf(opinion: Opinion)->*const Prim => ref .layers.layer(opinion.layer).prims[opinion.prim]

    // Returns the specifications of the sites of `index`, strongest first.
    mtd const opinionsOf(index: *const PrimIndex)->Array!{Opinion}
    {
        var result: #returntype
        for position, order in index.strengthOrder()
        {
            let node = ref index.nodes[position]
            if node.specs.isEmpty()
            {
                continue
            }

            let stack = ref .layers.stacks[node.stack]
            var class = position
            while class != NoIndexNode and index.nodes[class].kind != .Inherit
            {
                class = index.nodes[class].parent
            }

            let isDirect = class != NoIndexNode and index.nodes[class].below == 0
            for ref spec in node.specs
            {
                let source = ref stack.layers[spec.stackLayer]
                result.add(Opinion{layer: source.layer,
                                   prim: spec.prim,
                                   rootMap: node.rootMap,
                                   variables: stack.variables,
                                   offset: composeOffsets(node.offset, source.offset),
                                   order: cast(u32, order),
                                   stackLayer: spec.stackLayer,
                                   isDirect: isDirect})
            }
        }

        return result
    }

    // Composes the prims under `parent`, the prim of the stage that `index` describes.
    mtd composeChildren(index: *const PrimIndex, parent, depth: u32) fail
    {
        if depth >= .limits.maxDepth
        {
            fail limitError("USD prim <%> is nested too deep", index.nodes[0].path)
        }

        // The weakest site gives the first children.
        var names: Array!{String}
        var seen:  HashSet!{String}
        let order = index.strengthOrder()

        // The moves around a site that nothing contributes to any more have no effect.
        var isLive: Array!{bool}
        isLive.resize(index.nodes.count)
        for step in index.nodes.count
        {
            let position = index.nodes.count - 1 - step
            let node     = ref index.nodes[position]
            isLive[position] = isLive[position] or node.below == 0 or not node.specs.isEmpty()
            if isLive[position] and position != 0
            {
                isLive[node.parent] = true
            }
        }

        for step in order.count
        {
            let position = order[order.count - 1 - step]
            let node     = ref index.nodes[position]
            if not index.isShared.isEmpty() and not index.isShared[position]
            {
                continue
            }

            let isMoving = isLive[position] and not node.isVariant
            if isMoving
            {
                .moveChildren(deref node, ref names, ref seen)
                .addMovedChildren(deref node, ref names, ref seen)
            }

            for reverse in node.specs.count
            {
                let spec  = node.specs[node.specs.count - 1 - reverse]
                let layer = .layers.layer(.layers.stacks[node.stack].layers[spec.stackLayer].layer)
                for child in layer.prims[spec.prim].children
                {
                    let name = ref layer.prims[child].name
                    if not seen.contains(deref name)
                    {
                        seen.add(deref name)
                        names.add(deref name)
                    }
                }

                reorderItems(ref names, layer.prims[spec.prim].childOrder.toSlice())
            }
        }

        for ref name in names where not name.isEmpty()
        {
            var child = .indexer.descend(index, deref name)
            try .indexer.evaluate(ref child)
            try .composePrim(ref child, deref name, parent, depth + 1)
        }
    }

    // Renames and removes the children that the layer stack of a site moves. A name that is
    // removed is emptied, and stays in `seen` so that no stronger opinion brings it back.
    mtd moveChildren(node: IndexNode, names: *Array!{String}, seen: *HashSet!{String})
    {
        let relocates = ref .layers.stacks[node.stack].relocates
        let sources   = relocates.isEmpty() ? null : relocates.bySourceParent.tryFind(node.path)
        if not sources
        {
            return
        }

        var places: HashTable!{String, u64}
        for ref name, index in names
        {
            places.add(deref name, index, updateValue: false)
        }

        for pairIndex in sources.value
        {
            let pair   = ref relocates.pairs[pairIndex]
            let name   = pathName(pair.source)
            let place  = places.getOrDefault(name, Swag.U64.Max)
            let target = pathName(pair.target)
            if not .layers.childSpecs(node.stack, node.specs.toSlice(), name).isEmpty()
            {
                .layers.report("the opinions at <%> are ignored, since it is relocated to <%>", pair.source, pair.target)
            }

            seen.add(name)
            if place == Swag.U64.Max
            {
                continue
            }

            // A prim renamed in place keeps its rank.
            names[place].clear()
            if parentPath(pair.target) == node.path and
               not pair.target.isEmpty() and
               not seen.contains(target)
            {
                seen.add(target)
                names[place] = target
            }
        }
    }

    // Adds the children that the layer stack of a site brings from under other prims, before its own ones.
    mtd addMovedChildren(node: IndexNode, names: *Array!{String}, seen: *HashSet!{String})
    {
        let relocates = ref .layers.stacks[node.stack].relocates
        let targets   = relocates.isEmpty() ? null : relocates.byTargetParent.tryFind(node.path)
        if not targets
        {
            return
        }

        for pairIndex in targets.value
        {
            let pair = ref relocates.pairs[pairIndex]
            let name = pathName(pair.target)
            if parentPath(pair.source) != node.path and not seen.contains(name)
            {
                seen.add(name)
                names.add(name)
            }
        }
    }

    // Reports whether the opinions define a prim, and not a class or the edit of a missing one.
    mtd const isDefined(opinions: [..] const Opinion)->bool
    {
        for ref opinion in opinions
        {
            switch .primOf(deref opinion).specifier
            {
            case .Def:
                return true

            case .Over:
                continue

            case .Class:

                // What inherits from a class is not a class itself when a weaker opinion defines it.
                if not opinion.isDirect
                {
                    return false
                }
            }
        }

        return false
    }

    // Returns the strongest opinion about whether the prim is on the stage.
    mtd const isActive(opinions: [..] const Opinion)->bool
    {
        for ref opinion in opinions
        {
            let flag = .primOf(deref opinion).field("active")
            if flag and flag.type == .Bool
            {
                return flag.number(0) != 0
            }
        }

        return true
    }

    // Composes the prim that `index` describes, and everything below, as a child of `parent`.
    mtd composePrim(index: *PrimIndex, name: string, parent, depth: u32) fail
    {
        let opinions = .opinionsOf(index)
        if not .isDefined(opinions.toSlice()) or not .isActive(opinions.toSlice())
        {
            return
        }

        if .stage.prims.count >= .limits.maxPrims
        {
            fail limitError("USD stage exceeds the limit of % prims", .limits.maxPrims)
        }

        if .stage.prims.count % CancellationPrims == 0
        {
            try checkImportCancellation("USD")
        }

        var typeName: String
        for ref opinion in opinions where typeName.isEmpty()
        {
            typeName = .primOf(deref opinion).typeName
        }

        let position   = .stage.addPrim(parent, name, typeName)
        let outerClips = .clipSets.count
        defer .clipSets.resize(outerClips)
        if not .readsLook
        {
            try .composeFields(opinions.toSlice(), position)
            try .openClips(index, opinions.toSlice())
            try .findPrimClips(index, opinions.toSlice())
        }

        try .composeProperties(opinions.toSlice(), position)

        if not index.isShared.isEmpty()
        {
            let key = .contentKey(index)
            if let known = .prototypes.tryFind(key)
            {
                .stage.prims[position].prototype = known.value
                return
            }

            // As in OpenUSD, the clips of an instance do not reach the prims it shares.
            .prototypes.add(key, position)
            var hidden: Array!{ClipSet} = #move .clipSets
            .clipSets.clear()
            try .composeChildren(index, position, depth)
            .clipSets = #move hidden
            return
        }

        try .composeChildren(index, position, depth)
    }

    // Returns a text that two instances have in common when their content is the same.
    mtd const contentKey(index: *const PrimIndex)->String
    {
        var result: #returntype
        for position in index.contributors() where index.isShared[position]
        {
            let node = ref index.nodes[position]
            result += Format.toString("%:%:%:%:%:", cast(u8, node.kind), node.stack, node.path, node.offset.offset, node.offset.scale)
            for ref spec in node.specs
            {
                result += Format.toString("%.%,", spec.stackLayer, spec.prim)
            }

            result += "\n"
        }

        return result
    }

    // Composes the metadata of a prim, except what its members hold.
    mtd composeFields(opinions: [..] const Opinion, position: u32) fail
    {
        var fields:  Array!{Field}
        var schemas: Array!{String}
        var hasSchemas = false
        for step in opinions.count
        {
            let op = ref .primOf(opinions[opinions.count - 1 - step]).apiSchemas
            applyListOp(ref schemas, deref op)
            hasSchemas = hasSchemas or not op.isEmpty()
        }

        for ref opinion in opinions
        {
            try .mergeFields(ref fields, .primOf(deref opinion).metadata.toSlice(), deref opinion)
        }

        with ref .stage.prims[position]
        {
            .metadata = #move fields
            .apiSchemas.isExplicit = hasSchemas
            .apiSchemas.explicit   = #move schemas
        }
    }

    // Completes `fields` with the weaker ones of `source`.
    mtd mergeFields(fields: *Array!{Field}, source: [..] const Field, opinion: Opinion) fail
    {
        var positions: HashTable!{String, u64}
        if source.count != 0
        {
            for ref field, index in deref fields
            {
                positions.add(field.name, index)
            }
        }

        for ref field in source where field.name != "clips" and field.name != "clipSets"
        {
            let known = positions.tryFind(field.name)
            if not known
            {
                positions.add(field.name, fields.count)
                fields.add(Field{field.name, try .resolveValue(field.value, opinion)})
                continue
            }

            // Dictionaries are the only fields that opinions share.
            if fields[known.value].value.type == .Dictionary and field.value.type == .Dictionary
            {
                let weaker = try .resolveValue(field.value, opinion)
                mergeDictionary(ref fields[known.value].value, weaker)
            }
        }
    }

    // Returns `value` as the stage sees it: asset paths relative to the document, and time codes in
    // the time of the stage.
    mtd resolveValue(value: Value, opinion: Opinion, typeName: string = "")->Value fail
    {
        try .chargeValue(value)
        var result = value
        switch value.type
        {
        case .AssetPath:
            for ref path in result.strings
            {
                deref path = .layers.assetPath((deref path).toString(), opinion.variables, opinion.layer)
            }

        case .TimeCode:
            mapTimes(ref result, opinion.offset)

        case .Double:

            // A duration follows the scale of the time, but has no origin to move.
            if Utf8.startsWith(typeName, "duration")
            {
                mapTimes(ref result, LayerOffset{0, opinion.offset.scale})
            }

        case .Dictionary:
            for ref entry in result.entries
            {
                entry.value = try .resolveValue(entry.value, opinion, entry.typeName)
            }

        default:
            break
        }

        return result
    }

    // Composes the properties of a prim.
    mtd composeProperties(opinions: [..] const Opinion, position: u32) fail
    {
        var links:  Array!{PropertyOpinion}
        var chains: HashTable!{String, PropertyChain}
        var names:  Array!{String}
        for ref opinion, rank in opinions
        {
            for ref property, index in .primOf(deref opinion).properties
            {
                if .readsLook and not isMaterialProperty(property.name)
                {
                    continue
                }

                let link  = links.count
                let known = chains.tryFind(property.name)
                links.add(PropertyOpinion{rank, index})
                if known
                {
                    links[known.value.last].next = link
                    known.value.last = link
                }
                else
                {
                    chains.add(property.name, PropertyChain{link, link})
                    names.add(property.name)
                }
            }
        }

        for ref opinion in opinions
        {
            let prim = .primOf(deref opinion)
            if not prim.propertyOrder.isEmpty()
            {
                reorderItems(ref names, prim.propertyOrder.toSlice())
                break
            }
        }

        .propertyCount += names.count
        if .propertyCount > .limits.maxProperties
        {
            fail limitError("USD stage exceeds the limit of % properties", .limits.maxProperties)
        }

        var properties: Array!{Property}
        properties.reserve(names.count)
        for ref name in names
        {
            properties.add(try .composeProperty(opinions, links.toSlice(), chains[deref name].first))
        }

        .stage.prims[position].properties = #move properties
    }

    // Composes one property from the opinions chained from `links[first]`.
    mtd composeProperty(opinions: [..] const Opinion, links: [..] const PropertyOpinion, first: u64)->Property fail
    {
        var result: #returntype
        var chain:  Array!{u64}
        var isTimed  = false     // Whether the samples are found, or hidden by a default.
        var hasClips = false
        var hasEdits = false
        var link     = first
        while link != Swag.U64.Max
        {
            chain.add(link)
            link = links[link].next
        }

        for position, rank in chain
        {
            let opinion = opinions[links[position].opinion]
            let source  = ref .primOf(opinion).properties[links[position].property]
            if rank == 0
            {
                result.name = source.name
                result.isRelationship = source.isRelationship
            }
            else if source.isRelationship != result.isRelationship
            {
                continue
            }

            if result.typeName.isEmpty()
            {
                result.typeName = source.typeName
            }

            if not isTimed
            {
                hasClips = try .readClips(ref result, links[position].opinion)
                isTimed  = hasClips
            }

            // The weakest opinion defines the property, and the stronger ones only edit its value.
            result.custom  = result.custom or source.custom
            result.uniform = source.uniform
            try .mergeFields(ref result.metadata, source.metadata.toSlice(), opinion)

            // In one layer the samples are stronger than the default. A default hides weaker samples.
            if not isTimed and not source.samples.times.isEmpty()
            {
                result.samples = try .resolveSamples(deref source, opinion)
                isTimed        = true
            }

            hasEdits = hasEdits or holdsArrayEdit(deref source)
            if source.value.type != .Invalid
            {
                isTimed = true
                if source.value.type != .AnimationBlock and result.value.type == .Invalid
                {
                    result.value = try .resolveValue(source.value, opinion, source.typeName)
                }
            }
        }

        if not isTimed
        {
            hasClips = try .readClips(ref result, Swag.U64.Max)
        }

        if hasEdits and hasClips
        {
            .layers.report("the array edits of the USD attribute \"%\" do not apply to its value clips", result.name)
        }
        else if hasEdits
        {
            try .composeArrayEdits(ref result, opinions, links, chain.toSlice())
        }

        // Targets are edits of the weaker ones.
        var composed: Array!{String}
        for step in chain.count
        {
            let position = chain[chain.count - 1 - step]
            let opinion  = opinions[links[position].opinion]
            let source   = ref .primOf(opinion).properties[links[position].property]
            if source.isRelationship == result.isRelationship and not source.targets.isEmpty()
            {
                applyListOp(ref composed, .mapTargets(source.targets, opinion))
                result.targets.isExplicit = true
            }
        }

        result.targets.explicit = #move composed
        return result
    }

    // Adds the value clips that the opinions of a prim describe to `clipSets`, strongest last.
    mtd openClips(index: *PrimIndex, opinions: [..] const Opinion) fail
    {
        var hasClips = false
        for ref opinion in opinions where .primOf(deref opinion).field("clips") != null
        {
            hasClips = true
            break
        }

        if not hasClips
        {
            return
        }

        // The layers of a site order its sets, from the weakest: a layer adds its own ones, then its
        // `clipSets` moves or removes some. The lists follow the opinions, and only the one of the
        // strongest layer of each site is complete.
        var lists:  Array!{Array!{String}}
        var listed: Array!{String}
        lists.resize(opinions.count)
        for rank in reversed(opinions.count)
        {
            if rank + 1 == opinions.count or opinions[rank + 1].order != opinions[rank].order
            {
                listed.clear()
            }

            .listClipSets(.primOf(opinions[rank]), ref listed)
            lists[rank] = listed
        }

        // A set that a site removes says nothing there.
        var infos: HashTable!{String, ClipInfo}
        var names: Array!{String}
        var first = 0_u64
        for ref opinion, rank in opinions
        {
            first = opinions[first].order == opinion.order ? first : rank
            let field = .primOf(deref opinion).field("clips")
            if not field or field.type != .Dictionary
            {
                continue
            }

            for ref set in field.entries where set.value.type == .Dictionary and lists[first].contains(set.name)
            {
                if not infos.contains(set.name)
                {
                    infos.add(set.name, {})
                    names.add(set.name)
                }

                let info = unwrap infos.tryFind(set.name)
                for ref entry in set.value.entries where not info.value.fields.contains(entry.name)
                {
                    let value = try .resolveValue(entry.value, deref opinion, entry.typeName)
                    info.value.fields.add(entry.name, ClipField{value, cast(u32, rank)})
                }
            }
        }

        // The sets of a prim are stronger than those of the prims around it, which come first.
        for rank in reversed(opinions.count) where rank == 0 or opinions[rank - 1].order != opinions[rank].order
        {
            for place in reversed(lists[rank].count)
            {
                try .openClipSet(index, opinions, lists[rank][place], ref infos, opinions[rank].order)
            }
        }

        for ref name in names
        {
            let info = unwrap infos.tryFind(deref name)
            if not info.value.fields.contains("assetPaths") and not info.value.fields.contains("templateAssetPath")
            {
                .layers.report("USD value clips \"%\" of <%>: they name no file", deref name, index.nodes[0].path)
            }
        }
    }

    // Adds the names of the clip sets of one layer to those of the weaker layers of its site.
    mtd listClipSets(prim: *const Prim, names: *Array!{String})
    {
        var found: Array!{String}
        let clips = prim.field("clips")
        if clips and clips.type == .Dictionary
        {
            for ref set in clips.entries where not names.contains(set.name)
            {
                found.add(set.name)
            }
        }

        found.sort()
        names.add(found.toSlice())
        let field = prim.field("clipSets")
        if not field
        {
            return
        }

        var edit: ListOp!{String}
        for ref entry in field.entries
        {
            switch entry.name.toString()
            {
            case "explicit":
                edit.isExplicit = true
                edit.explicit   = entry.value.strings

            case "add":
                edit.added = entry.value.strings

            case "prepend":
                edit.prepended = entry.value.strings

            case "append":
                edit.appended = entry.value.strings

            case "delete":
                edit.deleted = entry.value.strings

            case "reorder":
                edit.ordered = entry.value.strings

            default:
                break
            }
        }

        applyListOp(names, edit)
    }

    // Opens the clip set `name` when the site `order` of the prim is the one that names its clips.
    mtd openClipSet(index: *PrimIndex, opinions: [..] const Opinion, name: string, infos: *HashTable!{String, ClipInfo}, order: u32) fail
    {
        let info = infos.tryFind(name)
        if not info
        {
            return
        }

        // The opinion that names the clips tells their strength, and moves their times.
        let assets = info.value.fields.tryFind("assetPaths") orelse info.value.fields.tryFind("templateAssetPath")
        if not assets or opinions[assets.value.rank].order != order
        {
            return
        }

        let opinion = opinions[assets.value.rank]
        let node    = ref index.nodes[index.strengthOrder()[order]]
        var set     = ClipSet{stack: node.stack,
                              path: node.path,
                              stackLayer: opinion.stackLayer,
                              variables: opinion.variables,
                              offset: opinion.offset}
        catch set.open(.layers, info.value, opinion.layer) as error
        {
            if error is Errors.OverflowError
            {
                fail limitError("%", Errors.message(error))
            }

            try checkImportCancellation("USD")
            .layers.report("USD value clips \"%\" of <%>: %", name, index.nodes[0].path, Errors.message(error))
            return
        }

        try .chargeClips(set.layers.count)
        node.hasClips = true
        .clipSets.add(#move set)
    }

    // Finds what the value clips around the prim that `index` describes give it.
    mtd findPrimClips(index: *const PrimIndex, opinions: [..] const Opinion) fail
    {
        .primClips.clear()
        if .clipSets.isEmpty()
        {
            return
        }

        let order = index.strengthOrder()
        for step in .clipSets.count
        {
            let set  = ref .clipSets[.clipSets.count - 1 - step]
            var below: string
            var site = Swag.U64.Max
            for position, rank in order
            {
                let node = ref index.nodes[position]
                if node.stack == set.stack and
                   Utf8.startsWith(node.path, set.path) and
                   (node.path.count == set.path.count or node.path[set.path.count] == '/')
                {
                    site  = rank
                    // Nothing is left below the prim of the set itself, and `String` refuses an empty slice.
                    below = node.path.toString()[set.path.count until node.path.count]
                    break
                }
            }

            if site == Swag.U64.Max
            {
                continue
            }

            var clips = PrimClips{set: .clipSets.count - 1 - step, site: site, manifest: NoPrim}
            while clips.place < opinions.count and
                  (opinions[clips.place].order < site or
                   (opinions[clips.place].order == site and opinions[clips.place].stackLayer <= set.stackLayer))
            {
                clips.place += 1
            }

            let find = func|me, set, below|(layer: u32)->u32
            {
                let prim = layer == NoLayer ? NoPrim : me.layers.primAt(layer, 0, set.primPath)
                return prim == NoPrim ? NoPrim : me.layers.primAt(layer, prim, below)
            }

            try .chargeClips(set.layers.count)
            for layer in set.layers
            {
                clips.prims.add(find(layer))
            }

            clips.manifest = find(set.manifest)

            // Of two sets in one layer, the one of the nearest prim is stronger.
            var place = 0_u64
            while place < .primClips.count and
                  (.primClips[place].site < site or
                   (.primClips[place].site == site and .clipSets[.primClips[place].set].stackLayer <= set.stackLayer))
            {
                place += 1
            }

            .primClips.insertAt(place, #move clips)
        }
    }

    // Counts the work of the value clips against the limit.
    mtd chargeClips(work: u64) fail
    {
        .clipWork += work
        if .clipWork > MaxClipWork
        {
            fail limitError("USD stage has too many value clips")
        }
    }

    // Takes the samples of an attribute from the strongest value clips that give it, among those
    // that are stronger than the opinion `rank` of the prim. Returns whether there are some.
    mtd readClips(result: *Property, rank: u64)->bool fail
    {
        if result.isRelationship
        {
            return false
        }

        for ref clips in .primClips where clips.place <= rank
        {
            let set = ref .clipSets[clips.set]
            try .chargeClips(set.layers.count + set.knots.count)
            let times = set.timesOf(.layers, deref clips, result.name)
            if times.isEmpty()
            {
                continue
            }

            try .chargeClips(times.count)
            .valueBytes += times.count * #sizeof(Value)
            for step in times.count
            {
                // A negative scale plays the samples backwards.
                let time  = times[set.offset.scale < 0 ? times.count - 1 - step : step]
                var layer = 0_u32
                let value = set.valueAt(.layers, deref clips, result.name, time, ref layer)
                let from  = Opinion{layer: layer, variables: set.variables}
                result.samples.times.add(time * set.offset.scale + set.offset.offset)
                result.samples.values.add(try .resolveValue(value, from, result.typeName))
            }

            return true
        }

        return false
    }

    // Composes the value and the samples of an attribute that some opinions edit instead of
    // replacing. An edit applies to what the weaker opinions give at the same time.
    mtd composeArrayEdits(result: *Property, opinions: [..] const Opinion, links: [..] const PropertyOpinion, chain: [..] const u64) fail
    {
        // The values of one opinion over time. A constant one has a single value and no time.
        var constants: Array!{Value}
        var timed:     Array!{TimeSamples}
        var isTimed       = false
        var hidesSamples  = false
        var needsConstant = true
        var needsTimed    = true
        for position in chain
        {
            let opinion = opinions[links[position].opinion]
            let source  = ref .primOf(opinion).properties[links[position].property]
            if source.isRelationship != result.isRelationship
            {
                continue
            }

            let hasSamples = not source.samples.times.isEmpty() and not hidesSamples
            let hasDefault = source.value.type != .Invalid and source.value.type != .AnimationBlock
            var constant: Value
            if hasDefault and (needsConstant or (needsTimed and not hasSamples))
            {
                constant = try .decodeArrayEdit(try .resolveValue(source.value, opinion, source.typeName), result.typeName)
            }

            if needsConstant and hasDefault
            {
                constants.add(constant)
                needsConstant = constant.isEdit
            }

            if needsTimed and hasSamples
            {
                var samples = try .resolveSamples(deref source, opinion)
                var anyEdit = false
                for ref value in samples.values
                {
                    deref value = try .decodeArrayEdit(deref value, result.typeName)
                    anyEdit     = anyEdit or value.isEdit
                }

                needsTimed = anyEdit
                isTimed    = true
                timed.add(#move samples)
            }
            else if needsTimed and hasDefault
            {
                var held: TimeSamples
                needsTimed = constant.isEdit
                held.values.add(constant)
                timed.add(#move held)
            }

            hidesSamples = hidesSamples or source.value.type == .AnimationBlock
        }

        result.samples = {}
        if not constants.isEmpty()
        {
            var value: Value
            for index in reversed(constants.count)
            {
                value = try .applyOpinion(constants[index], value)
            }

            result.value = #move value
        }

        if not isTimed
        {
            return
        }

        var times: Array!{f64}
        for ref samples in timed
        {
            times.add(samples.times.toSlice())
        }

        times.sort()
        for time, index in times where index == 0 or time != times[index - 1]
        {
            var value: Value
            for rank in reversed(timed.count)
            {
                let samples = ref timed[rank]
                let sample  = samples.times.isEmpty() ? 0_u64 : samples.before(time)
                value = try .applyOpinion(samples.values[sample], value)
            }

            result.samples.times.add(time)
            result.samples.values.add(#move value)
        }
    }

    // Returns what a stronger opinion makes of `weaker`.
    mtd applyOpinion(value, weaker: Value)->Value fail
    {
        if not value.isEdit
        {
            return value
        }

        let result = try applyArrayEdit(value, weaker, .limits)
        try .chargeValue(result)
        return result
    }

    // Decodes the source of an array edit. One that is not valid leaves the array as it is.
    mtd decodeArrayEdit(value: Value, typeName: string)->Value fail
    {
        if value.isEdit or not isArrayEdit(value)
        {
            return value
        }

        return catch parseArrayEdit(value.text(), typeName, .limits) as error
        {
            if error is Errors.OverflowError
            {
                fail limitError("%", Errors.message(error))
            }

            .layers.report("%", Errors.message(error))
            return Value{type: valueTypeOf(typeName).type, isArray: true, isEdit: true}
        }
    }

    // Counts a value of the stage against the limit.
    mtd chargeValue(value: Value) fail
    {
        .valueBytes += value.bytes.count + value.strings.count * #sizeof(String)
        if .valueBytes > .limits.maxValueBytes
        {
            fail limitError("USD stage exceeds the limit of % bytes of values", .limits.maxValueBytes)
        }
    }

    // Returns the samples of an attribute at the times of the stage.
    mtd resolveSamples(source: Property, opinion: Opinion)->TimeSamples fail
    {
        var result: #returntype
        let count = Math.min(source.samples.times.count, source.samples.values.count)
        for step in count
        {
            // A negative scale plays the samples backwards.
            let index = opinion.offset.scale < 0 ? count - 1 - step : step
            result.times.add(source.samples.times[index] * opinion.offset.scale + opinion.offset.offset)
            result.values.add(try .resolveValue(source.samples.values[index], opinion, source.typeName))
        }

        return result
    }

    // Returns `op` with the paths of the stage, without the ones that an arc leaves outside.
    mtd const mapTargets(op: ListOp!{String}, opinion: Opinion)->ListOp!{String}
    {
        let map      = ref .indexer.maps[opinion.rootMap]
        let mapPaths = func|map|(paths: Array!{String})->Array!{String}
        {
            var result: Array!{String}
            for ref path in paths
            {
                let image = map.translate(deref path)
                if not image.isEmpty()
                {
                    result.add(image)
                }
            }

            return result
        }

        var result: #returntype
        result.isExplicit = op.isExplicit
        result.explicit   = mapPaths(op.explicit)
        result.added      = mapPaths(op.added)
        result.prepended  = mapPaths(op.prepended)
        result.appended   = mapPaths(op.appended)
        result.deleted    = mapPaths(op.deleted)
        result.ordered    = mapPaths(op.ordered)
        return result
    }
}

// Reports whether an opinion edits an array instead of replacing it.
private func holdsArrayEdit(source: Property)->bool
{
    if isArrayEdit(source.value)
    {
        return true
    }

    for ref value in source.samples.values where isArrayEdit(deref value)
    {
        return true
    }

    return false
}

// Applies `offset` to the packed time codes of `value`.
private func mapTimes(value: *Value, offset: LayerOffset)
{
    let count = value.count()
    var times: Array!{f64}
    for index in count
    {
        times.add(value.number(index) * offset.scale + offset.offset)
    }

    deref value = Value.ofElements!{f64}(value.type, times.toSlice(), value.isArray)
}

// Completes the dictionary `value` with the keys that only `weaker` has.
private func mergeDictionary(value: *Value, weaker: Value)
{
    var positions: HashTable!{String, u64}
    for ref entry, index in value.entries
    {
        positions.add(entry.name, index)
    }

    for ref entry in weaker.entries
    {
        let known = positions.tryFind(entry.name)
        if not known
        {
            value.entries.add(deref entry)
        }
        else if value.entries[known.value].value.type == .Dictionary and entry.value.type == .Dictionary
        {
            mergeDictionary(ref value.entries[known.value].value, entry.value)
        }
    }
}
