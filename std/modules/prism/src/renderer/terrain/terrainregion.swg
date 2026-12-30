#global public

using Core, Core.Math

// A sample of a terrain surface in absolute world coordinates.
struct TerrainSample
{
    public
    {
        height:  f32     // Elevation in meters along +Y.
        tint:    Vector3 = {1, 1, 1}        // Linear RGB multiplier when the material has no layer palette.
        weights: Vector4 = {1, 0, 0, 0}     // RGBA paint weights for the terrain material's palette.
    }
}

// Supplies one deterministic surface sample for absolute X and Z in meters.
//
// A cook uses the same sampler across region borders and samples outside the region for normals and coarse paint.
alias TerrainSampler = func||(x: f64, z: f64)->TerrainSample fail

impl Primitive
{
    // Appends the upward-facing triangles of a square height field.
    // The leading `(quads + 1)` squared vertices are in row-major XZ order, with X varying fastest.
    mtd appendTerrainGridIndices(quads: u32) fail
    {
        if not quads or quads >= 65535 or (cast(u64, quads) + 1) * (cast(u64, quads) + 1) > .positions.count
        {
            fail Errors.BadParameterError{"invalid terrain grid dimensions"}
        }

        let side = quads + 1
        for row in quads
        {
            for column in quads
            {
                let a = cast(u32, row * side + column)
                let b = a + 1
                let c = a + side
                let cell: [6] u32 = [a, c, b, b, c, c + 1]
                .indices.add(cell)
            }
        }
    }
}

// Supplies a vertical offset in meters for a terrain vertex at absolute X and Z in meters.
//
// Use `spacing` to filter detail smaller than the current cascade can represent. The cook
// evaluates the function on both sides of edges to calculate normals and edge coverage.
// This offset changes the geometry used by the camera, shadows and traced lighting.
alias TerrainDisplacement = func||(x: f64, z: f64, spacing: f64)->f32 fail

// Controls the geometry and material shared by all cascades of a terrain region.
struct TerrainCookOptions
{
    public
    {
        cellSize:      u32 = 32                      // Width in meters of the finest tile.
        quads:         u32 = 32                      // Quads per tile side, a power of two in [2, 128].
        material:      u32 = NoMaterial              // An opaque material in the shared scene catalog.
        texturePeriod: u32 = 8                       // Distance in meters for one repeat in U and V.
        skirtDepth:    f32 = 0.25                    // Extra overlap in meters below the edge envelope.
        maxIndexBytes: u64 = 64 * 1024 * 1024        // Limit for the region index, excluding geometry.
        displacement:  maybe TerrainDisplacement     // Optional geometric detail filtered by cascade spacing.
    }
}

internal const TerrainMaxQuads = 128_u32
private const TerrainMaxLevel  = 30_u8

internal func terrainTileCount(level: u8)->u64 => ((1_u64 << (2 * (cast(u32, level) + 1))) - 1) / 3

internal func terrainQuadrant(cell: WorldCell, level: u8)->u32
{
    let shift = level - 1
    return cast(u32, (cell.x >> shift) & 1) | (cast(u32, (cell.z >> shift) & 1) << 1)
}

internal func terrainGridQuads(file: *const PrimitiveFile)->u32
{
    // The surface is square, with four additional strips of vertices for the skirts.
    let side = cast(u32, Math.sqrt(cast(f64, file.vertexCount) + 4)) - 2
    if side < 3 or side > TerrainMaxQuads + 1 or cast(u64, side) * (side + 4) != file.vertexCount
    {
        return 0
    }

    let quads = side - 1
    return file.indexCount == 6 * cast(u64, quads) * (quads + 4) ? quads : 0
}

internal func terrainChildOrigin(origin: WorldCell, level: u8, quadrant: u32)->WorldCell
{
    let half = 1_s32 << (level - 1)
    return {origin.x + (quadrant & 1 ? half : 0), origin.z + (quadrant & 2 ? half : 0)}
}

private func validTerrainOrigin(origin: WorldCell, level: u8)->bool
{
    let mask = (1_u32 << level) - 1
    return not ((cast #bit (u32, origin.x) | cast #bit (u32, origin.z)) & mask)
}

private struct TerrainCoarseEdge
{
    corner: s64
    low:    f32
    high:   f32
    valid:  bool
}

private struct TerrainSkirtEdge
{
    across:      s64
    level:       u8
    alongX:      bool
    backward:    bool
    hasPrevious: bool
    endpoints:   [TerrainMaxLevel] f32
    coarser:     [TerrainMaxLevel + 1] TerrainCoarseEdge
}

private struct TerrainCook
{
    options:   TerrainCookOptions
    sample:    TerrainSampler
    layered:   bool
    macro:     bool
    rootLevel: u8
    nodes:     Array!{HlodCell}
    errors:    Array!{f32}
    blocks:    Array!{HlodOutput}
    spool:     HlodSpool
}

private impl TerrainCook
{
    mtd const readSample(x, z, spacing: f64)->TerrainSample fail
    {
        var point = try .sample(x, z)
        if let displacement = .options.displacement
        {
            point.height += try displacement(x, z, spacing)
        }

        if not Math.isFinite(point.height) or
           not Math.isFinite(point.height - .options.skirtDepth) or
           not Math.isFinite(point.tint.x) or
           not Math.isFinite(point.tint.y) or
           not Math.isFinite(point.tint.z)
        {
            fail Errors.BadParameterError{"terrain samples must be finite"}
        }

        if .layered
        {
            try validatePaint(point.weights)
        }

        return point
    }

    func validatePaint(weights: Vector4) fail
    {
        if not Math.isFinite(weights.x) or
           not Math.isFinite(weights.y) or
           not Math.isFinite(weights.z) or
           not Math.isFinite(weights.w) or
           weights.x < 0 or
           weights.y < 0 or
           weights.z < 0 or
           weights.w < 0
        {
            fail Errors.BadParameterError{"terrain layer weights must be finite and nonnegative"}
        }
    }

    mtd const readPaint(x, z: f64)->Vector4 fail
    {
        let weights = (try .sample(x, z)).weights
        try validatePaint(weights)
        return weights
    }

    func paintChange(left, right: Vector4)->f32
    {
        let delta = left - right
        return Math.max(Math.max(Math.abs(delta.x), Math.abs(delta.y)),
                        Math.max(Math.abs(delta.z), Math.abs(delta.w)))
    }

    // Preserve a broad transition already resolved by the coarse lattice. A narrow mark
    // at a vertex can differ strongly from its area average without a step across it.
    mtd const coarsePaint(x, z, spacing: f64, original, filtered: Vector4)->Vector4 fail
    {
        let change = paintChange(original, filtered)
        if change == 0 or change >= 0.5
        {
            return filtered
        }

        let left  = try .readPaint(x - spacing, z)
        let right = try .readPaint(x + spacing, z)
        if paintChange(left, right) >= 0.5
        {
            return original
        }

        let near = try .readPaint(x, z - spacing)
        let far  = try .readPaint(x, z + spacing)
        return paintChange(near, far) >= 0.5 ? original : filtered
    }

    // Integrate the fine paint lattice with separable tent weights centered on the coarse
    // vertices. Each fine sample divides its weight between its neighbors, preserving the
    // integrated coverage of an isolated mark. Samples outside the tile make the kernel
    // identical at shared vertices. Reuse each horizontal sum for the two adjacent rows.
    mtd const paintGrid(firstX, firstZ: s64, level: u8, meters: f64)->Array!{Simd.F64x4} fail
    {
        let quads = cast(s64, .options.quads)
        let side  = quads + 1
        let step  = 1_s64 << level
        let end   = quads * step + step
        var result: #returntype
        result.resize(side * side)
        for z in 1 - step until end
        {
            let worldZ = cast(f64, firstZ + z) * meters
            var sums: [TerrainMaxQuads + 1] Simd.F64x4
            for x in 1 - step until end
            {
                let weights = try .readPaint(cast(f64, firstX + x) * meters, worldZ)
                let value   = cast(Simd.F64x4, [cast(f64, weights.x), weights.y, weights.z, weights.w])
                let column  = x >> level
                let offset  = x - column * step
                if column >= 0
                {
                    sums[column] += value * cast(f64, step - offset)
                }

                if column < quads and offset
                {
                    sums[column + 1] += value * cast(f64, offset)
                }
            }

            let row    = z >> level
            let offset = z - row * step
            for column in side
            {
                if row >= 0
                {
                    result[row * side + column] += sums[column] * cast(f64, step - offset)
                }

                if row < quads and offset
                {
                    result[(row + 1) * side + column] += sums[column] * cast(f64, offset)
                }
            }
        }

        let area  = cast(f64, step) * cast(f64, step)
        let scale = 1 / (area * area)
        for ref weight in result
        {
            deref weight *= scale
        }

        return result
    }

    mtd const readFinestRow(row: [..] TerrainSample, firstX, z: s64, spacing: f64) fail
    {
        let worldZ = cast(f64, z) * spacing
        for ref sample, column in row
        {
            let worldX = cast(f64, firstX + cast(s64, column)) * spacing
            deref sample = try .readSample(worldX, worldZ, spacing)
        }
    }

    mtd const buildTile(origin: WorldCell, level: u8)->Primitive fail
    {
        let quads      = .options.quads
        let side       = quads + 1
        let width      = cast(f64, .options.cellSize) * cast(f64, 1_u32 << level)
        let spacing    = width / cast(f64, quads)
        let normalStep = cast(f64, .options.cellSize) / cast(f64, quads)
        let step       = 1_s64 << level
        let firstX     = cast(s64, origin.x) * quads
        let firstZ     = cast(s64, origin.z) * quads
        let startX     = cast(s64, origin.x) * .options.cellSize
        let startZ     = cast(s64, origin.z) * .options.cellSize
        let period     = cast(s64, .options.texturePeriod)
        let phase      = .macro ? period * 256 : period
        let uvX        = (startX % phase + phase) % phase
        let uvZ        = (startZ % phase + phase) % phase

        var part = Primitive{material: .options.material}
        part.texCoordSets.resize(1)
        let coords   = ref part.texCoordSets[0]
        let vertices = side * side + 4 * (quads + 1)
        part.positions.reserve(vertices)
        part.normals.reserve(vertices)
        part.tangents.reserve(vertices)
        part.colors.reserve(vertices)
        part.indices.reserve(6 * (quads * quads + 4 * quads))
        coords.reserve(vertices)

        var paint: Array!{Simd.F64x4}
        if .layered and level
        {
            paint = try .paintGrid(firstX, firstZ, level, normalStep)
        }

        // At finest spacing the normal stencil shares the surface lattice. Roll three
        // rows so the two outside rows need only their vertical-stencil samples.
        var rows: [3] [TerrainMaxQuads + 3] TerrainSample
        if not level
        {
            try .readFinestRow(rows[0][1 until side + 1], firstX, firstZ - 1, spacing)
            try .readFinestRow(rows[1][0 until side + 2], firstX - 1, firstZ, spacing)
        }

        for row in side
        {
            let z        = cast(f64, row) * spacing
            let sampleZ  = firstZ + cast(s64, row) * step
            let worldZ   = cast(f64, sampleZ) * normalStep
            let nearRow  = row % 3
            let pointRow = (row + 1) % 3
            let farRow   = (row + 2) % 3
            if not level
            {
                if row < quads
                {
                    try .readFinestRow(rows[farRow][0 until side + 2], firstX - 1, sampleZ + 1, spacing)
                }
                else
                {
                    try .readFinestRow(rows[farRow][1 until side + 1], firstX, sampleZ + 1, spacing)
                }
            }

            for column in side
            {
                let x = cast(f64, column) * spacing
                var sample: TerrainSample
                var worldX: f64
                var left, right, near, far: f32
                if not level
                {
                    sample = rows[pointRow][column + 1]
                    left   = rows[pointRow][column].height
                    right  = rows[pointRow][column + 2].height
                    near   = rows[nearRow][column + 1].height
                    far    = rows[farRow][column + 1].height
                }
                else
                {
                    let sampleX = firstX + cast(s64, column) * step
                    worldX = cast(f64, sampleX) * normalStep
                    sample = try .readSample(worldX, worldZ, spacing)
                    left   = (try .readSample(cast(f64, sampleX - 1) * normalStep, worldZ, spacing)).height
                    right  = (try .readSample(cast(f64, sampleX + 1) * normalStep, worldZ, spacing)).height
                    near   = (try .readSample(worldX, cast(f64, sampleZ - 1) * normalStep, spacing)).height
                    far    = (try .readSample(worldX, cast(f64, sampleZ + 1) * normalStep, spacing)).height
                }

                let riseX  = cast(f64, right) - cast(f64, left)
                let riseZ  = cast(f64, far) - cast(f64, near)
                let scale  = 2 * normalStep
                let norm   = Math.sqrt(riseX * riseX + scale * scale + riseZ * riseZ)
                let length = Math.sqrt(riseX * riseX + scale * scale)
                part.positions.add({cast(f32, x), sample.height, cast(f32, z)})
                part.normals.add({cast(f32, -riseX / norm), cast(f32, scale / norm), cast(f32, -riseZ / norm)})
                part.tangents.add({cast(f32, scale / length), cast(f32, riseX / length), 0, -1})
                var color = .layered ? sample.weights : Vector4{sample.tint.x, sample.tint.y, sample.tint.z, 1}
                if not paint.isEmpty()
                {
                    let weight   = paint[row * side + column]
                    let filtered = Vector4{cast(f32, weight[0]), cast(f32, weight[1]), cast(f32, weight[2]), cast(f32, weight[3])}
                    color = try .coarsePaint(worldX, worldZ, spacing, color, filtered)
                }

                part.colors.add(color)
                coords.add({cast(f32, (cast(f64, uvX) + x) / cast(f64, period)), cast(f32, (cast(f64, uvZ) + z) / cast(f64, period))})
            }
        }

        try part.appendTerrainGridIndices(quads)
        try .appendSkirt(ref part, origin, level, 0, 1)
        try .appendSkirt(ref part, origin, level, cast(s32, quads), cast(s32, side))
        try .appendSkirt(ref part, origin, level, cast(s32, side * side - 1), -1)
        try .appendSkirt(ref part, origin, level, cast(s32, quads * side), -cast(s32, side))

        return part
    }

    mtd const edgeHeight(edge: *const TerrainSkirtEdge, along: s64, meters, spacing: f64)->f32 fail
    {
        let a      = cast(f64, along) * meters
        let b      = cast(f64, edge.across) * meters
        let sample = try .readSample(edge.alongX ? a : b, edge.alongX ? b : a, spacing)
        return sample.height
    }

    // Displacement may change the height at the same lattice point with cascade spacing.
    // The finer endpoint and the enclosing coarse segment are shared only within their cascade.
    mtd const edgeMinimum(first: s64, height: f32, edge: *TerrainSkirtEdge)->f32 fail
    {
        let step   = 1_s64 << edge.level
        let meters = cast(f64, .options.cellSize) / cast(f64, .options.quads)
        var lowest = height
        if .options.displacement
        {
            for finer in edge.level
            {
                let stride  = 1_s64 << finer
                let spacing = cast(f64, stride) * meters
                let start   = edge.hasPrevious and not edge.backward ? edge.endpoints[finer] : try .edgeHeight(edge, first, meters, spacing)
                lowest = Math.min(lowest, start)
                for offset in 1_s64 until step / stride
                {
                    lowest = Math.min(lowest, try .edgeHeight(edge, first + offset * stride, meters, spacing))
                }

                let end = edge.hasPrevious and edge.backward ? edge.endpoints[finer] : try .edgeHeight(edge, first + step, meters, spacing)
                lowest = Math.min(lowest, end)
                edge.endpoints[finer] = edge.backward ? start : end
            }
        }
        else
        {
            for offset in 1_s64 until step
            {
                lowest = Math.min(lowest, try .edgeHeight(edge, first + offset, meters, meters))
            }
        }

        for cascade in edge.level + 1 to .rootLevel
        {
            let coarse = 1_s64 << cascade
            if edge.across & (coarse * .options.quads - 1)
            {
                break
            }

            let corner = first & ~(coarse - 1)
            let range  = ref edge.coarser[cascade]
            if not range.valid or range.corner != corner
            {
                let spacing = cast(f64, coarse) * meters
                let low     = try .edgeHeight(edge, corner, meters, spacing)
                let high    = try .edgeHeight(edge, corner + coarse, meters, spacing)
                deref range = {corner, low, high, true}
            }

            let point        = range.high < range.low ? first + step : first
            let mix          = cast(f64, point - corner) / cast(f64, coarse)
            let interpolated = cast(f64, range.low) + (cast(f64, range.high) - range.low) * mix
            lowest = Math.min(lowest, cast(f32, interpolated))
        }

        edge.hasPrevious = true
        return lowest
    }

    mtd const appendSkirt(part: *Primitive, origin: WorldCell, level: u8, start, step: s32) fail
    {
        let quads  = cast(s32, .options.quads)
        let side   = quads + 1
        let stride = 1_s64 << level
        let base   = cast(u32, part.positions.count)
        let alongX = Math.abs(step) == 1
        let firstX = cast(s64, origin.x) * quads
        let firstZ = cast(s64, origin.z) * quads
        let across = alongX ? firstZ + (start / side) * stride : firstX + (start % side) * stride
        var edge   = TerrainSkirtEdge{across, level, alongX, backward: step < 0}
        var previousMinimum = Swag.F32.Max
        for offset in quads + 1
        {
            let top      = start + cast(s32, offset) * step
            var position = part.positions[top]
            var minimum  = position.y
            if offset < quads
            {
                let next  = top + step
                let lower = Math.min(top, next)
                let along = alongX ? firstX + (lower % side) * stride : firstZ + (lower / side) * stride
                minimum = try .edgeMinimum(along, Math.min(position.y, part.positions[next].y), ref edge)
                let bottom         = base + cast(u32, offset)
                let strip: [6] u32 = [cast(u32, top), cast(u32, next), bottom, cast(u32, next), bottom + 1, bottom]
                part.indices.add(strip)
            }

            position.y      = Math.min(minimum, previousMinimum) - .options.skirtDepth
            previousMinimum = minimum
            part.positions.add(position)
            part.normals.add(part.normals[top])
            part.tangents.add(part.tangents[top])
            part.colors.add(part.colors[top])
            let coord = part.texCoordSets[0][top]
            part.texCoordSets[0].add(coord)
        }
    }

    // A dyadic child subdivides the parent's triangles along the same diagonal.
    // The difference between the two surfaces is linear on each child triangle,
    // so the maximum occurs at one of its vertices. Skirts are excluded.
    mtd const childError(parent, child: [..] const Vector3, quadrant: u32)->f64
    {
        let quads = .options.quads
        let side  = quads + 1
        let baseX = (quadrant & 1) * quads
        let baseZ = (quadrant >> 1) * quads
        var error: f64
        for row in side
        {
            let z = baseZ + row
            for column in side
            {
                let x      = baseX + column
                let a      = (z >> 1) * side + (x >> 1)
                let dx     = x & 1
                let dz     = z & 1
                let b      = a + dx + dz * side
                let lo     = dx and dz ? a + 1 : a
                let hi     = dx and dz ? a + side : b
                let height = (cast(f64, parent[lo].y) + parent[hi].y) * 0.5
                error = Math.max(error, Math.abs(height - cast(f64, child[row * side + column].y)))
            }
        }

        return error
    }

    mtd addTile(firstMesh: u64, origin: WorldCell, level: u8, parent: [..] const Vector3 = [], quadrant: u32 = 0)->f64 fail
    {
        let index = .nodes.count
        var node  = HlodCell{origin, level}
        node.placements.add({cast(u32, firstMesh + index), Matrix4x4.createIdentity()})
        if level
        {
            let count = terrainTileCount(level - 1)
            for quadrant in 4_u32
            {
                node.children.add(index + 1 + quadrant * count)
            }
        }

        .nodes.add(#move node)
        .errors.add(0)

        var block = HlodOutput{partCount: 1}
        block.mesh.primitives.add(try .buildTile(origin, level))
        try .spool.store(ref block)
        let surface = #move block.mesh.primitives[0].positions
        block.mesh = {}
        .blocks.add(#move block)

        var error: f64
        if level
        {
            for child in 4_u32
            {
                let bound = try .addTile(firstMesh, terrainChildOrigin(origin, level, child), level - 1, surface.toSlice(), child)
                error = Math.max(error, bound)
            }
        }

        // Round the on-disk bound up without changing the exact zero of a planar tile.
        var stored = cast(f32, error)
        if cast(f64, stored) < error
        {
            stored = cast #bit (f32, (cast #bit (u32, stored)) + 1)
        }

        if not Math.isFinite(stored)
        {
            fail Errors.BadParameterError{"terrain geometric error exceeds the index range"}
        }

        .errors[index] = stored
        return error + (parent.count ? .childError(parent, surface.toSlice(), quadrant) : 0)
    }
}

impl Scene
{
    // Cooks an aligned square of height-field tiles to a new file without changing the scene.
    //
    // `origin` is the minimum X and Z in finest cells. The side is `2^level` cells and
    // both coordinates must be aligned to that side. Level zero is one finest tile.
    // Every level samples the original surface on an aligned lattice. Coarse layer weights
    // integrate the fine lattice across region borders and keep resolved paint transitions.
    // The cook holds a tile, its ancestor position grids, the regional index and a bounded
    // staging buffer. It publishes only a completed file.
    // Use the same sampling settings, source and material catalog across adjacent regions.
    // The overlap below each edge accounts for the finer samples and coarser interpolants that
    // can meet it. The optional displacement uses the sampling distance of each cascade.
    // Use repeating samplers for the material textures.
    // Invalid settings or samples report `BadParameterError`. Sampling and file errors propagate.
    mtd const writeTerrain(path: string, origin: WorldCell, level: u8, sample: TerrainSampler, options: TerrainCookOptions = {}) fail
    {
        if level > TerrainMaxLevel or
           not validTerrainOrigin(origin, level) or
           not options.cellSize or
           options.quads < 2 or
           options.quads > TerrainMaxQuads or
           (options.quads & (options.quads - 1)) or
           not options.texturePeriod or
           not Math.isFinite(options.skirtDepth) or
           options.skirtDepth < 0 or
           (options.material != NoMaterial and
            (options.material >= .materials.count or
             .materials[options.material].alphaMode != .Opaque or
             .materials[options.material].transmission != 0 or
             .materials[options.material].diffuseTransmission.factor != 0))
        {
            fail Errors.BadParameterError{"invalid terrain origin, level or surface settings"}
        }

        let count = terrainTileCount(level)
        try checkHlodIndex(count, count, options.maxIndexBytes)
        if count > NoMesh - .meshes.count
        {
            fail Errors.BadParameterError{"terrain exceeds the mesh index range"}
        }

        let layered = options.material != NoMaterial and .materials[options.material].terrain.layers[0] != NoMaterial
        if layered
        {
            try .validateTerrainMaterials()
            let period = .materials[options.material].terrain.triplanarPeriod
            if period != 0 and period != options.texturePeriod
            {
                fail Errors.BadParameterError{"terrain triplanar period must match the terrain texture period"}
            }
        }

        let macro = layered and .materials[options.material].terrain.macroVariation > 0
        var cook = TerrainCook{options: options, sample: sample, layered: layered, macro: macro, rootLevel: level, spool: {destination: path, limit: 8 * 1024 * 1024}}
        cook.nodes.reserve(count)
        cook.blocks.reserve(count)
        cook.errors.reserve(count)
        discard try cook.addTile(.meshes.count, origin, level)
        discard try writeHlodLevel(path,
                                   options.cellSize,
                                   me,
                                   cook.nodes.toSlice(),
                                   ref cook.blocks,
                                   options.maxIndexBytes,
                                   spool: ref cook.spool,
                                   terrainErrors: cook.errors.toSlice())
    }
}

internal struct TerrainTileError
{
    meters: f32
    minY:   f32
    maxY:   f32
}

// A terrain index prepared on a loading thread. Its geometry remains in the source file.
#[Swag.NoCopy, Swag.Opaque]
struct TerrainRegion
{
    region: HlodRegion
    origin: WorldCell
    level:  u8
    errors: Array!{TerrainTileError}
}

impl TerrainRegion
{
    // Opens a file made by [[Prism.Scene.writeTerrain]], reading only its bounded index.
    //
    // `cellSize` is the width in meters used by the cook. Keep the file available until the
    // renderer releases its catalog. I/O and malformed or incompatible index errors propagate.
    func open(path: string, cellSize: u32, maxIndexBytes: u64 = 64 * 1024 * 1024)->TerrainRegion fail
    {
        var heights: Array!{f32}
        var region = try HlodRegion.openFile(path, cellSize, maxIndexBytes, ref heights)
        let origin = region.nodes[0].origin
        let level  = region.nodes[0].level
        if terrainTileCount(level) != region.nodes.count
        {
            fail Errors.InvalidFormatError{"incomplete terrain region"}
        }

        try validateTile(region.nodes.toSlice(), 0, origin, level)
        var errors: Array!{TerrainTileError}
        errors.reserve(heights.count)
        for height, index in heights
        {
            let bounds = region.catalog.meshes[index].primitives[0].deferred.bounds
            errors.add({height, bounds.min.y, bounds.max.y})
        }

        return {#move region, origin, level, errors: #move errors}
    }

    private func validateTile(nodes: [..] const HlodCell, index: u64, origin: WorldCell, level: u8) fail
    {
        let tile = ref nodes[index]
        if tile.level != level or
           tile.origin.id() != origin.id() or
           tile.children.count != (level ? 4 : 0)
        {
            fail Errors.InvalidFormatError{"invalid terrain tile layout"}
        }

        if level
        {
            let count = terrainTileCount(level - 1)
            for quadrant in 4_u32
            {
                let child = index + 1 + quadrant * count
                if tile.children[quadrant] != child
                {
                    fail Errors.InvalidFormatError{"invalid terrain child index"}
                }

                try validateTile(nodes, child, terrainChildOrigin(origin, level, quadrant), level - 1)
            }
        }
    }

    // Returns the region's lower corner in absolute finest cells.
    mtd const cellOrigin()->WorldCell => .origin

    // Returns the coarsest level, whose width is two to this power in finest cells.
    mtd const rootLevel()->u8 => .level

    // Reads one finest tile as cell-local [[Prism.Scatter.Triangle]] receivers for offline placement.
    //
    // The receivers are the cooked ground triangles, with their original heights and diagonal.
    // Use this on a loading thread before mounting the region. Skirts are excluded. When
    // `layers` is nonzero, its low four bits select the painted layers that contribute density.
    // The result owns its geometry. A cell outside the region or a region already consumed by
    // mounting fails with BadParameterError. File and decode errors propagate.
    mtd const scatterSurface(cell: WorldCell, layers: u8 = 0)->Array!{Scatter.Triangle} fail
    {
        if .region.nodes.isEmpty() or .region.owner or (layers & 0xF0) or
           (cell.x >> .level) != (.origin.x >> .level) or (cell.z >> .level) != (.origin.z >> .level)
        {
            fail Errors.BadParameterError{"scatter surface needs a cell in an unmounted terrain region and a valid layer mask"}
        }

        var index: u64
        var level = .level
        while level
        {
            index = .region.nodes[index].children[terrainQuadrant(cell, level)]
            level -= 1
        }

        let mesh = .region.nodes[index].placements[0].mesh
        let file = ref .region.catalog.meshes[mesh].primitives[0].deferred
        let quads = terrainGridQuads(file)
        if not quads
        {
            fail Errors.InvalidFormatError{"invalid terrain receiver grid"}
        }

        let primitive = try readHlodSource(file)
        if layers and primitive.colors.count != primitive.positions.count
        {
            fail Errors.InvalidFormatError{"terrain receiver has no painted vertices"}
        }

        func density(color: Vector4, mask: u8)->f32
        {
            let selected = Vector4{mask & 1 ? 1 : 0, mask & 2 ? 1 : 0, mask & 4 ? 1 : 0, mask & 8 ? 1 : 0}
            let total = color.x + color.y + color.z + color.w
            return total > 1e-6 ? Math.clamp(color.dot(selected) / total, 0, 1) : selected.x
        }

        var result: #returntype
        let count = cast(u64, quads) * quads * 2
        result.reserve(count)
        for triangle in count
        {
            let a = primitive.indices[triangle * 3]
            let b = primitive.indices[triangle * 3 + 1]
            let c = primitive.indices[triangle * 3 + 2]
            let weight = layers ? (density(primitive.colors[a], layers) + density(primitive.colors[b], layers) + density(primitive.colors[c], layers)) / 3 : 1_f32
            result.add({primitive.positions[a], primitive.positions[b], primitive.positions[c], weight})
        }

        return result
    }
}
