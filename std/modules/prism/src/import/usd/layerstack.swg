#global namespace Usd

using Core, Core.Math

// An index that names no layer and no layer stack.
const NoLayer = Swag.U32.Max

// Prims with more children than this find them through a table instead of a scan.
private const ScannedChildren = 16_u64

// Layers one composition reads, and layers of one stack.
private const MaxLayers = 65536_u64

// Files that templates of value clips can name without them being there.
private const MaxAbsentFiles = 1_u64 << 20

private const DefaultTimeCodesPerSecond = 24.0_f64

// A layer of a stack, with the time offset that its sublayer arcs add up to.
struct StackLayer
{
    layer:  u32
    offset: LayerOffset
}

// A layer and all its sublayers, strongest first.
struct LayerStack
{
    layers:    Array!{StackLayer}
    relocates: Relocates
    timeCodesPerSecond: f64
    variables: u32     // What the expressions of its layers use, an index in `LayerSet.variableSets`.
}

// The prim specification of a site in one layer of its stack.
struct SiteSpec
{
    stackLayer: u32     // Index in `LayerStack.layers`.
    prim:       u32
}

struct ChildKey
{
    parent: u32
    name:   string
}

// Every layer a composition opens, and the layer stacks they root.
#[Swag.NoCopy]
struct LayerSet
{
    root:           *const Layer     // Layer 0. The other ones are `loaded`.
    source:         IAssetSource
    limits:         ReadLimits
    loaded:         Array!{Layer}
    layersByPath:   HashTable!{String, u32}
    wideChildren:   Array!{HashTable!{ChildKey, u32}}     // Children of the prims that have many, by layer.
    stacks:         Array!{LayerStack}
    stacksByRoot:   HashTable!{u64, u32}     // Stack of a root layer and its variables.
    variableSets:   Array!{Array!{DictionaryEntry}}     // Expression variables, sorted by name. The first set is empty.
    variableKeys:   HashTable!{String, u32}
    absentFiles:    u64     // Files that templates name and that cannot be read.
    expressionWork: u64     // Steps of the expressions evaluated so far.
    variableBytes:  u64     // Length of `variableKeys`.
    stackedLayers:  u64     // Layers over all the stacks.
    primCount:      u64
    decodedBytes:   u64     // Bytes of the layer files and of what their readers decoded, against `limits.maxValueBytes`.
    missing:        Array!{String}
    reported:       HashSet!{String}
}

// Returns the offset that applies `inner` and then `outer`.
func composeOffsets(outer, inner: LayerOffset)->LayerOffset
{
    return {outer.scale * inner.offset + outer.offset, outer.scale * inner.scale}
}

// Returns `offset`, or the identity when it cannot map times.
func validOffset(offset: LayerOffset)->LayerOffset
{
    let isValid = Math.isFinite(offset.offset) and Math.isFinite(offset.scale) and offset.scale != 0
    return isValid ? offset : LayerOffset{}
}

impl LayerSet
{
    func create(root: *const Layer, source: IAssetSource, limits: ReadLimits)->LayerSet
    {
        var result = LayerSet{root: root, source: source, limits: limits}
        result.variableSets.add({})
        result.variableKeys.add("", 0)
        result.registerLayer(root)
        result.decodedBytes = root.decodedBytes
        result.layersByPath.add(anchorAsset("", root.identifier), 0)
        return result
    }

    mtd const layer(index: u32)->*const Layer => index == 0 ? .root : ref .loaded[index - 1]

    // Records something the composition does without, once.
    mtd report(format: string, values: ...)
    {
        let message = Format.toString(format, values)
        if not .reported.contains(message)
        {
            .reported.add(message)
            .missing.add(message)
        }
    }

    private mtd registerLayer(layer: *const Layer)
    {
        var children: HashTable!{ChildKey, u32}
        for ref prim, index in layer.prims where prim.children.count > ScannedChildren
        {
            for child in prim.children
            {
                let key = ChildKey{cast(u32, index), layer.prims[child].name.toString()}
                children.add(key, child, updateValue: false)
            }
        }

        .wideChildren.add(#move children)
        .primCount += layer.prims.count
    }

    // Returns the layer at `path`, reading it the first time, or `NoLayer` when it cannot be read.
    // That is not reported for one that is optional.
    mtd load(path: string, isOptional = false)->u32 fail
    {
        if let known = .layersByPath.tryFind(path)
        {
            return known.value
        }

        // Two spellings of one file are one layer.
        var name = String.from(path)
        if .source is IAssetNaming as naming
        {
            name = naming.resolveName(path)
        }

        if let known = .layersByPath.tryFind(name)
        {
            let index = known.value
            .layersByPath.add(path, index)
            return index
        }

        // Every layer of the stage takes its bytes from the same budget.
        func read(set: *LayerSet, path: string)->Layer fail
        {
            let bytes = try set.source.read(path)
            let left  = set.limits.maxValueBytes - Math.min(set.limits.maxValueBytes, set.decodedBytes)
            if bytes.count > left
            {
                fail limitError("USD layers exceed the limit of % decoded bytes", set.limits.maxValueBytes)
            }

            set.decodedBytes += bytes.count
            var limits = set.limits
            limits.maxValueBytes = left - bytes.count
            let layer = try readLayer(bytes.toSlice(), path, limits)
            set.decodedBytes += layer.decodedBytes
            return #move layer
        }

        var layer = catch read(me, name) as e
        {
            // Only the files are optional: the limits and the cancellation hold for the whole import.
            try checkImportCancellation("USD")
            if e is Errors.OverflowError
            {
                fail limitError("%", Errors.message(e))
            }

            if not isOptional
            {
                .report("layer \"%\": %", path, Errors.message(e))
            }

            .absentFiles += isOptional ? 1 : 0
            if .absentFiles > MaxAbsentFiles
            {
                fail limitError("USD layer \"%\" is one of too many files that do not exist", path)
            }

            .layersByPath.add(path, NoLayer)
            .layersByPath.add(name, NoLayer, updateValue: false)
            return NoLayer
        }

        if .loaded.count >= MaxLayers or .primCount + layer.prims.count > .limits.maxPrims
        {
            fail limitError("USD layer \"%\" exceeds the limits of the composition", path)
        }

        // The name of a package also stands for its default layer, which can be named by itself.
        let identifier = layer.identifier
        let known      = .layersByPath.getOrDefault(identifier, NoLayer)
        if known != NoLayer
        {
            .layersByPath.add(path, known)
            .layersByPath.add(name, known)
            return known
        }

        for message in layer.ignored
        {
            .report("layer \"%\": %", path, deref message)
        }

        let index = cast(u32, .loaded.count + 1)
        .loaded.add(#move layer)
        .registerLayer(ref .loaded[index - 1])
        .layersByPath.add(path, index)
        .layersByPath.add(name, index)
        .layersByPath.add(identifier, index)
        return index
    }

    // Returns the expression variables of the stack that `layer` roots, for an arc of a stack that has
    // those of `outer`, which win. Those of the sublayers do not count.
    private mtd variablesOf(layer, outer: u32)->u32 fail
    {
        let field = .layer(layer).field("expressionVariables")
        if not field or field.entries.isEmpty()
        {
            return outer
        }

        var merged: Array!{DictionaryEntry} = .variableSets[outer]
        var known:  HashSet!{String}
        for ref entry in merged
        {
            known.add(entry.name)
        }

        for ref entry in field.entries where not known.contains(entry.name)
        {
            known.add(entry.name)
            merged.add(deref entry)
        }

        merged.sort(func(a, b) => a.name <=> b.name)
        var key: String
        for ref entry in merged
        {
            key += Format.toString("%:%:%:%:", entry.name.count, entry.name, cast(u32, entry.value.type), entry.value.isArray)
            for ref text in entry.value.strings
            {
                key += Format.toString("%:%,", text.count, deref text)
            }

            for byte in entry.value.bytes
            {
                key += Format.toString("%,", byte)
            }
        }

        if let same = .variableKeys.tryFind(key)
        {
            return same.value
        }

        let result = cast(u32, .variableSets.count)
        .variableBytes += key.count
        if result >= MaxLayers or .variableBytes > .limits.maxValueBytes
        {
            fail limitError("USD layer \"%\" brings too many expression variables", .layer(layer).identifier)
        }

        .variableSets.add(#move merged)
        .variableKeys.add(key, result)
        return result
    }

    // Returns the asset path or the variant that `text` gives, which can be an expression, and
    // whether it is one that gives a string. An expression that gives `None` gives an empty one.
    mtd evaluate(text: string, variables, layer: u32, result: *String)->bool
    {
        if not isExpression(text)
        {
            deref result = text
            return true
        }

        deref result = catch evaluateExpression(text, .variableSets[variables].toSlice(), ref .expressionWork) as error
        {
            .report("layer \"%\": %: %", .layer(layer).identifier, Errors.message(error), text)
            result.clear()
            return false
        }

        return true
    }

    // Returns the path of the asset that a layer refers to, empty for none.
    mtd assetPath(text: string, variables, layer: u32)->String
    {
        var path: String
        discard .evaluate(text, variables, layer, ref path)
        return path.isEmpty() ? path : anchorAsset(.layer(layer).identifier, path)
    }

    // Returns the stack that `layer` roots, for an arc of a stack that has the expression variables
    // `outer`.
    mtd stackOf(layer: u32, outer = 0_u32)->u32 fail
    {
        let variables = try .variablesOf(layer, outer)
        let key       = (cast(u64, layer) << 32) | variables
        if let known = .stacksByRoot.tryFind(key)
        {
            return known.value
        }

        var stack: LayerStack
        stack.variables = variables
        var chain: Array!{u32}
        stack.timeCodesPerSecond = .timeCodesPerSecond(layer)
        try .addToStack(ref stack, layer, {}, ref chain)
        .readRelocates(ref stack)

        let index = cast(u32, .stacks.count)
        .stacks.add(#move stack)
        .stacksByRoot.add(key, index)
        .stackedLayers += .stacks[index].layers.count
        if .stackedLayers > .limits.maxPrims
        {
            fail limitError("USD layer \"%\" is in too many layer stacks", .layer(layer).identifier)
        }

        return index
    }

    // Gathers the relocates of the layers of `stack`, which all describe the same namespace.
    private mtd readRelocates(stack: *LayerStack)
    {
        let name = .layer(stack.layers[0].layer).identifier
        for ref entry in stack.layers
        {
            let field = .layer(entry.layer).field("layerRelocates")
            if not field or field.type != .Relocates
            {
                continue
            }

            for index in field.strings.count / 2
            {
                let source = field.strings[index * 2]
                let target = field.strings[index * 2 + 1]
                let isPath = isPrimPath(source, .limits.maxDepth) and
                             (target.isEmpty() or isPrimPath(target, .limits.maxDepth))
                let reason = isPath ? stack.relocates.add(source, target) : "its paths are not prims"
                if reason.count
                {
                    .report("layer \"%\": the relocate of <%> to <%> is ignored: %", name, source, target, reason)
                }
            }
        }

        for ref pair in stack.relocates.finish()
        {
            .report("layer \"%\": the relocate of <%> to <%> is ignored: another one conflicts with it", name, pair.source, pair.target)
        }
    }

    // Appends `layer` and its sublayers. `chain` holds the layers being added, to stop at a cycle.
    private mtd addToStack(stack: *LayerStack, layer: u32, offset: LayerOffset, chain: *Array!{u32}) fail
    {
        if stack.layers.count >= MaxLayers or chain.count >= .limits.maxDepth
        {
            fail limitError("USD layer \"%\" has too many sublayers", .layer(layer).identifier)
        }

        chain.add(layer)
        defer chain.removeBack()
        stack.layers.add(StackLayer{layer, offset})

        for index in .layer(layer).subLayers.count
        {
            let path  = .assetPath(.layer(layer).subLayers[index].asset, stack.variables, layer)
            var inner = validOffset(.layer(layer).subLayers[index].offset)
            let child = path.isEmpty() ? NoLayer : try .load(path)
            if child == NoLayer
            {
                continue
            }

            if chain.contains(child)
            {
                .report("layer \"%\": it is its own sublayer", path)
                continue
            }

            inner.scale *= .timeCodesPerSecond(layer) / .timeCodesPerSecond(child)
            try .addToStack(stack, child, composeOffsets(offset, inner), chain)
        }
    }

    mtd const timeCodesPerSecond(layer: u32)->f64
    {
        for name in ["timeCodesPerSecond", "framesPerSecond"]
        {
            let field = .layer(layer).field(name)
            if not field
            {
                continue
            }

            let rate = field.number(0)
            if Math.isFinite(rate) and rate > 0
            {
                return rate
            }
        }

        return DefaultTimeCodesPerSecond
    }

    // Returns the offset of an arc that `source` authors to another stack, `target`, for the time of the
    // stack that `source` belongs to. The clocks of the layers can differ.
    mtd const arcOffset(authored: LayerOffset, source: StackLayer, target: u32)->LayerOffset
    {
        var result = validOffset(authored)
        result.scale *= .timeCodesPerSecond(source.layer) / .stacks[target].timeCodesPerSecond
        return composeOffsets(source.offset, result)
    }

    // Returns the child `name` of a prim of `layer`, or `NoPrim`.
    mtd const childOf(layer, prim: u32, name: string)->u32
    {
        let source = .layer(layer)
        if source.prims[prim].children.count > ScannedChildren
        {
            return .wideChildren[layer].getOrDefault(ChildKey{prim, name}, NoPrim)
        }

        for child in source.prims[prim].children where source.prims[child].name == name
        {
            return child
        }

        return NoPrim
    }

    // Returns the prim of `layer` at `path` below `prim`, or `NoPrim`. Variants are not searched.
    mtd const primAt(layer, prim: u32, path: string)->u32
    {
        var result = prim
        var start  = 0_u64
        while start < path.count and result != NoPrim
        {
            var end = start
            while end < path.count and path[end] != '/'
            {
                end += 1
            }

            if end > start
            {
                result = .childOf(layer, result, path[start until end])
            }

            start = end + 1
        }

        return result
    }

    // Returns the specifications of the root prim in every layer of `stack`.
    mtd const rootSpecs(stack: u32)->Array!{SiteSpec}
    {
        var result: #returntype
        for index in .stacks[stack].layers.count
        {
            result.add(SiteSpec{cast(u32, index), 0})
        }

        return result
    }

    // Returns the specifications of the child `name` of a site.
    mtd const childSpecs(stack: u32, specs: [..] const SiteSpec, name: string)->Array!{SiteSpec}
    {
        var result: #returntype
        for ref spec in specs
        {
            let child = .childOf(.stacks[stack].layers[spec.stackLayer].layer, spec.prim, name)
            if child != NoPrim
            {
                result.add(SiteSpec{spec.stackLayer, child})
            }
        }

        return result
    }
}
