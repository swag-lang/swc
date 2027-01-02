#global internal

using Core, Core.Math

// Head of a packed cluster page, followed by its indices, its vertices and its second stream ([[ClusterPage]]), as the shaders read it.
alias ClusterPageHead = Shading.ClusterPageHead

#assert(#sizeof(ClusterPageHead) == 64)

// The grid every cluster page of a primitive quantizes to: positions are whole multiples of
// `2^positionExponent` local units, texture coordinates of `2^texCoordExponent`, those of each
// further coordinate set of its exponent in `setExponents`, and each channel of the colors of
// its exponent in `colorExponents`. A value two pages hold decodes to the same float in both.
struct ClusterGrid
{
    positionExponent: s32
    texCoordExponent: s32
    setExponents:     [3] s32     // Coordinate sets after the first.
    colorExponents:   [4] s32     // Red, green, blue and alpha of the colors.
    exactPositions:   bool        // Positions do not fit a common grid without changing topology.
    normalLengths:    bool        // Preserve the relative lengths of interpolated vectors across all pages.
    tangentLengths:   bool
}

// The vertices, second stream and indices a cluster page decodes to, which own their arrays.
struct ClusterGeometry
{
    head:     StreamedGeometry
    vertices: Array!{Vertex}
    extras:   Array!{f32}
    indices:  Array!{u32}
}

impl ClusterGeometry
{
    // Returns the streams with the indices of the page.
    mtd const view()->GeometryView
    {
        return {vertices: .vertices.toSlice(),
                extras: .extras.toSlice(),
                indices: .indices.toSlice(),
                extraSets: .head.extraSets,
                hasColors: .head.hasColors,
                flatNormals: .head.flatNormals}
    }
}

private struct GridWeld
{
    first:  u32
    second: u32 // Zero when no pair welded.
}

impl ClusterGrid
{
    // Precision of the grid, as a share of the radius of the primitive's box, when no
    // simplification error asks for finer: about 17 bits across the box.
    const PositionPrecision = 1.0 / 32768.0
    const FinestPrecision   = 1.0 / 1048576.0     // Finest share the grid goes down to for a small error.
    const TexCoordExponent  = -16_s32             // A sixteenth of a texel of an 8192 texture, wherever the coordinates lie.

    // Steps a channel of the colors takes across its range: a step of its grid is the smallest
    // power of two above the range over this, so that a page holds a channel in at most 16 bits
    // and decodes it within half a step, at most the range over 65535. Linear colors need about
    // 12 bits across [0, 1] to keep the darkest steps of an 8-bit sRGB source apart (1/255 in
    // sRGB is 3e-4 linear), which 8 bits would merge; 16 bits keep that precision for HDR colors
    // whose range reaches 16.
    const ColorSteps = 65535.0

    // Grid coordinates stay below this magnitude, so that their differences fit 31 bits.
    const MaxMagnitude = 1_u64 << 30

    // Returns the grid of a primitive whose streams are `view` and whose finest simplification
    // error above zero is `finest`, zero for none. The step is a power of two at most the radius
    // of its box times `PositionPrecision`, and at most half `finest`, so that the quantization
    // never moves a vertex as far as the finest level of detail strays. Refine the preferred
    // step further when it would weld distinct vertices or collapse a triangle. Exact positions
    // are used if the grid needs more than 30 bits of magnitude to preserve the topology.
    // Every coordinate set has the step of the first, `2^TexCoordExponent`, and each channel of
    // the colors the smallest power of two above its range over `ColorSteps`, both coarser only
    // when a grid coordinate would leave 30 bits.
    func of(view: GeometryView, finest: f32)->ClusterGrid
    {
        // Ignore deviations smaller than the precision of the encoded directions.
        const UnitLengthTolerance = 0.001_f32
        var result: #returntype
        var box:      Bounds
        var largest:  f64
        var texCoord: f64
        for vertex in view.vertices
        {
            box.add(vertex.position)
            largest  = Math.max(largest, Math.max(Math.abs(cast(f64, vertex.position.x)), Math.max(Math.abs(cast(f64, vertex.position.y)), Math.abs(cast(f64, vertex.position.z)))))
            texCoord = Math.max(texCoord, Math.max(Math.abs(cast(f64, vertex.texCoord.x)), Math.abs(cast(f64, vertex.texCoord.y))))
        }

        // Only the vertices of triangles reach a page: an unused one must not choose its format.
        for index in view.indices
        {
            let vertex = view.vertices[index]
            result.normalLengths  = result.normalLengths or Math.abs(vertex.normal.lengthSquared() - 1) > UnitLengthTolerance
            result.tangentLengths = result.tangentLengths or Math.abs(vertex.tangent.xyz().lengthSquared() - 1) > UnitLengthTolerance
        }

        // The largest magnitude of each further set, and the range and magnitude of each channel.
        var sets:      [3] f64
        var colorLow:  [4] f64 = [Swag.F64.Max, Swag.F64.Max, Swag.F64.Max, Swag.F64.Max]
        var colorHigh: [4] f64 = [-Swag.F64.Max, -Swag.F64.Max, -Swag.F64.Max, -Swag.F64.Max]
        var colors:    [4] f64
        let floats = ClusterPage.extraFloatsOf(view.extraSets, view.hasColors)
        for vertex in view.vertices.count
        {
            for index in floats
            {
                let value = cast(f64, view.extras[vertex * floats + index])
                let field = Shading.extraField(view.extraSets, index)
                if field < ClusterPage.ColorField
                {
                    sets[field / 2] = Math.max(sets[field / 2], Math.abs(value))
                    continue
                }

                let channel = field - ClusterPage.ColorField
                colorLow[channel]  = Math.min(colorLow[channel], value)
                colorHigh[channel] = Math.max(colorHigh[channel], value)
                colors[channel]    = Math.max(colors[channel], Math.abs(value))
            }
        }

        let radius    = cast(f64, box.radius())
        var precision = radius * PositionPrecision
        if finest > 0
        {
            precision = Math.min(precision, Math.max(cast(f64, finest) * 0.5, radius * FinestPrecision))
        }

        // Keep both endpoints strictly inside the magnitude limit so their difference fits s32.
        let minimumStep = largest / cast(f64, MaxMagnitude - 1)
        let base        = exponentOf(minimumStep)
        let minimum     = cast(f64, Shading.powerOfTwo(base)) < minimumStep ? base + 1 : base
        result.normalLengths = result.normalLengths and not view.flatNormals
        result.positionExponent = Math.max(minimum, exponentOf(precision))
        if cast(f64, Shading.powerOfTwo(minimum)) >= minimumStep
        {
            result.preserveTopology(view, minimum)
        }
        else
        {
            result.exactPositions = true
        }

        result.texCoordExponent = Math.max(TexCoordExponent, exponentOf(texCoord / cast(f64, MaxMagnitude)) + 1)
        for set in 3
        {
            result.setExponents[set] = Math.max(TexCoordExponent, exponentOf(sets[set] / cast(f64, MaxMagnitude)) + 1)
        }

        for channel in 4
        {
            let range = Math.max(colorHigh[channel] - colorLow[channel], 0)
            result.colorExponents[channel] = Math.max(exponentOf(range / ColorSteps) + 1, exponentOf(colors[channel] / cast(f64, MaxMagnitude)) + 1)
        }

        return result
    }

    private mtd preserveTopology(view: GeometryView, minimum: s32)
    {
        // Reject coarse grids using a serial prefix before distributing the full scan.
        const MinParallelVertices = 1048576_u64
        const PrefixVertices      = 524288_u64
        let useParallel = view.vertices.count >= MinParallelVertices and Swag.workerCount() > 1
        let prefix      = useParallel ? PrefixVertices : view.vertices.count
        var capacity    = 1_u64
        while capacity < prefix * 2
        {
            capacity *= 2
        }

        var slots:   Array!{u32}
        var snapped: Array!{Vector3}
        slots.resize(capacity)
        snapped.resizeUninitialized(view.vertices.count)
        for
        {
            let next = nextTopologyGrid(view, .positionExponent, minimum, slots.toSlice(), snapped.toSlice(), prefix)
            if next == .positionExponent
            {
                return
            }

            if next < minimum
            {
                .exactPositions = true
                return
            }

            .positionExponent = next
            Memory.set(slots.storage(), 0, capacity * #sizeof(u32))
        }
    }

    // Compare the decoded floats, since rounding to f32 can merge even distinct grid integers.
    // On failure, skip any finer grid that still fails on the same pair or triangle.
    private func nextTopologyGrid(view: GeometryView, exponent, minimum: s32, slots: [..] u32, snapped: [..] Vector3, prefix: u64)->s32
    {
        let scale = cast(f64, Shading.powerOfTwo(-exponent))
        let step  = Shading.powerOfTwo(exponent)
        let mask  = slots.count - 1
        for vertex, index in view.vertices[until prefix]
        {
            let point = gridPosition(vertex.position, scale, step)
            snapped[index] = point
            var slot = cast(u64, Hash.hash32(point)) & mask
            while slots[slot] and snapped[slots[slot] - 1] != point
            {
                slot = (slot + 1) & mask
            }

            if not slots[slot]
            {
                slots[slot] = cast(u32, index + 1)
                continue
            }

            let previous = view.vertices[slots[slot] - 1].position
            if previous != vertex.position
            {
                return separatePositions(previous, vertex.position, exponent, minimum)
            }
        }

        let triangles = view.indices.count / 3
        let source = ref view
        if prefix == view.vertices.count
        {
            return checkTriangles(source, snapped, exponent, minimum, 0, triangles)
        }

        let weld = parallelWeld(source, exponent, snapped)
        if weld.second
        {
            let previous = view.vertices[weld.first].position
            let point = view.vertices[weld.second].position
            return separatePositions(previous, point, exponent, minimum)
        }

        const Run = 65536_u64
        let runs = (triangles + Run - 1) / Run
        var failures: Array!{s32}
        failures.resizeUninitialized(runs)
        let output = failures.storage()
        parallel for |source, snapped, exponent, minimum, triangles, output| run in runs
        {
            let start = run * Run
            output[run] = checkTriangles(source, snapped, exponent, minimum, start, Math.min(start + Run, triangles))
        }

        // Prefer the first failed triangle in source order, as in the serial path.
        for next in failures where next != exponent
        {
            return next
        }
        return exponent
    }

    private func separatePositions(a, b: Vector3, exponent, minimum: s32)->s32
    {
        var next = exponent - 1
        while next >= minimum and onGridPosition(a, next) == onGridPosition(b, next)
        {
            next -= 1
        }
        return next
    }

    // Partition by the high hash bits in input order. Each bucket has its own
    // small table and reports its first weld. The earliest of those welds is
    // the same pair the serial check would find.
    private func parallelWeld(view: *const GeometryView, exponent: s32, snapped: [..] Vector3)->GridWeld
    {
        const Run         = 32768_u64
        const BucketBits  = 7
        const Buckets     = 1_u64 << BucketBits
        const BucketShift = 32 - BucketBits
        let count = snapped.count
        let runs  = (count + Run - 1) / Run
        let scale = cast(f64, Shading.powerOfTwo(-exponent))
        let step  = Shading.powerOfTwo(exponent)
        var hashes, ordered: Array!{u32}
        hashes.resizeUninitialized(count)
        ordered.resizeUninitialized(count)
        var offsets: Array!{u64}
        offsets.resize(runs * Buckets)
        let keys   = hashes.storage()
        let output = ordered.storage()
        let rows   = offsets.storage()
        parallel for |view, count, scale, step, snapped, keys, rows| run in runs
        {
            let row   = rows + run * Buckets
            let start = run * Run
            for index in start until Math.min(start + Run, count)
            {
                let point = gridPosition(view.vertices[index].position, scale, step)
                let hash  = Hash.hash32(point)
                snapped[index] = point
                keys[index] = hash
                row[hash >> BucketShift] += 1
            }
        }

        var starts: [Buckets + 1] u64
        var next = 0_u64
        for bucket in Buckets
        {
            starts[bucket] = next
            for run in runs
            {
                let offset = rows + run * Buckets + bucket
                let size   = deref offset
                deref offset = next
                next += size
            }
        }
        starts[Buckets] = next

        parallel for |count, keys, rows, output| run in runs
        {
            let row   = rows + run * Buckets
            let start = run * Run
            for index in start until Math.min(start + Run, count)
            {
                let bucket = keys[index] >> BucketShift
                output[row[bucket]] = cast(u32, index)
                row[bucket] += 1
            }
        }

        let bounds = ref starts
        var failures: [Buckets] GridWeld
        let found = ref failures
        parallel for |view, snapped, keys, output, bounds, found| bucket in Buckets
        {
            let start = (deref bounds)[bucket]
            let end   = (deref bounds)[bucket + 1]
            var capacity = 1_u64
            while capacity < (end - start) * 2
            {
                capacity *= 2
            }
            var slots: Array!{u32}
            slots.resize(capacity)
            let mask = capacity - 1
            for at in start until end
            {
                let index = output[at]
                let point = snapped[index]
                var slot = cast(u64, keys[index]) & mask
                while slots[slot] and snapped[slots[slot] - 1] != point
                {
                    slot = (slot + 1) & mask
                }
                if not slots[slot]
                {
                    slots[slot] = index + 1
                    continue
                }
                let previous = slots[slot] - 1
                if view.vertices[previous].position != view.vertices[index].position
                {
                    (deref found)[bucket] = {first: previous, second: index}
                    break
                }
            }
        }

        var earliest: GridWeld
        for pair in failures where pair.second and (not earliest.second or pair.second < earliest.second)
        {
            earliest = pair
        }
        return earliest
    }

    private func checkTriangles(view: *const GeometryView, snapped: [..] const Vector3, exponent, minimum: s32, first, end: u64)->s32
    {
        for triangle in first until end
        {
            let a = view.indices[triangle * 3]
            let b = view.indices[triangle * 3 + 1]
            let c = view.indices[triangle * 3 + 2]
            if hasArea(snapped[a], snapped[b], snapped[c])
            {
                continue
            }

            let p = view.vertices[a].position
            let q = view.vertices[b].position
            let r = view.vertices[c].position
            if not hasArea(p, q, r)
            {
                continue
            }

            var next = exponent - 1
            while next >= minimum and not hasArea(onGridPosition(p, next), onGridPosition(q, next), onGridPosition(r, next))
            {
                next -= 1
            }
            return next
        }

        return exponent
    }

    private func hasArea(a, b, c: Vector3)->bool
    {
        let ux = cast(f64, b.x) - a.x
        let uy = cast(f64, b.y) - a.y
        let uz = cast(f64, b.z) - a.z
        let vx = cast(f64, c.x) - a.x
        let vy = cast(f64, c.y) - a.y
        let vz = cast(f64, c.z) - a.z
        return uy * vz != uz * vy or uz * vx != ux * vz or ux * vy != uy * vx
    }

    // Returns the exponent of the grid of field `field` of the second stream ([[ClusterPage.extraField]]).
    mtd const extraExponent(field: u32)->s32
    {
        if field < ClusterPage.ColorField
        {
            return .setExponents[field / 2]
        }

        return .colorExponents[field - ClusterPage.ColorField]
    }

    // Returns the float a page decodes `value` to on a grid of step `2^exponent`: within half a
    // step of it, as long as its grid coordinate is a float, below 2^24 steps.
    func onGrid(value: f32, exponent: s32)->f32
    {
        let scale = cast(f64, Shading.powerOfTwo(-exponent))
        return cast(f32, snap(value * scale)) * Shading.powerOfTwo(exponent)
    }

    // Returns the first texture coordinates a page decodes `texCoord` to.
    mtd const texCoord(texCoord: Vector2)->Vector2 => {onGrid(texCoord.x, .texCoordExponent), onGrid(texCoord.y, .texCoordExponent)}

    // Returns the coordinates of set `set`, after the first, a page decodes `texCoord` to.
    mtd const extraTexCoord(set: u32, texCoord: Vector2)->Vector2 => {onGrid(texCoord.x, .setExponents[set]), onGrid(texCoord.y, .setExponents[set])}

    // Returns the color a page decodes `color` to.
    mtd const color(color: Vector4)->Vector4
    {
        return {onGrid(color.x, .colorExponents[0]),
                onGrid(color.y, .colorExponents[1]),
                onGrid(color.z, .colorExponents[2]),
                onGrid(color.w, .colorExponents[3])}
    }

    // Returns the position a page decodes `position` to.
    mtd const position(position: Vector3)->Vector3
    {
        if .exactPositions
        {
            return {position.x == 0 ? 0 : position.x, position.y == 0 ? 0 : position.y, position.z == 0 ? 0 : position.z}
        }

        return onGridPosition(position, .positionExponent)
    }

    // Returns the bound used to inflate a page's box for position quantization.
    mtd const positionStep()->f32 => .exactPositions ? 0 : Shading.powerOfTwo(.positionExponent)

    private func onGridPosition(position: Vector3, exponent: s32)->Vector3
    {
        let scale = cast(f64, Shading.powerOfTwo(-exponent))
        return gridPosition(position, scale, Shading.powerOfTwo(exponent))
    }

    private func gridPosition(position: Vector3, scale: f64, step: f32)->Vector3
    {
        return {cast(f32, snap(position.x * scale)) * step, cast(f32, snap(position.y * scale)) * step, cast(f32, snap(position.z * scale)) * step}
    }

    // Returns the grid coordinate nearest `value`, in grid steps, within `MaxMagnitude`.
    func snap(value: f64)->s32
    {
        let bound = cast(f64, MaxMagnitude)
        return cast(s32, Math.clamp(Math.round(value), -bound, bound))
    }

    // Returns the exponent of the largest power of two at most `value`, within the normal floats.
    private func exponentOf(value: f64)->s32
    {
        if not (value > 0) or not Math.isFinite(value)
        {
            return -126
        }

        return cast(s32, Math.clamp(Math.floor(Math.log2(value)), -126, 96))
    }
}

// Packs and reads the geometry of one cluster of a hierarchy (std.prism.099), as the pack stores
// it and the page pool holds it on the GPU: the CPU, indexed, mesh-shader and software paths read
// the same bytes.
//
// A page is a [[ClusterPageHead]], then its indices, then its vertices, then its second stream,
// each starting on a word. A compact page with at most 256 vertices can use byte indices.
// An upload-ready page uses 16-bit indices. A vertex is a run of `vertexBits` bits, starting
// at bit zero of the vertices' first word. Each field starts at its low bit and can cross words.
//
// - the position on each axis, the grid position less `positionMin`, in the bits of its axis;
// - the normal, octahedral, two coordinates of `NormalBits` each;
// - with `Tangents`, the direction of the tangent, octahedral, two coordinates of `TangentBits`
//   each, then one bit set when its handedness is negative;
// - the first texture coordinates, the grid coordinate less `texCoordMin`, in their bits;
// - when their flags are present, float lengths for the normal and then the tangent.
//
// A position is `(positionMin + q) * 2^positionExponent`: the grid of the primitive
// ([[ClusterGrid]]) is shared by its clusters, so a position two clusters hold, as every locked
// position on the border of a group is, decodes to the same float in both, and the cuts stay
// watertight.
//
// The second stream, further coordinate sets then a color, is quantized on the same grid, in
// `ExtraFields` fields: the two coordinates of each of the three further sets, then the four
// channels of the color, a field the primitive lacks, or one constant over the page, taking no
// bits. It starts with
// `ExtraHeadWords` words:
//
// - the bits of the six coordinate fields, five bits each;
// - the bits of the four color fields, five bits each, then from bit 20 the bits of one vertex;
// - the exponents of the steps of the three sets, signed 8 bits each;
// - the exponents of the steps of the four channels, signed 8 bits each;
// - the smallest grid value of each field among its vertices;
//
// then its vertices, each a run of the bits of one vertex, the fields in order, each the grid
// value less the smallest. A value is `(min + q) * 2^exponent`. Decoded, a coordinate of a
// further set lies within half its step, `2^-17` but for coordinates beyond 2^14, of its source,
// as the first set does; a channel of the color within half its step, which is at most the
// range of the channel over the primitive divided by [[ClusterGrid.ColorSteps]], `1.5e-5` for
// colors across [0, 1].
// Exact pages use three float words per position. They keep the lower bound in `positionMin`
// and the upper bound in three words at `vertexStart` before the vertex fields.
namespace ClusterPage
{
    // Flags of `ClusterPageHead.layout`, above the five bits of each position axis and of each
    // texture coordinate.
    const Tangents       = Shading.ClusterPageView.HasTangents        // The vertices have tangents.
    const WideIndices    = Shading.ClusterPageView.HasWideIndices     // The indices take 16 bits.
    const Colors         = Shading.ClusterPageView.HasColors          // The second stream holds a color after the coordinate sets.
    const FlatNormals    = Shading.ClusterPageView.HasFlatNormals     // The primitive has no normals of its own ([[StreamedGeometry.flatNormals]]).
    const ExtraSetShift  = Shading.ClusterPageView.ExtraSetShift      // Coordinate sets after the first in the second stream, 2 bits.
    const ExactPositions = Shading.ClusterPageView.HasExactPositions

    const NormalBits  = 12_u32
    const TangentBits = 12_u32

    // Fields of the second stream: six coordinates of further sets, then four color channels.
    const ExtraFields    = 10_u32
    const ColorField     = Shading.ClusterPageView.ColorField
    const ExtraHeadWords = 4_u32 + ExtraFields
    const HasExtraDensities = Shading.ClusterPageView.HasExtraDensities
    const HasNormalLengths  = Shading.ClusterPageView.HasNormalLengths
    const HasTangentLengths = Shading.ClusterPageView.HasTangentLengths

    #assert(#sizeof(Shading.ClusterPageExtraHead) == ExtraHeadWords * 4)

    // Most vertices a page holds: a corner of the page pool addresses its vertex in 10 bits
    // ([[ClusterPagePool]]).
    const MaxVertices = 1024_u64

    const HeadWords = cast(u32, #sizeof(ClusterPageHead) / 4)

    // Returns the floats a vertex of the second stream of a page of layout `layout` decodes to.
    func extraFloats(layout: u32)->u32 => extraFloatsOf((layout >> ExtraSetShift) & 3, (layout & Colors) != 0)

    // Returns the floats of a vertex of a second stream of `sets` further coordinate sets and
    // with a color when `colors`.
    func extraFloatsOf(sets: u32, colors: bool)->u32 => sets * 2 + (colors ? 4 : 0)

    // Returns the bits of field `field` of `layout`: the position axes 0 to 2, then the texture
    // coordinates 3 and 4.
    func fieldBits(layout: u32, field: u32)->u32 => (layout >> (field * 5)) & 31

    // Returns the bits of one vertex of a page with the given layout and flags.
    func vertexBitsOf(layout, flags: u32)->u32
    {
        let position = layout & ExactPositions != 0 ? 96 : fieldBits(layout, 0) + fieldBits(layout, 1) + fieldBits(layout, 2)
        var result   = position + NormalBits * 2 + fieldBits(layout, 3) + fieldBits(layout, 4)
        if layout & Tangents
        {
            result += TangentBits * 2 + 1
        }

        return result + (flags & HasNormalLengths ? 32 : 0) + (flags & HasTangentLengths ? 32 : 0)
    }

    // Appends to `output` the page of the cluster drawn by `view.indices` over the local vertices
    // `vertexOf` of `view`, under `head`, on `grid`.
    func encode(output: *Array!{u8}, head: StreamedGeometry, view: GeometryView, vertexOf: [..] const u32, grid: ClusterGrid, forceWideIndices = false)
    {
        let count     = vertexOf.count
        let triangles = view.indices.count / 3
        let stride    = view.vertices.count ? view.extras.count / view.vertices.count : 0
        Swag.assert(count <= MaxVertices and triangles <= Swag.U16.Max, "a cluster exceeds a page")
        Swag.assert(stride == extraFloatsOf(head.extraSets, head.hasColors), "a second stream disagrees with its head")

        // The grid positions and coordinates of the vertices, and their smallest and largest.
        let positionScale = cast(f64, Shading.powerOfTwo(-grid.positionExponent))
        let texCoordScale = cast(f64, Shading.powerOfTwo(-grid.texCoordExponent))
        var fields: Array!{s32}
        fields.resize(count * 5)
        var low:         [5] s32 = [Swag.S32.Max, Swag.S32.Max, Swag.S32.Max, Swag.S32.Max, Swag.S32.Max]
        var high:        [5] s32 = [Swag.S32.Min, Swag.S32.Min, Swag.S32.Min, Swag.S32.Min, Swag.S32.Min]
        var tangents = false
        var exactBounds: Bounds
        for vertex, local in vertexOf
        {
            let source = ref view.vertices[vertex]
            if grid.exactPositions
            {
                exactBounds.add(source.position)
            }
            else
            {
                let values = [source.position.x * positionScale, source.position.y * positionScale, source.position.z * positionScale]
                for value, field in values
                {
                    let snapped = ClusterGrid.snap(value)
                    fields[local * 5 + field] = snapped
                    low[field]  = Math.min(low[field], snapped)
                    high[field] = Math.max(high[field], snapped)
                }
            }

            let coordinates = [source.texCoord.x * texCoordScale, source.texCoord.y * texCoordScale]
            for value, axis in coordinates
            {
                let field   = axis + 3
                let snapped = ClusterGrid.snap(value)
                fields[local * 5 + field] = snapped
                low[field]  = Math.min(low[field], snapped)
                high[field] = Math.max(high[field], snapped)
            }

            tangents = tangents or source.tangent.x != 0 or source.tangent.y != 0 or source.tangent.z != 0
        }

        var layout = cast(u32, head.extraSets) << ExtraSetShift
        let first  = grid.exactPositions ? 3_u64 : 0_u64
        for field in first until 5
        {
            if count == 0
            {
                low[field] = 0
                continue
            }

            let range = cast(u32, high[field] - low[field])
            layout |= (32 - Math.leadingZeros(range)) << (field * 5)
        }

        if grid.exactPositions
        {
            layout |= ExactPositions
        }

        if tangents
        {
            layout |= Tangents
        }

        if forceWideIndices or count > 256
        {
            layout |= WideIndices
        }

        if head.hasColors
        {
            layout |= Colors
        }

        if head.flatNormals
        {
            layout |= FlatNormals
        }

        let scales   = head.texelScales
        let hasExtraDensities = scales[2] > 0 or scales[3] > 0
        let tangentLengths   = tangents and grid.tangentLengths
        let flags = (hasExtraDensities ? HasExtraDensities : 0) |
                    (grid.normalLengths ? HasNormalLengths : 0) |
                    (tangentLengths ? HasTangentLengths : 0)

        // The indices, then the vertices bit by bit, then the second stream.
        var words: Array!{u32}
        words.resize(HeadWords)
        let wide = (layout & WideIndices) != 0
        let per  = wide ? 2_u64 : 4_u64
        for index, at in view.indices
        {
            if at % per == 0
            {
                words.add(0)
            }

            let shift = cast(u32, (at % per) * (32 / per))
            words[words.count - 1] |= index << shift
        }

        let vertexStart = cast(u32, words.count)
        if grid.exactPositions
        {
            let upper = count ? exactBounds.max : Vector3{}
            words.add([cast #bit (u32, upper.x), cast #bit (u32, upper.y), cast #bit (u32, upper.z)])
        }

        var writer = BitWriter{words: ref words}
        for vertex, local in vertexOf
        {
            let source = ref view.vertices[vertex]
            if grid.exactPositions
            {
                let position = grid.position(source.position)
                writer.put(cast #bit (u32, position.x), 32)
                writer.put(cast #bit (u32, position.y), 32)
                writer.put(cast #bit (u32, position.z), 32)
            }
            else
            {
                for field in 3_u32
                {
                    writer.put(cast(u32, fields[local * 5 + field] - low[field]), fieldBits(layout, cast(u32, field)))
                }
            }

            let normal = octahedral(source.normal, NormalBits)
            writer.put(normal.u, NormalBits)
            writer.put(normal.v, NormalBits)
            if tangents
            {
                let tangent = octahedral(source.tangent.xyz(), TangentBits)
                writer.put(tangent.u, TangentBits)
                writer.put(tangent.v, TangentBits)
                writer.put(source.tangent.w < 0 ? 1 : 0, 1)
            }

            for field in 3_u64 until 5
            {
                writer.put(cast(u32, fields[local * 5 + field] - low[field]), fieldBits(layout, cast(u32, field)))
            }

            if grid.normalLengths
            {
                writer.put(cast #bit (u32, source.normal.length()), 32)
            }

            if tangentLengths
            {
                writer.put(cast #bit (u32, source.tangent.xyz().length()), 32)
            }
        }

        writer.flush()
        let extraStart = cast(u32, words.count)
        if stride
        {
            encodeExtras(ref words, head.extraSets, view, vertexOf, grid)
        }

        if grid.exactPositions
        {
            let lower = count ? exactBounds.min : Vector3{}
            low[0] = cast #bit (s32, lower.x)
            low[1] = cast #bit (s32, lower.y)
            low[2] = cast #bit (s32, lower.z)
        }

        if hasExtraDensities
        {
            words.add([cast #bit(u32, scales[2]), cast #bit(u32, scales[3])])
        }

        let page = ClusterPageHead{counts: cast(u32, count) | (cast(u32, triangles) << 16),
                                   layout: layout,
                                   vertexBits: vertexBitsOf(layout, flags) | (NormalBits << 16) | (TangentBits << 24),
                                   exponents: (cast #bit (u32, grid.positionExponent) & 0xFF) | ((cast #bit (u32, grid.texCoordExponent) & 0xFF) << 8),
                                   positionMin: [low[0], low[1], low[2]],
                                   texCoordMin: [low[3], low[4]],
                                   indexStart: HeadWords,
                                   vertexStart: vertexStart,
                                   extraStart: extraStart,
                                   words: cast(u32, words.count),
                                   texelScales: [scales[0], scales[1]],
                                   flags: flags}
        Memory.copy(words.storage(), ref page, #sizeof(ClusterPageHead))
        output.add(Swag.makeSlice(cast([*] const u8, words.storage()), words.count * 4))
    }

    // Appends to `words` the second stream of the local vertices `vertexOf` of `view`, of
    // `sets` further coordinate sets, on `grid`: its head, then its vertices.
    private func encodeExtras(words: *Array!{u32}, sets: u32, view: GeometryView, vertexOf: [..] const u32, grid: ClusterGrid)
    {
        // The grid values of the fields, and their smallest and largest.
        let stride = cast(u64, extraFloatsOf(sets, view.hasColors))
        var fields: Array!{s32}
        fields.resize(vertexOf.count * ExtraFields)
        var low:  [ExtraFields] s32
        var high: [ExtraFields] s32
        for field in ExtraFields
        {
            low[field]  = Swag.S32.Max
            high[field] = Swag.S32.Min
        }

        for vertex, local in vertexOf
        {
            for index in stride
            {
                let field   = Shading.extraField(sets, cast(u32, index))
                let scale   = cast(f64, Shading.powerOfTwo(-grid.extraExponent(field)))
                let snapped = ClusterGrid.snap(view.extras[vertex * stride + index] * scale)
                fields[local * ExtraFields + field] = snapped
                low[field]  = Math.min(low[field], snapped)
                high[field] = Math.max(high[field], snapped)
            }
        }

        // The head: the bits, the exponents and the smallest value of each field present.
        var head: [ExtraHeadWords] u32
        var bits = 0_u32
        for field in ExtraFields
        {
            if low[field] > high[field]
            {
                low[field] = 0
                continue
            }

            let width = 32 - Math.leadingZeros(cast(u32, high[field] - low[field]))
            head[field < ColorField ? 0 : 1] |= width << ((field % ColorField) * 5)
            head[4 + field] = cast #bit (u32, low[field])
            bits += width
        }

        head[1] |= bits << 20
        for set in sets
        {
            head[2] |= (cast #bit (u32, grid.setExponents[set]) & 0xFF) << (set * 8)
        }

        if view.hasColors
        {
            for channel in 4
            {
                head[3] |= (cast #bit (u32, grid.colorExponents[channel]) & 0xFF) << (channel * 8)
            }
        }

        words.add(head)
        var writer = BitWriter{words: words}
        for local in vertexOf.count
        {
            for field in ExtraFields
            {
                writer.put(cast(u32, fields[local * ExtraFields + field] - low[field]), Shading.widthOf(cast(*const Shading.ClusterPageExtraHead, ref head), field))
            }
        }

        writer.flush()
    }

    // Returns the head of the page `data`, after checking that it is one [[encode]] writes, with
    // `MaxVertices` vertices at most and every index within its vertices.
    func check(data: [..] const u8)->ClusterPageHead fail
    {
        var result: #returntype
        if data.count < #sizeof(ClusterPageHead) or data.count % 4
        {
            fail Errors.InvalidFormatError{"a cluster page is cut"}
        }

        Memory.copy(ref result, data.buffer, #sizeof(ClusterPageHead))
        let count       = cast(u64, result.counts & 0xFFFF)
        let triangles   = cast(u64, result.counts >> 16)
        let wide        = (result.layout & WideIndices) != 0
        let exact       = result.layout & ExactPositions != 0
        let boundsWords = exact ? 3_u64 : 0
        let indexWords  = (triangles * 3 * (wide ? 2 : 1) + 3) / 4
        let bits        = vertexBitsOf(result.layout, result.flags)
        let exponent    = Shading.signedByte(result.exponents, 0)
        let texCoords   = Shading.signedByte(result.exponents, 8)
        let densityWords = result.flags & HasExtraDensities != 0 ? 2_u32 : 0_u32
        if count > MaxVertices or
           (count > 256 and not wide) or
           result.words * 4 != data.count or
           result.indexStart != HeadWords or
           result.vertexStart != HeadWords + indexWords or
           result.extraStart != result.vertexStart + boundsWords + (count * bits + 31) / 32 or
           result.words < cast(u64, result.extraStart) + densityWords or
           (result.vertexBits & 0xFFFF) != bits or
           (result.vertexBits >> 16) != (NormalBits | (TangentBits << 8)) or
           (result.exponents >> 16) != 0 or
           exponent < -126 or
           texCoords < -126 or
           result.flags & ~(HasExtraDensities | HasNormalLengths | HasTangentLengths) != 0 or
           (result.flags & HasTangentLengths != 0 and result.layout & Tangents == 0) or
           (exact and result.layout & 0x7FFF != 0)
        {
            fail Errors.InvalidFormatError{"a cluster page holds an invalid layout"}
        }

        let first = exact ? 3_u64 : 0_u64
        for field in first until 5
        {
            let bits = fieldBits(result.layout, cast(u32, field))
            let base = field < 3 ? result.positionMin[field] : result.texCoordMin[field - 3]
            if bits > 31 or cast(s64, base) + (1_s64 << bits) - 1 > Swag.S32.Max
            {
                fail Errors.InvalidFormatError{"a cluster page holds positions out of its grid"}
            }
        }

        let view = viewOf(data)
        if exact
        {
            try checkExactPositions(view, count)
        }

        if result.flags & (HasNormalLengths | HasTangentLengths)
        {
            for vertex in count
            {
                let lengths = view.directionLengths(cast(u32, vertex))
                if not Math.isFinite(lengths.x) or lengths.x < 0 or not Math.isFinite(lengths.y) or lengths.y < 0
                {
                    fail Errors.InvalidFormatError{"a cluster page holds an invalid layout"}
                }
            }
        }

        let payloadEnd = result.words - densityWords
        try checkExtras(view, result, payloadEnd)
        for word in payloadEnd until result.words
        {
            let density = cast #bit(f32, view.words[word])
            if not Math.isFinite(density) or density < 0
            {
                fail Errors.InvalidFormatError{"a cluster page has invalid texture density"}
            }
        }

        for corner in triangles * 3
        {
            if view.vertexOf(cast(u32, corner)) >= count
            {
                fail Errors.InvalidFormatError{"a cluster page indexes a vertex it does not hold"}
            }
        }

        return result
    }

    private func checkExactPositions(view: Shading.ClusterPageView, count: u64) fail
    {
        let box = view.box()
        for axis in 3
        {
            if not Math.isFinite(box.low[axis]) or
               not Math.isFinite(box.high[axis]) or
               box.low[axis] > box.high[axis]
            {
                fail Errors.InvalidFormatError{"a cluster page has invalid position bounds"}
            }
        }

        for vertex in count
        {
            let position = view.positionOf(cast(u32, vertex)).place
            for axis in 3
            {
                if not Math.isFinite(position[axis]) or
                   position[axis] < box.low[axis] or
                   position[axis] > box.high[axis]
                {
                    fail Errors.InvalidFormatError{"a cluster page holds a position outside its bounds"}
                }
            }
        }
    }

    // Returns what the shaders read the page `data` with.
    func viewOf(data: [..] const u8)->Shading.ClusterPageView => Shading.ClusterPageView.at(cast([*] const u32, data.buffer), 0)

    // Checks the size and layout of the second stream before any trailing density words.
    private func checkExtras(view: Shading.ClusterPageView, page: ClusterPageHead, payloadEnd: u32) fail
    {
        let sets   = (page.layout >> ExtraSetShift) & 3
        let colors = (page.layout & Colors) != 0
        if not extraFloatsOf(sets, colors)
        {
            if payloadEnd != page.extraStart
            {
                fail Errors.InvalidFormatError{"a cluster page holds an invalid layout"}
            }

            return
        }

        if cast(u64, page.extraStart) + ExtraHeadWords > payloadEnd
        {
            fail Errors.InvalidFormatError{"a cluster page holds an invalid layout"}
        }

        let head  = view.extraHead()
        let count = cast(u64, page.counts & 0xFFFF)
        let bits  = head.colorBits >> 20
        var sum   = 0_u32
        for field in ExtraFields
        {
            let present  = field < ColorField ? field / 2 < sets : colors
            let width    = Shading.widthOf(head, field)
            let exponent = Shading.exponentOf(head, field)
            let base     = head.smallest[field]
            if (not present and (width != 0 or exponent != 0 or base != 0)) or
               width > 31 or
               exponent < -126 or
               exponent > 96 or
               cast(s64, base) + (1_s64 << width) - 1 > Swag.S32.Max
            {
                fail Errors.InvalidFormatError{"a cluster page holds an invalid second stream"}
            }

            sum += width
        }

        let unused = (head.coordinateBits >> 30) | (head.setExponents >> 24)
        if sum != bits or
           unused != 0 or
           payloadEnd != page.extraStart + ExtraHeadWords + (count * bits + 31) / 32
        {
            fail Errors.InvalidFormatError{"a cluster page holds an invalid second stream"}
        }
    }

    // Returns the bytes [[widened]] adds to a page of `count` indices of a byte each.
    func widenedBytes(count: u32)->u64 => cast(u64, (count + 1) / 2 - (count + 3) / 4) * 4

    // Returns the page `data`, valid, with 16-bit indices, which an indexed draw binds; empty
    // when it holds them already.
    func widened(data: [..] const u8)->Array!{u8}
    {
        var result: #returntype
        let view = viewOf(data)
        var head = deref view.head()
        if head.layout & WideIndices
        {
            return result
        }

        let count = (head.counts >> 16) * 3
        let bytes = widenedBytes(count)
        let added = cast(u32, bytes / 4)
        result.resize(data.count + bytes)
        let words = cast([*] u32, result.storage())
        for word in (count + 1) / 2
        {
            let first  = word * 2
            let second = first + 1 < count ? view.vertexOf(first + 1) : 0
            words[HeadWords + word] = view.vertexOf(first) | (second << 16)
        }

        Memory.copy(words + head.vertexStart + added, view.words + head.vertexStart, cast(u64, head.words - head.vertexStart) * 4)
        head.layout      |= WideIndices
        head.vertexStart += added
        head.extraStart  += added
        head.words       += added
        Memory.copy(words, ref head, #sizeof(ClusterPageHead))
        return result
    }

    // Returns the streams of the page `data`, decoded as the shaders decode them.
    func decode(data: [..] const u8)->ClusterGeometry fail
    {
        var result: #returntype
        let page  = try check(data)
        let view  = viewOf(data)
        let count = cast(u64, page.counts & 0xFFFF)
        let extra = cast(u64, extraFloats(page.layout))
        result.vertices.resize(count)
        result.indices.resize(cast(u64, page.counts >> 16) * 3)
        for ref index, corner in result.indices
        {
            deref index = view.vertexOf(cast(u32, corner))
        }

        var box: Bounds
        for ref vertex, local in result.vertices
        {
            deref vertex = vertexOf(view, cast(u32, local))
            box.add(vertex.position)
        }

        if extra
        {
            result.extras.reserve(count * extra)
            for local in count
            {
                extrasOf(ref result.extras, view, cast(u32, local))
            }
        }

        var scales: [4] f32 = [page.texelScales[0], page.texelScales[1], 0, 0]
        if page.flags & HasExtraDensities != 0
        {
            scales[2] = cast #bit(f32, view.words[page.words - 2])
            scales[3] = cast #bit(f32, view.words[page.words - 1])
        }

        result.head = StreamedGeometry{vertexCount: count,
                                       extraCount: count * extra,
                                       indexCount: result.indices.count,
                                       extraSets: (page.layout >> ExtraSetShift) & 3,
                                       hasColors: (page.layout & Colors) != 0,
                                       flatNormals: (page.layout & FlatNormals) != 0,
                                       center: box.center(),
                                       texelScales: scales}
        return result
    }

    // Returns vertex `local` of a page.
    private func vertexOf(view: Shading.ClusterPageView, local: u32)->Vertex
    {
        let vertex = view.vertex(local)
        return {position: {vertex.position.x, vertex.position.y, vertex.position.z},
                normal: {vertex.normal.x, vertex.normal.y, vertex.normal.z},
                texCoord: {vertex.texCoord.x, vertex.texCoord.y},
                tangent: {vertex.tangent.x, vertex.tangent.y, vertex.tangent.z, vertex.tangent.w}}
    }

    // Appends to `output` the floats of vertex `local` of the second stream of a page.
    private func extrasOf(output: *Array!{f32}, view: Shading.ClusterPageView, local: u32)
        where ends output
    {
        let layout = view.head().layout
        var stream = view.extraOf(local, view.extraHead())
        var values: [ExtraFields] f32
        for set in 3_u32
        {
            let pair = stream.readSet(set)
            values[set * 2]     = pair.x
            values[set * 2 + 1] = pair.y
        }

        let color = stream.readColor()
        for channel in 4_u32
        {
            values[ColorField + channel] = color[channel]
        }

        for index in extraFloats(layout)
        {
            output.add(values[Shading.extraField((layout >> ExtraSetShift) & 3, index)])
        }
    }

    // Returns the octahedral coordinates, of `bits` each, of the direction nearest `direction`
    // among those they can name; those of +Z for a zero vector.
    func octahedral(direction: Vector3, bits: u32)->struct {u: u32, v: u32}
    {
        let sum = Math.abs(direction.x) + Math.abs(direction.y) + Math.abs(direction.z)
        if not (sum > 0)
        {
            let middle = (1_u32 << (bits - 1)) - 1
            return {middle, middle}
        }

        var x = direction.x / sum
        var y = direction.y / sum
        if direction.z < 0
        {
            let foldX = (1 - Math.abs(y)) * (x >= 0 ? 1 : -1)
            let foldY = (1 - Math.abs(x)) * (y >= 0 ? 1 : -1)
            x = foldX
            y = foldY
        }

        // Of the four grid points around the exact coordinates, the one whose direction is nearest.
        let scale  = cast(f32, (1_u32 << bits) - 1)
        let exactU = Math.clamp((x * 0.5 + 0.5) * scale, 0, scale)
        let exactV = Math.clamp((y * 0.5 + 0.5) * scale, 0, scale)
        let unit   = direction * (1 / direction.length())
        var best   = -2_f32
        var result: #returntype
        for candidate in 4
        {
            let u   = cast(u32, (candidate & 1) ? Math.ceil(exactU) : Math.floor(exactU))
            let v   = cast(u32, (candidate & 2) ? Math.ceil(exactV) : Math.floor(exactV))
            let fit = fromOctahedral(u, v, bits).dot(unit)
            if fit > best
            {
                best   = fit
                result = {u, v}
            }
        }

        return result
    }

    // Returns the unit direction of the octahedral coordinates `u` and `v` of `bits` each.
    func fromOctahedral(u, v, bits: u32)->Vector3
    {
        let direction = Shading.unfoldDirection(u, v, bits)
        return {direction.x, direction.y, direction.z}
    }

    // Writes fields of up to 32 bits after one another into words.
    private struct BitWriter
    {
        words:  *Array!{u32}
        bits:   u64     // Pending bits, from bit zero.
        filled: u32
    }

    private impl BitWriter
    {
        mtd put(value: u32, count: u32)
        {
            if not count
            {
                return
            }

            .bits   |= (cast(u64, value) & ((1_u64 << count) - 1)) << .filled
            .filled += count
            while .filled >= 32
            {
                .words.add(cast(u32, .bits & 0xFFFF_FFFF))
                .bits   >>= 32
                .filled -= 32
            }
        }

        mtd flush()
        {
            if .filled
            {
                .words.add(cast(u32, .bits & 0xFFFF_FFFF))
            }

            .bits   = 0
            .filled = 0
        }
    }
}
