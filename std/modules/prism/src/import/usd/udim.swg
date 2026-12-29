#global namespace Usd

using Core, Core.Math

// Part of the path of a tiled texture that stands for the number of the tile.
private const UdimTag = "<UDIM>"

// Tiles on each side of the grid that UDIM numbers cover, from 1001 at the origin to 1100.
private const TilesPerSide = 10_s32

// Placements of tiled textures that one material can mix.
private const MaxTileSpaces = 4_u64

// Placements of tiled textures that the looks of one primitive can mix.
private const MaxCutSpaces = 16_u64

// Distance to the border of a tile below which a coordinate is on it, in tiles.
private const BorderTolerance = 1e-5_f32

private const CancellationTriangle = 16384_u64

// Where tiled textures are read: coordinates whose integer part selects the tile.
struct TileSpace
{
    texCoord:  u32     // Texture coordinate set of the primitives.
    transform: TextureTransform     // Mapping applied to the set first.
}

// The tile that each [[TileSpace]] of a material selects: 1 for tile 1001, zero outside the grid.
// A tile space that is not cut selects none.
alias TileKey = [MaxTileSpaces] u8

// A material that reads tiled textures. It stands for one material of the scene per tile.
struct TiledMaterial
{
    source:        u32     // Prim of the USD material.
    spaces:        Array!{TileSpace}
    texCoordNames: Array!{String}           // Primvars of the texture coordinate sets.
    tangentSet:    u32 = Swag.U32.Max       // Set that orients the normal map, or `Swag.U32.Max` without one.
    isPlaced:      bool     // Whether the first material of the scene has its tile.
    materials:     HashTable!{u32, u32}     // Material of the scene by [[TileKey]].
}

// A part of a primitive, and the tile it is in for each of the spaces it was cut by.
private struct TiledPart
{
    primitive: Primitive
    tiles:     [MaxCutSpaces] u8
}

// Cuts the triangles of a primitive along the borders of the tiles.
private struct TileCutter
{
    primitive:   *Primitive               // Grows by one vertex per cut edge.
    coordinates: Array!{Vector2}          // Tile coordinates of each vertex, V up.
    indices:     [101] Array!{u32}        // Triangles by tile, the ones outside the grid first.
    edges:       HashTable!{u64, u32}     // Number of each cut edge by its two vertices.
    cuts:        HashTable!{u64, u32}     // Vertex by edge and border.
}

// Returns the cells that three or more coordinates cover, -1 and `TilesPerSide` for the outside.
private func cellsOf(least, greatest: f32)->struct { first: s32, last: s32 }
{
    const Outside = cast(f32, TilesPerSide)
    let first = Math.clamp(Math.floor(least + BorderTolerance), -1, Outside)
    let last  = Math.clamp(Math.ceil(greatest - BorderTolerance) - 1, -1, Outside)
    return {cast(s32, first), cast(s32, Math.max(first, last))}
}

private func along(coordinate: Vector2, isVertical: bool)->f32 => isVertical ? coordinate.y : coordinate.x

private func selected!{T}(values: [..] const T, vertices: [..] const u32, width = 1_u64)->Array!{T}
{
    var result: #returntype
    if not values.count
    {
        return result
    }

    result.reserve(vertices.count * width)
    for vertex in vertices
    {
        result.add(values[vertex * width until (vertex + 1) * width])
    }

    return result
}

// Returns the primitive of the triangles `indices` of `source`, with the vertices they use.
private func partOf(source: *const Primitive, indices: [..] const u32)->Primitive
{
    var result:   #returntype
    var numbers:  Array!{u32}     // New index of each vertex, plus one.
    var vertices: Array!{u32}
    numbers.resize(source.positions.count)
    result.indices.reserve(indices.count)
    for index in indices
    {
        if not numbers[index]
        {
            vertices.add(index)
            numbers[index] = cast(u32, vertices.count)
        }

        result.indices.add(numbers[index] - 1)
    }

    let kept = vertices.toSlice()
    result.material  = source.material
    result.variants  = source.variants
    result.positions = selected(source.positions.toSlice(), kept)
    result.normals   = selected(source.normals.toSlice(), kept)
    result.tangents  = selected(source.tangents.toSlice(), kept)
    result.colors    = selected(source.colors.toSlice(), kept)
    for set in source.texCoordSets
    {
        result.texCoordSets.add(selected(set.toSlice(), kept))
    }

    for set in source.influences
    {
        result.influences.add({selected(set.joints.toSlice(), kept, 4), selected(set.weights.toSlice(), kept)})
    }

    for target in source.targets
    {
        result.targets.add({
            selected(target.positions.toSlice(), kept),
            selected(target.normals.toSlice(), kept),
            selected(target.tangents.toSlice(), kept)})
    }

    return result
}

// Returns the factor that makes `direction` a unit vector, one when it has no length.
private func scaleToUnit(direction: Vector3)->f32
{
    let length = direction.length()
    return length > 0 ? 1 / length : 1
}

// Appends to `values` the element `t` of the way from element `a` to element `b`, times `scale`.
private func addBetween!{T}(values: *Array!{T}, a, b: u32, t: f32, scale = 1_f32)
{
    if not values.isEmpty()
    {
        let from  = values[a]
        let other = values[b]
        values.add((from * (1 - t) + other * t) * scale)
    }
}

// Appends a vertex `t` of the way from vertex `a` to vertex `b`.
private func addVertexBetween(primitive: *Primitive, a, b: u32, t: f32)
{
    addBetween(ref primitive.positions, a, b, t)
    addBetween(ref primitive.colors, a, b, t)
    for ref set in primitive.texCoordSets
    {
        addBetween(set, a, b, t)
    }

    // The offsets of a direction follow its length, so that a morphed vertex keeps the direction
    // between those of both ends.
    var normalScale  = 1_f32
    var tangentScale = 1_f32
    if not primitive.normals.isEmpty()
    {
        let normal = primitive.normals[a] * (1 - t) + primitive.normals[b] * t
        normalScale = scaleToUnit(normal)
        primitive.normals.add(normal * normalScale)
    }

    if not primitive.tangents.isEmpty()
    {
        let first   = primitive.tangents[a]
        let blend   = first * (1 - t) + primitive.tangents[b] * t
        let tangent = Vector3{blend.x, blend.y, blend.z}
        tangentScale = scaleToUnit(tangent)
        primitive.tangents.add({tangent.x * tangentScale, tangent.y * tangentScale, tangent.z * tangentScale, first.w})
    }

    for ref target in primitive.targets
    {
        addBetween(ref target.positions, a, b, t)
        addBetween(ref target.normals, a, b, t, normalScale)
        addBetween(ref target.tangents, a, b, t, tangentScale)
    }

    addInfluencesBetween(primitive, a, b, t)
}

// Appends the influences of such a vertex: the strongest joints of both, as many as the
// primitive has room for.
private func addInfluencesBetween(primitive: *Primitive, a, b: u32, t: f32)
{
    if primitive.influences.isEmpty()
    {
        return
    }

    var joints:  Array!{u16}
    var weights: Array!{f32}
    for end in [a, b]
    {
        for ref set in primitive.influences
        {
            let own = set.weights[end]
            for part, slot in [own.x, own.y, own.z, own.w]
            {
                let weight = part * (end == a ? 1 - t : t)
                if weight <= 0
                {
                    continue
                }

                let joint = set.joints[cast(u64, end) * 4 + slot]
                var known = 0_u64
                while known < joints.count and joints[known] != joint
                {
                    known += 1
                }

                if known == joints.count
                {
                    joints.add(joint)
                    weights.add(0)
                }

                weights[known] += weight
            }
        }
    }

    // Move the strongest joints first.
    let count = Math.min(joints.count, primitive.influences.count * 4)
    var total = 0_f32
    for slot in count
    {
        var strongest = slot
        for other in slot + 1 until joints.count where weights[other] > weights[strongest]
        {
            strongest = other
        }

        swap(ref joints[slot], ref joints[strongest])
        swap(ref weights[slot], ref weights[strongest])
        total += weights[slot]
    }

    for ref set, index in primitive.influences
    {
        var kept: [4] f32
        for slot in 4_u64
        {
            let from = index * 4 + slot
            set.joints.add(from < count ? joints[from] : 0)
            kept[slot] = from < count ? weights[from] / total : 0
        }

        set.weights.add({kept[0], kept[1], kept[2], kept[3]})
    }
}

private impl TileCutter
{
    func create(primitive: *Primitive, space: TileSpace)->TileCutter
    {
        var result = TileCutter{primitive: primitive}
        result.coordinates.reserve(primitive.positions.count)
        for coordinate in primitive.texCoords(space.texCoord)
        {
            let place = space.transform.apply(coordinate)
            result.coordinates.add({place.x, 1 - place.y})
        }

        return result
    }

    // Returns the vertex where the edge between `a` and `b` meets the border at `line`.
    mtd cutEdge(a, b: u32, line: s32, isVertical: bool)->u32
    {
        // Both triangles of an edge cut it at the same vertex.
        let first  = Math.min(a, b)
        let second = Math.max(a, b)
        let edge   = .edges.findOrAdd(Math.make64(first, second))
        if edge.value == 0
        {
            edge.value = cast(u32, .edges.count)
        }

        let key = Math.make64(edge.value, cast(u32, line) * 2 + (isVertical ? 1_u32 : 0))
        if let known = .cuts.tryFind(key)
        {
            return known.value
        }

        let start  = .coordinates[first]
        let end    = .coordinates[second]
        let border = cast(f32, line)
        let t      = (border - along(start, isVertical)) / (along(end, isVertical) - along(start, isVertical))
        let place  = start * (1 - t) + end * t
        let result = cast(u32, .coordinates.count)
        .coordinates.add(isVertical ? Vector2{place.x, border} : Vector2{border, place.y})
        addVertexBetween(.primitive, first, second, t)
        .cuts.add(key, result)
        return result
    }

    // Splits the convex `polygon` at the border `line` into the part before it and the one after.
    mtd cutPolygon(polygon: [..] const u32, line: s32, isVertical: bool)->[2] Array!{u32}
    {
        func sideOf(coordinate: Vector2, line: s32, isVertical: bool)->s32
        {
            let distance = along(coordinate, isVertical) - cast(f32, line)
            return Math.abs(distance) <= BorderTolerance ? 0 : (distance < 0 ? -1 : 1)
        }

        var result: #returntype
        for vertex, index in polygon
        {
            let next  = polygon[(index + 1) % polygon.count]
            let side  = sideOf(.coordinates[vertex], line, isVertical)
            let other = sideOf(.coordinates[next], line, isVertical)
            if side <= 0
            {
                result[0].add(vertex)
            }

            if side >= 0
            {
                result[1].add(vertex)
            }

            if side * other < 0
            {
                let cut = .cutEdge(vertex, next, line, isVertical)
                result[0].add(cut)
                result[1].add(cut)
            }
        }

        return result
    }

    // Returns the cells that `polygon` covers on one axis.
    mtd const cellsAlong(polygon: [..] const u32, isVertical: bool)->struct { first: s32, last: s32 }
    {
        var least    = Swag.F32.Max
        var greatest = -Swag.F32.Max
        for vertex in polygon
        {
            let value = along(.coordinates[vertex], isVertical)
            least    = Math.min(least, value)
            greatest = Math.max(greatest, value)
        }

        return cellsOf(least, greatest)
    }

    // Cuts one convex polygon at every border of an axis it crosses. The last cut leaves a strip
    // per column, which is cut into rows, then stored.
    mtd distribute(polygon: Array!{u32}, isVertical: bool, column: s32)
    {
        var rest  = polygon
        let cells = .cellsAlong(polygon.toSlice(), isVertical)
        for cell in cells.first to cells.last
        {
            var part: Array!{u32}
            if cell == cells.last
            {
                part = #move rest
            }
            else
            {
                var sides = .cutPolygon(rest.toSlice(), cell + 1, isVertical)
                part = #move sides[0]
                rest = #move sides[1]
            }

            if part.count < 3
            {
                continue
            }

            if not isVertical
            {
                .distribute(part, true, cell)
                continue
            }

            .store(part.toSlice(), column, cell)
        }
    }

    mtd store(polygon: [..] const u32, column, row: s32)
    {
        let isInside  = column >= 0 and column < TilesPerSide and row >= 0 and row < TilesPerSide
        let triangles = ref .indices[isInside ? cast(u64, 1 + column + row * TilesPerSide) : 0]
        for index in 2 until polygon.count
        {
            triangles.add(polygon[0])
            triangles.add(polygon[index - 1])
            triangles.add(polygon[index])
        }
    }

    // Cuts every triangle, within the vertex and index budgets of `reader`.
    mtd run(reader: *SceneReader, prim: u32) fail
    {
        let triangleCount = .primitive.triangleCount()
        for triangle in triangleCount
        {
            if triangle % CancellationTriangle == CancellationTriangle - 1
            {
                try checkImportCancellation("USD")
            }

            let corners   = .primitive.indices[triangle * 3 until triangle * 3 + 3]
            var isBounded = true
            for corner in corners where not .coordinates[corner].isFinite()
            {
                isBounded = false
            }

            if not isBounded
            {
                .store(corners, -1, -1)
                continue
            }

            // Most triangles stay in one tile.
            let columns = .cellsAlong(corners, false)
            let rows    = .cellsAlong(corners, true)
            if columns.first == columns.last and rows.first == rows.last
            {
                .store(corners, columns.first, rows.first)
                continue
            }

            var polygon: Array!{u32}
            polygon.add(corners)
            .distribute(polygon, false, 0)
            try reader.checkBudget(prim, .coordinates.count, triangleCount * 3)
        }
    }
}

impl SceneReader
{
    // Splits the primitives of the gprim `prim` whose material reads tiled textures: one part per
    // tile, with materials that read the images of that tile, for each variant too.
    //
    // A triangle over several tiles is cut at their borders. A material reads the grid of 100
    // tiles that OpenUSD does; a part outside of it, or in a tile without a file, shows what the
    // texture nodes fall back to.
    mtd splitTiles(prim: u32, primitives: *Array!{Primitive}) fail
    {
        var isTiled: bool
        for ref primitive in primitives
        {
            isTiled = isTiled or not .cutSpaces(primitive).isEmpty()
        }

        if not isTiled
        {
            return
        }

        let builder = .builder
        var result: Array!{Primitive}
        for ref primitive in primitives
        {
            let spaces = .cutSpaces(primitive)
            if spaces.isEmpty()
            {
                result.add(#move deref primitive)
                continue
            }

            // The parts count in the place of the whole.
            builder.vertexCount -= primitive.positions.count
            builder.indexCount  -= primitive.indices.count
            .orientTiles(primitive)
            var parts: Array!{TiledPart}
            parts.add(TiledPart{primitive: #move deref primitive})
            for space, index in spaces
            {
                parts = try .cutParts(prim, #move parts, space, index)
            }

            for ref part in parts
            {
                part.primitive.material = try .materials.materialIn(part.primitive.material, spaces.toSlice(), part.tiles)
                for ref mapping in part.primitive.variants
                {
                    mapping.material = try .materials.materialIn(mapping.material, spaces.toSlice(), part.tiles)
                }

                try .checkBudget(prim, part.primitive.positions.count, part.primitive.indices.count)
                builder.vertexCount += part.primitive.positions.count
                builder.indexCount  += part.primitive.indices.count
                result.add(#move part.primitive)
            }
        }

        deref primitives = #move result
    }

    // Returns the tile spaces of all the looks of `primitive`.
    private mtd cutSpaces(primitive: *const Primitive)->Array!{TileSpace}
    {
        var result: #returntype
        for look in 1 + primitive.variants.count
        {
            let material = look ? primitive.variants[look - 1].material : primitive.material
            if let known = .materials.tiled.tryFind(material)
            {
                for space in known.value.spaces where not result.contains(deref space)
                {
                    if result.count == MaxCutSpaces
                    {
                        .builder.ignore("USD texture tiles placed in more than 16 ways by material variants")
                        return result
                    }

                    result.add(space)
                }
            }
        }

        return result
    }

    // Generates the tangents of `primitive` when the first of its looks that reads some is tiled:
    // the material that stands for the tiles does not tell.
    private mtd orientTiles(primitive: *Primitive)
    {
        for look in 1 + primitive.variants.count
        {
            let material = look ? primitive.variants[look - 1].material : primitive.material
            let known    = .materials.tiled.tryFind(material)
            if known != null and known.value.tangentSet != Swag.U32.Max
            {
                primitive.generateTangents(known.value.tangentSet)
                return
            }

            if .builder.scene.materials[material].readsTangentFrame()
            {
                return
            }
        }
    }

    // Splits each of `parts` over the tiles of `space`, the one of number `index`.
    private mtd cutParts(prim: u32, parts: #move Array!{TiledPart}, space: TileSpace, index: u64)->Array!{TiledPart} fail
    {
        var result:      #returntype
        var vertexCount: u64
        var indexCount:  u64
        for ref part in parts
        {
            if part.primitive.texCoords(space.texCoord).count != part.primitive.positions.count
            {
                // Without coordinates, a texture is read at the origin.
                part.tiles[index] = 1
                result.add(#move deref part)
                continue
            }

            var cutter = TileCutter.create(ref part.primitive, space)
            try cutter.run(me, prim)
            for triangles, tile in cutter.indices where not triangles.isEmpty()
            {
                var tiles = part.tiles
                tiles[index] = cast(u8, tile)
                var inside = partOf(ref part.primitive, triangles.toSlice())
                vertexCount += inside.positions.count
                indexCount  += inside.indices.count
                try .checkBudget(prim, vertexCount, indexCount)
                result.add({#move inside, tiles})
            }
        }

        return result
    }
}

impl MaterialReader
{
    // Returns what `material` becomes where the spaces `spaces` are in the tiles `tiles`.
    mtd materialIn(material: u32, spaces: [..] const TileSpace, tiles: [MaxCutSpaces] u8)->u32 fail
    {
        let known = .tiled.tryFind(material)
        if known == null
        {
            return material
        }

        var key: TileKey
        for space, slot in known.value.spaces
        {
            for other, index in spaces where deref other == deref space
            {
                key[slot] = tiles[index]
            }
        }

        return try .tileMaterial(material, key)
    }

    // Returns the material of the scene that `material` becomes in the tiles of `key`, created on
    // its first use.
    mtd tileMaterial(material: u32, key: TileKey)->u32 fail
    {
        let tiled  = ref .tiled.find(material).value
        let packed = deref cast(*const u32, ref key)
        if let known = tiled.materials.tryFind(packed)
        {
            return known.value
        }

        let scene    = ref .builder.scene
        var assembly = MaterialAssembly{reader: me, graph: {builder: .builder, code: .builder.timeStart}}
        assembly.spaces        = tiled.spaces
        assembly.tiles         = key
        assembly.texCoordNames = tiled.texCoordNames
        assembly.assemble(tiled.source)
        assembly.material.doubleSided = scene.materials[material].doubleSided

        // A tile without a file has other factors than its neighbors, so each has its channels.
        let channels = try assembly.animate()

        // The first tile takes the place that the material holds in the scene.
        var result = material
        if tiled.isPlaced
        {
            result = cast(u32, scene.materials.count)
            scene.materials.add(#move assembly.material)
        }
        else
        {
            tiled.isPlaced = true
            scene.materials[material] = #move assembly.material
        }

        .builder.attach(result, channels)
        tiled.materials.add(packed, result)
        return result
    }
}

impl MaterialAssembly
{
    // Lists where the tiled textures of the network are read, and gives every primvar its set so
    // that all the tiles share them.
    mtd findTiles(surface: Surface)
    {
        var isTiled: bool
        for read in .graph.reads where read.path.contains(UdimTag)
        {
            isTiled = true
        }

        if not isTiled or not .spaces.isEmpty()
        {
            return
        }

        for read in .graph.reads
        {
            let space = .spaceOf(read)
            if read.path.contains(UdimTag) and .spaceIndex(space) == .spaces.count
            {
                if .spaces.count == MaxTileSpaces
                {
                    .reader.builder.ignore("USD texture tiles placed in more than 4 ways")
                    continue
                }

                .spaces.add(space)
            }
        }

        for signal in [ref surface.clearcoatNormal, ref surface.normal] where signal.isTextured()
        {
            .tangentSet = .spaceOf(.graph.reads[signal.read]).texCoord
        }
    }

    // Returns the path of the file that `read` takes its texels from: the one of the tile being
    // assembled for a tiled texture, empty outside the tiles.
    mtd const filePath(read: TextureRead)->String
    {
        if not read.path.contains(UdimTag)
        {
            return read.path
        }

        let tile = .tileOf(read)
        var result: #returntype
        if tile
        {
            result = read.path
            result.replace(UdimTag, Format.toString("%", tile + 1000))
        }

        return result
    }

    // Returns the image source of `read`, or `NoImage` when it is unusable. Names a missing tile.
    mtd open(read: TextureRead)->u32
    {
        let path   = .filePath(read)
        let result = .reader.images.open(path)
        let tile   = .tileOf(read)
        if result == NoImage and tile
        {
            .reader.builder.ignore(Format.toString("USD texture tile %", tile + 1000))
        }
        else if result == NoImage and not path.isEmpty() and not Swag.isCancelled()
        {
            .reader.builder.ignore(Format.toString("USD texture '%' that cannot be read", read.path))
        }

        return result
    }

    // Returns how `read` places its texture: a tile is moved to the coordinates from zero to one,
    // and is not repeated.
    mtd const placementOf(read: TextureRead)->struct { transform: TextureTransform, wrapS: TextureWrap, wrapT: TextureWrap }
    {
        var transform = read.coordinates.toTextureTransform()
        let tile      = .tileOf(read)
        if not tile
        {
            return {transform, read.wrapS, read.wrapT}
        }

        // V goes down, so the tiles above are at negative coordinates.
        transform.offset.x -= cast(f32, (tile - 1) % cast(u32, TilesPerSide))
        transform.offset.y += cast(f32, (tile - 1) / cast(u32, TilesPerSide))
        return {transform, .ClampToEdge, .ClampToEdge}
    }

    // Returns the tile of `read` in the material being assembled, or zero.
    private mtd const tileOf(read: TextureRead)->u32
    {
        if .spaces.isEmpty() or not read.path.contains(UdimTag)
        {
            return 0
        }

        let transform = read.coordinates.toTextureTransform()
        for space, index in .spaces where space.transform == transform and
                                          .texCoordNames[space.texCoord] == read.coordinates.primvar
        {
            return .tiles[index]
        }

        return 0
    }

    // Returns the index in `spaces` of one equal to `space`, or their number.
    private mtd const spaceIndex(space: TileSpace)->u64
    {
        for known, index in .spaces where deref known == space
        {
            return index
        }

        return .spaces.count
    }

    private mtd spaceOf(read: TextureRead)->TileSpace
    {
        return {.setOf(read.coordinates.primvar), read.coordinates.toTextureTransform()}
    }
}
