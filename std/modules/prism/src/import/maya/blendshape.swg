#global namespace Maya

using Core, Core.Math, Core.Errors

// Maya names the in-between of one weight by the item index 5000 + 1000 * weight.
private const UnitItem        = 5000_s64
private const ItemsPerWeight  = 1000_f64
private const MaxBlendTargets = 4096_u64
private const MinBlendOffsets = 16 * 1024 * 1024_u64
private func maxBlendOffsets()->u64 => hostLimit(MinBlendOffsets, 16)

// The data of one target or in-between of a blend shape, for one deformed geometry.
struct BlendItem
{
    geometry, group, item: u32
    points:     Array!{Vector3}
    components: Array!{IndexRange}
}

// The attributes of one `blendShape` node, as Maya ASCII stores them.
struct BlendData
{
    weights:       HashTable!{u32, f32}                        // Weight of each target.
    items:         Array!{BlendItem}
    lookup:        HashTable!{u64, HashTable!{u32, u32}}       // Geometry and target, then item index, to `items`.
    baseWeights:   HashTable!{u64, f32}                        // Painted mask of a geometry, by vertex.
    targetWeights: HashTable!{u64, HashTable!{u32, f32}}       // Painted mask of a target, by vertex.
}

private struct Segment
{
    name, range: string = ""
}

impl BlendData
{
    mtd readAscii(property: string, reader: *Reader) fail
    {
        var path: [4] Segment
        var depth = 0_u32
        var rest  = property
        while rest.count
        {
            if depth == 4
            {
                try reader.skipArguments()
                return
            }

            let dot  = Utf8.indexOf(rest, '.')
            let part = dot == Swag.U64.Max ? rest : rest[until dot]
            let open = Utf8.indexOf(part, '[')
            path[depth] = open == Swag.U64.Max ? Segment{name: part} : Segment{part[until open], part[open + 1 until]}
            path[depth].name = shortName(path[depth].name)
            depth += 1
            rest = dot == Swag.U64.Max ? "" : rest[dot + 1 until]
        }

        if depth == 1 and path[0].name == "w" and path[0].range.count
        {
            let range = try boundedRange(path[0], reader)
            for index in range.first until range.last + 1
            {
                discard .weights.add(index, try reader.number())
            }

            return
        }

        if depth < 2 or path[0].name != "it" or not path[0].range.count
        {
            try reader.skipArguments()
            return
        }

        let geometry = (try IndexRange.parse(path[0].range)).first
        if depth == 2 and path[1].name == "bw" and path[1].range.count
        {
            let range = try boundedRange(path[1], reader)
            for vertex in range.first until range.last + 1
            {
                discard .baseWeights.add(Math.make64(geometry, vertex), try reader.number())
            }

            return
        }

        if depth < 3 or path[1].name != "itg" or not path[1].range.count
        {
            try reader.skipArguments()
            return
        }

        let group = (try IndexRange.parse(path[1].range)).first
        if depth == 3 and path[2].name == "tw" and path[2].range.count
        {
            let range = try boundedRange(path[2], reader)
            let mask  = ref .targetWeights.findOrAdd(Math.make64(geometry, group)).value
            for vertex in range.first until range.last + 1
            {
                discard mask.add(vertex, try reader.number())
            }

            return
        }

        if depth != 4 or path[2].name != "iti" or not path[2].range.count or
           (path[3].name != "ipt" and path[3].name != "ict")
        {
            try reader.skipArguments()
            return
        }

        let target = .item(geometry, group, (try IndexRange.parse(path[2].range)).first)
        if path[3].name == "ipt"
        {
            try readPoints(reader, ref target.points)
        }
        else
        {
            try readVertexComponents(reader, ref target.components)
        }
    }

    mtd item(geometry, group, item: u32)->*BlendItem
        where result from me
    {
        let slots = ref .lookup.findOrAdd(Math.make64(geometry, group)).value
        if let known = slots.tryFind(item)
        {
            return ref .items[known.value]
        }

        discard slots.add(item, cast(u32, .items.count))
        .items.add({geometry: geometry, group: group, item: item})
        return ref .items[.items.count - 1]
    }
}

private func shortName(name: string)->string
{
    switch name
    {
    case "weight":                 return "w"
    case "inputTarget":            return "it"
    case "baseWeights":            return "bw"
    case "inputTargetGroup":       return "itg"
    case "targetWeights":          return "tw"
    case "inputTargetItem":        return "iti"
    case "inputPointsTarget":      return "ipt"
    case "inputComponentsTarget":  return "ict"
    default:                       return name
    }
}

private func boundedRange(segment: Segment, reader: *Reader)->IndexRange fail
{
    let range = try IndexRange.parse(segment.range)
    if cast(u64, range.last) - range.first + 1 > reader.text.count
    {
        fail InvalidFormatError{"Maya blend shape range exceeds the input size"}
    }

    return range
}

private func readPoints(reader: *Reader, points: *Array!{Vector3}) fail
{
    let count = try reader.integer()
    if count < 0 or cast(u64, count) > reader.text.count / 4
    {
        fail InvalidFormatError{"Maya blend shape point array exceeds the input size"}
    }

    points.clear()
    for _ in cast(u64, count)
    {
        points.add(try reader.vector3())
        discard try reader.number()
    }
}

private func readVertexComponents(reader: *Reader, result: *Array!{IndexRange}) fail
{
    let count = try reader.integer()
    if count < 0 or cast(u64, count) > reader.text.count
    {
        fail InvalidFormatError{"Maya blend shape component list exceeds the input size"}
    }

    result.clear()
    for _ in cast(u64, count)
    {
        let component = try reader.take()
        if not Utf8.startsWith(component, "vtx[")
        {
            fail invalidError("Maya blend shape component list needs vertices, found '%'", component)
        }

        result.add(component == "vtx[*]" ? {0, Missing} : try IndexRange.parse(component[4 until]))
    }
}

// A live target or a driven weight of a blend shape, read from the connections.
struct BlendLink
{
    node, geometry, group, item: u32
    source: Plug
}

// How one target of a mesh follows the weight of its blend shape channel. With in-betweens, the
// weight blends the two shapes around it and continues the outer blends beyond them.
struct ShapeWeight
{
    full, lower, upper: f64
    start, stop:        f64
}

impl ShapeWeight
{
    mtd const at(weight: f64)->f32
    {
        if weight <= .start or weight >= .stop
        {
            return 0
        }

        let isFalling = .upper > .full and (weight >= .full or .lower == .full)
        return cast(f32, isFalling ? (.upper - weight) / (.upper - .full) : (weight - .lower) / (.full - .lower))
    }
}

struct MorphChannel
{
    offsets: HashTable!{u32, Vector3}     // Offsets in meters by source vertex.
    shape:   ShapeWeight
    weight:  f64                          // Weight the file stores.
    driver:  Plug                         // Output connected to the weight, or empty.
}

// The morph targets of the meshes drawing one source through the same blend shapes.
struct MorphBinding
{
    channels: Array!{MorphChannel}
    weights:  Array!{f32}     // Rest weight of each channel.
}

// One blend shape of a mesh history and the index of the geometry it deforms.
struct BlendStage
{
    node, geometry: u32
    downstream: bool     // Applied after the skin cluster.
}

// Builds the targets that the blend shapes of `stages` give to the source `shape`.
func buildMorph(document: *Document, stages: [..] const BlendStage, links: [..] const BlendLink, shape: *const Shape,
                offsetCount: *u64, missingTarget: *bool)->MorphBinding fail
{
    var result: #returntype
    for stage in stages
    {
        try checkImportCancellation("Maya blend shape")
        let node = ref document.skinStore.items[stage.node]
        let data = ref node.blend

        // Targets of the geometry, in weight order. Live targets connect a mesh instead of points.
        var keys: Array!{u64}
        for ref item in data.items where item.geometry == stage.geometry
        {
            keys.add(Math.make64(item.group, item.item))
        }

        for link in links where link.node == stage.node and link.geometry == stage.geometry and link.item != Missing
        {
            let known = data.lookup.tryFind(Math.make64(link.geometry, link.group))
            if not known or not known.value.contains(link.item)
            {
                keys.add(Math.make64(link.group, link.item))
            }
        }

        keys.sort()
        var first = 0_u64
        while first < keys.count
        {
            let group = cast(u32, keys[first] >> 32)
            var end   = first
            var fulls: Array!{f64}
            while end < keys.count and cast(u32, keys[end] >> 32) == group
            {
                fulls.add((cast(s64, keys[end] & Swag.U32.Max) - UnitItem) / ItemsPerWeight)
                end += 1
            }

            // The mesh without any shape stands at zero, among them.
            fulls.add(0)
            fulls.sort()
            for index in first until end
            {
                let item = cast(u32, keys[index] & Swag.U32.Max)
                let full = (cast(s64, item) - UnitItem) / ItemsPerWeight
                if full == 0
                {
                    continue
                }

                var channel: MorphChannel
                if not try fillOffsets(document, stage, data, links, shape, group, item, node.envelope, ref channel.offsets)
                {
                    deref missingTarget = true
                    continue
                }

                deref offsetCount += channel.offsets.count
                if deref offsetCount > maxBlendOffsets() or result.channels.count >= MaxBlendTargets
                {
                    fail limitError("Maya blend shapes exceed the limit of % targets or % offsets", MaxBlendTargets, maxBlendOffsets())
                }

                var at = 0_u64
                while fulls[at] != full
                {
                    at += 1
                }

                channel.shape.full  = full
                channel.shape.lower = at ? fulls[at - 1] : full
                channel.shape.upper = at + 1 < fulls.count ? fulls[at + 1] : full
                channel.shape.start = at > 1 ? channel.shape.lower : Swag.F64.NegInf
                channel.shape.stop  = at + 2 < fulls.count ? channel.shape.upper : Swag.F64.Inf
                channel.weight      = data.weights.getOrDefault(group, 0)
                for link in links where link.node == stage.node and link.item == Missing and link.group == group
                {
                    channel.driver = link.source
                }

                result.weights.add(channel.shape.at(channel.weight))
                result.channels.add(#move channel)
            }

            first = end
        }
    }

    return result
}

// The offsets of one item in meters, masked and scaled by the envelope. False when the file holds
// no readable shape for it.
private func fillOffsets(document: *Document, stage: BlendStage, data: *const BlendData, links: [..] const BlendLink,
                         shape: *const Shape, group, item: u32, envelope: f32, offsets: *HashTable!{u32, Vector3})->bool fail
{
    let mask = data.targetWeights.tryFind(Math.make64(stage.geometry, group))
    let scale = func|data, stage, mask, envelope, document|(vertex: u32)->f32
    {
        var result = envelope * data.baseWeights.getOrDefault(Math.make64(stage.geometry, vertex), 1)
        if mask
        {
            result *= mask.value.getOrDefault(vertex, 1)
        }

        return result * document.meters
    }

    // A connected mesh is the shape Maya evaluates, over any stored points.
    for link in links where link.node == stage.node and link.geometry == stage.geometry and
                            link.group == group and link.item == item
    {
        let mesh = document.findNode(link.source.node)
        if mesh == Missing or document.nodes[mesh].shape == Missing
        {
            continue
        }

        let target = document.geometry(document.nodes[mesh].shape)
        if target.positions.count != shape.positions.count
        {
            continue
        }

        for vertex, position in shape.positions
        {
            let moved = target.positions.tryFind(vertex)
            if not moved
            {
                return false
            }

            let delta = moved.value + target.offsets.getOrDefault(vertex, {}) - position - shape.offsets.getOrDefault(vertex, {})
            if not delta.isZero()
            {
                discard offsets.add(vertex, delta * scale(vertex))
            }
        }

        return true
    }

    let known = data.lookup.tryFind(Math.make64(stage.geometry, group))
    if not known
    {
        return false
    }

    let index = known.value.tryFind(item)
    if not index
    {
        return false
    }

    let stored = ref data.items[index.value]
    var total: u64
    for range in stored.components
    {
        total += range.last == Missing ? shape.positions.count : cast(u64, range.last) - range.first + 1
    }

    if total != stored.points.count
    {
        fail invalidError("Maya blend shape target has % points for % vertices", stored.points.count, total)
    }

    var next = 0_u64
    for range in stored.components
    {
        let count = range.last == Missing ? shape.positions.count : cast(u64, range.last) - range.first + 1
        for offset in count
        {
            let vertex = range.first + cast(u32, offset)
            if not shape.positions.contains(vertex)
            {
                fail invalidError("Maya blend shape target moves missing vertex %", vertex)
            }

            let delta = stored.points[next] * scale(vertex)
            if not delta.isFinite()
            {
                fail InvalidFormatError{"Maya blend shape offsets exceed the finite range"}
            }

            discard offsets.add(vertex, delta)
            next += 1
        }
    }

    return true
}
