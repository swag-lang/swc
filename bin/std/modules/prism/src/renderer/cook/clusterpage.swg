#global internal

using Core, Core.Math

// Head of a packed cluster page, followed by its indices, its vertices and its second stream
// ([[ClusterPage]]). Every field is a 32-bit word, as the shaders read it (`shaders/clusterpage.glsl`).
struct ClusterPageHead
{
    counts:      u32           // Vertices in the low 16 bits, triangles in the high 16 bits.
    layout:      u32           // Bits of each position axis and of each texture coordinate, then the flags ([[ClusterPage.Tangents]]...).
    vertexBits:  u32           // Bits of one vertex in the low 16 bits, then those of each normal coordinate and of each tangent coordinate, 8 bits each.
    exponents:   u32           // Exponents of the position step, then of the coordinate step, signed 8 bits each.
    positionMin: [3] s32       // Smallest grid position of its vertices on each axis.
    texCoordMin: [2] s32       // Smallest grid coordinate of its vertices.
    indexStart:  u32           // Word of the page where its indices start,
    vertexStart: u32           // its vertices,
    extraStart:  u32           // and its second stream.
    words:       u32           // Words of the page.
    texelScales: [2] f32       // Units per local unit of the first two coordinate sets ([[StreamedGeometry.texelScales]]).
    reserved:    u32
}

#assert(#sizeof(ClusterPageHead) == 64)

// The grid every cluster page of a primitive quantizes to: positions are whole multiples of
// `2^positionExponent` local units, texture coordinates of `2^texCoordExponent`.
struct ClusterGrid
{
    positionExponent: s32
    texCoordExponent: s32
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

impl ClusterGrid
{
    // Precision of the grid, as a share of the radius of the primitive's box, when no
    // simplification error asks for finer: about 17 bits across the box.
    const PositionPrecision = 1.0 / 32768.0
    const FinestPrecision   = 1.0 / 1048576.0     // Finest share the grid goes down to for a small error.
    const TexCoordExponent  = -16_s32             // A sixteenth of a texel of an 8192 texture, wherever the coordinates lie.

    // Grid coordinates stay below this magnitude, so that their differences fit 31 bits.
    const MaxMagnitude = 1_u64 << 30

    // Returns the grid of a primitive whose vertices are `vertices` and whose finest simplification
    // error above zero is `finest`, zero for none. The step is a power of two at most the radius
    // of its box times `PositionPrecision`, and at most half `finest`, so that the quantization
    // never moves a vertex as far as the finest level of detail strays; never below the box's
    // radius times `FinestPrecision`, nor so small that a grid coordinate would leave 30 bits.
    func of(vertices: [..] const Vertex, finest: f32)->ClusterGrid
    {
        var box:      Bounds
        var largest:  f64
        var texCoord: f64
        for vertex in vertices
        {
            box.add(vertex.position)
            largest  = Math.max(largest, Math.max(Math.abs(cast(f64, vertex.position.x)), Math.max(Math.abs(cast(f64, vertex.position.y)), Math.abs(cast(f64, vertex.position.z)))))
            texCoord = Math.max(texCoord, Math.max(Math.abs(cast(f64, vertex.texCoord.x)), Math.abs(cast(f64, vertex.texCoord.y))))
        }

        let radius    = cast(f64, box.radius())
        var precision = radius * PositionPrecision
        if finest > 0
        {
            precision = Math.min(precision, Math.max(cast(f64, finest) * 0.5, radius * FinestPrecision))
        }

        precision = Math.max(precision, largest / cast(f64, MaxMagnitude))
        var result: #returntype
        result.positionExponent = exponentOf(precision)
        result.texCoordExponent = Math.max(TexCoordExponent, exponentOf(texCoord / cast(f64, MaxMagnitude)) + 1)
        return result
    }

    // Returns the position a page decodes `position` to.
    mtd const position(position: Vector3)->Vector3
    {
        let scale = cast(f64, ClusterPage.powerOfTwo(-.positionExponent))
        let step  = ClusterPage.powerOfTwo(.positionExponent)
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
// each starting on a word. An index is a byte when the cluster has at most 256 vertices, 16 bits
// otherwise. A vertex is a run of `vertexBits` bits, the first at bit zero of the vertices'
// first word, each field from its low bit on, a field crossing a word continuing in the next:
//
// - the position on each axis, the grid position less `positionMin`, in the bits of its axis;
// - the normal, octahedral, two coordinates of `normalBits` each;
// - with `Tangents`, the direction of the tangent, octahedral, two coordinates of `tangentBits`
//   each, then one bit set when its handedness is negative;
// - the first texture coordinates, the grid coordinate less `texCoordMin`, in their bits.
//
// A position is `(positionMin + q) * 2^positionExponent`: the grid of the primitive
// ([[ClusterGrid]]) is shared by its clusters, so a position two clusters hold, as every locked
// position on the border of a group is, decodes to the same float in both, and the cuts stay
// watertight. The second stream, further coordinate sets then a color, stays in floats.
namespace ClusterPage
{
    // Flags of `ClusterPageHead.layout`, above the five bits of each position axis and of each
    // texture coordinate.
    const Tangents      = 1_u32 << 25     // The vertices have tangents.
    const WideIndices   = 1_u32 << 26     // The indices take 16 bits.
    const Colors        = 1_u32 << 27     // The second stream holds a color after the coordinate sets.
    const FlatNormals   = 1_u32 << 28     // The primitive has no normals of its own ([[StreamedGeometry.flatNormals]]).
    const ExtraSetShift = 29_u32          // Coordinate sets after the first in the second stream, 2 bits.

    const NormalBits  = 12_u32
    const TangentBits = 12_u32

    // Most vertices a page holds: a corner of the page pool addresses its vertex in 10 bits
    // ([[ClusterPagePool]]).
    const MaxVertices = 1024_u64

    const HeadWords = cast(u32, #sizeof(ClusterPageHead) / 4)

    // Returns the floats of a vertex of the second stream of a page of layout `layout`.
    func extraFloats(layout: u32)->u32 => ((layout >> ExtraSetShift) & 3) * 2 + ((layout & Colors) ? 4 : 0)

    // Returns the bits of field `field` of `layout`: the position axes 0 to 2, then the texture
    // coordinates 3 and 4.
    func fieldBits(layout: u32, field: u32)->u32 => (layout >> (field * 5)) & 31

    // Returns the bits of one vertex of a page of layout `layout`.
    func vertexBitsOf(layout: u32)->u32
    {
        var result = fieldBits(layout, 0) + fieldBits(layout, 1) + fieldBits(layout, 2) + NormalBits * 2 + fieldBits(layout, 3) + fieldBits(layout, 4)
        if layout & Tangents
        {
            result += TangentBits * 2 + 1
        }

        return result
    }

    // Returns the low byte of `value` as a signed number.
    func signedByte(value: u32)->s32 => cast(s32, (value & 0xFF) ^ 0x80) - 0x80

    // Returns the float `2^exponent`, exactly.
    func powerOfTwo(exponent: s32)->f32 => cast #bit (f32, cast(u32, exponent + 127) << 23)

    // Appends to `output` the page of the cluster drawn by `view.indices` over the local vertices
    // `vertexOf` of `view`, under `head`, on `grid`.
    func encode(output: *Array!{u8}, head: StreamedGeometry, view: GeometryView, vertexOf: [..] const u32, grid: ClusterGrid)
    {
        let count     = vertexOf.count
        let triangles = view.indices.count / 3
        let stride    = view.vertices.count ? view.extras.count / view.vertices.count : 0
        Swag.assert(count <= MaxVertices and triangles <= Swag.U16.Max, "a cluster exceeds a page")

        // The grid positions and coordinates of the vertices, and their smallest and largest.
        let positionScale = cast(f64, powerOfTwo(-grid.positionExponent))
        let texCoordScale = cast(f64, powerOfTwo(-grid.texCoordExponent))
        var fields: Array!{s32}
        fields.resize(count * 5)
        var low:  [5] s32 = [Swag.S32.Max, Swag.S32.Max, Swag.S32.Max, Swag.S32.Max, Swag.S32.Max]
        var high: [5] s32 = [Swag.S32.Min, Swag.S32.Min, Swag.S32.Min, Swag.S32.Min, Swag.S32.Min]
        var tangents = false
        for vertex, local in vertexOf
        {
            let source = ref view.vertices[vertex]
            let values: [5] f64 = [source.position.x * positionScale, source.position.y * positionScale, source.position.z * positionScale,
                                   source.texCoord.x * texCoordScale, source.texCoord.y * texCoordScale]
            for value, field in values
            {
                let snapped = ClusterGrid.snap(value)
                fields[local * 5 + field] = snapped
                low[field]  = Math.min(low[field], snapped)
                high[field] = Math.max(high[field], snapped)
            }

            tangents = tangents or source.tangent.x != 0 or source.tangent.y != 0 or source.tangent.z != 0
        }

        var layout = cast(u32, head.extraSets) << ExtraSetShift
        for field in 5
        {
            if count == 0
            {
                low[field] = 0
                continue
            }

            let range = cast(u32, high[field] - low[field])
            layout |= (32 - Math.leadingZeros(range)) << (field * 5)
        }

        if tangents
        {
            layout |= Tangents
        }

        if count > 256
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
        var writer      = BitWriter{words: ref words}
        for vertex, local in vertexOf
        {
            let source = ref view.vertices[vertex]
            for field in 3
            {
                writer.put(cast(u32, fields[local * 5 + field] - low[field]), fieldBits(layout, cast(u32, field)))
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
        }

        writer.flush()
        let extraStart = cast(u32, words.count)
        for vertex in vertexOf
        {
            for value in view.extras[vertex * stride until (vertex + 1) * stride]
            {
                words.add(cast #bit (u32, value))
            }
        }

        let page = ClusterPageHead{counts: cast(u32, count) | (cast(u32, triangles) << 16),
                                   layout: layout,
                                   vertexBits: vertexBitsOf(layout) | (NormalBits << 16) | (TangentBits << 24),
                                   exponents: (cast #bit (u32, grid.positionExponent) & 0xFF) | ((cast #bit (u32, grid.texCoordExponent) & 0xFF) << 8),
                                   positionMin: [low[0], low[1], low[2]],
                                   texCoordMin: [low[3], low[4]],
                                   indexStart: HeadWords,
                                   vertexStart: vertexStart,
                                   extraStart: extraStart,
                                   words: cast(u32, words.count),
                                   texelScales: head.texelScales}
        Memory.copy(words.storage(), ref page, #sizeof(ClusterPageHead))
        output.add(Swag.makeSlice(cast([*] const u8, words.storage()), words.count * 4))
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
        let count      = cast(u64, result.counts & 0xFFFF)
        let triangles  = cast(u64, result.counts >> 16)
        let wide       = (result.layout & WideIndices) != 0
        let indexWords = (triangles * 3 * (wide ? 2 : 1) + 3) / 4
        let bits       = vertexBitsOf(result.layout)
        let extras     = cast(u64, extraFloats(result.layout))
        let exponent   = signedByte(result.exponents)
        let texCoords  = signedByte(result.exponents >> 8)
        if count > MaxVertices or
           (count > 256) != wide or
           result.words * 4 != data.count or
           result.indexStart != HeadWords or
           result.vertexStart != HeadWords + indexWords or
           result.extraStart != result.vertexStart + (count * bits + 31) / 32 or
           result.words != result.extraStart + count * extras or
           (result.vertexBits & 0xFFFF) != bits or
           (result.vertexBits >> 16) != (NormalBits | (TangentBits << 8)) or
           (result.exponents >> 16) != 0 or
           exponent < -126 or
           texCoords < -126 or
           result.reserved != 0
        {
            fail Errors.InvalidFormatError{"a cluster page holds an invalid layout"}
        }

        for field in 5
        {
            let bits = fieldBits(result.layout, field)
            let base = field < 3 ? result.positionMin[field] : result.texCoordMin[field - 3]
            if bits > 31 or cast(s64, base) + (1_s64 << bits) - 1 > Swag.S32.Max
            {
                fail Errors.InvalidFormatError{"a cluster page holds positions out of its grid"}
            }
        }

        let words = Swag.makeSlice(cast([*] const u32, data.buffer), data.count / 4)
        for corner in triangles * 3
        {
            if indexOf(words, result.layout, corner) >= count
            {
                fail Errors.InvalidFormatError{"a cluster page indexes a vertex it does not hold"}
            }
        }

        return result
    }

    // Returns index `corner` of the page whose words are `words` and whose layout is `layout`.
    func indexOf(words: [..] const u32, layout: u32, corner: u64)->u32
    {
        if layout & WideIndices
        {
            return (words[HeadWords + corner / 2] >> cast(u32, (corner % 2) * 16)) & 0xFFFF
        }

        return (words[HeadWords + corner / 4] >> cast(u32, (corner % 4) * 8)) & 0xFF
    }

    // Returns the streams of the page `data`, decoded as the shaders decode them.
    func decode(data: [..] const u8)->ClusterGeometry fail
    {
        var result: #returntype
        let page  = try check(data)
        let words = Swag.makeSlice(cast([*] const u32, data.buffer), data.count / 4)
        let count = cast(u64, page.counts & 0xFFFF)
        let extra = cast(u64, extraFloats(page.layout))
        result.vertices.resize(count)
        result.indices.resize(cast(u64, page.counts >> 16) * 3)
        for ref index, corner in result.indices
        {
            deref index = indexOf(words, page.layout, corner)
        }

        var box: Bounds
        for ref vertex, local in result.vertices
        {
            deref vertex = vertexOf(words, page, cast(u32, local))
            box.add(vertex.position)
        }

        for value in words[page.extraStart until page.extraStart + count * extra]
        {
            result.extras.add(cast #bit (f32, value))
        }

        result.head = StreamedGeometry{vertexCount: count,
                                       extraCount: count * extra,
                                       indexCount: result.indices.count,
                                       extraSets: (page.layout >> ExtraSetShift) & 3,
                                       hasColors: (page.layout & Colors) != 0,
                                       flatNormals: (page.layout & FlatNormals) != 0,
                                       center: box.center(),
                                       texelScales: page.texelScales}
        return result
    }

    // Returns vertex `local` of the page whose words are `words` and whose head is `page`.
    func vertexOf(words: [..] const u32, page: ClusterPageHead, local: u32)->Vertex
    {
        var result: #returntype
        var reader = BitReader{words: words, bit: cast(u64, page.vertexStart) * 32 + cast(u64, local) * (page.vertexBits & 0xFFFF)}
        let step   = powerOfTwo(signedByte(page.exponents))
        result.position.x = cast(f32, page.positionMin[0] + cast(s32, reader.take(fieldBits(page.layout, 0)))) * step
        result.position.y = cast(f32, page.positionMin[1] + cast(s32, reader.take(fieldBits(page.layout, 1)))) * step
        result.position.z = cast(f32, page.positionMin[2] + cast(s32, reader.take(fieldBits(page.layout, 2)))) * step
        let normalU = reader.take(NormalBits)
        let normalV = reader.take(NormalBits)
        result.normal = fromOctahedral(normalU, normalV, NormalBits)
        if page.layout & Tangents
        {
            let tangentU = reader.take(TangentBits)
            let tangentV = reader.take(TangentBits)
            let tangent  = fromOctahedral(tangentU, tangentV, TangentBits)
            result.tangent = {tangent.x, tangent.y, tangent.z, reader.take(1) ? -1 : 1}
        }

        let texCoordStep = powerOfTwo(signedByte(page.exponents >> 8))
        result.texCoord.x = cast(f32, page.texCoordMin[0] + cast(s32, reader.take(fieldBits(page.layout, 3)))) * texCoordStep
        result.texCoord.y = cast(f32, page.texCoordMin[1] + cast(s32, reader.take(fieldBits(page.layout, 4)))) * texCoordStep
        return result
    }

    // Returns the octahedral coordinates, of `bits` each, of the direction nearest `direction`
    // among those they can name; those of +Z for a zero vector.
    func octahedral(direction: Vector3, bits: u32)->{u: u32, v: u32}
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
            let u = cast(u32, (candidate & 1) ? Math.ceil(exactU) : Math.floor(exactU))
            let v = cast(u32, (candidate & 2) ? Math.ceil(exactV) : Math.floor(exactV))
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
        let scale = cast(f32, (1_u32 << bits) - 1)
        var x     = cast(f32, u) / scale * 2 - 1
        var y     = cast(f32, v) / scale * 2 - 1
        let z     = 1 - Math.abs(x) - Math.abs(y)
        let t     = Math.max(-z, 0)
        x += x >= 0 ? -t : t
        y += y >= 0 ? -t : t
        let result = Vector3{x, y, z}
        return result * (1 / result.length())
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

    // Reads the fields a [[BitWriter]] wrote.
    private struct BitReader
    {
        words: [..] const u32
        bit:   u64
    }

    private impl BitReader
    {
        mtd take(count: u32)->u32
        {
            if not count
            {
                return 0
            }

            let word  = .bit >> 5
            let shift = .bit & 31
            var value = cast(u64, .words[word]) >> shift
            if shift + count > 32
            {
                value |= cast(u64, .words[word + 1]) << (32 - shift)
            }

            .bit += count
            return cast(u32, value & ((1_u64 << count) - 1))
        }
    }
}
