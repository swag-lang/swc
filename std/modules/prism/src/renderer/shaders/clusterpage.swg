#global internal
#global namespace Shading

// Decoding of the packed pages of clusters. [[Prism.ClusterPage]] writes the pages, and decodes them on the CPU by the same functions.
//
// A page is in the words of its chunk of the pool. A corner address names a corner of a page: the page above
// `ClusterPageCornerBits` bits, then the corner. An indexed draw of a cluster takes the address of its first corner as its vertex
// offset, so the index of a vertex holds the page above the same bits, then the vertex in the page.

const ClusterPageCornerBits = 10_u32
const ClusterPageCornerMask = (1_u32 << ClusterPageCornerBits) - 1

// The head of a page. Its indices, its vertices and its second stream follow.
struct ClusterPageHead
{
    counts:      u32         // Vertices, then triangles, 16 bits each.
    layout:      u32         // Five bits for the width of each axis of the position and of each texture coordinate, then the flags.
    vertexBits:  u32         // Bits of a vertex, then of a coordinate of its normal and of its tangent.
    exponents:   u32         // Signed exponents of the step of the positions, then of the coordinates, 8 bits each.
    positionMin: [3] s32     // Smallest position on the grid.
    texCoordMin: [2] s32
    indexStart:  u32     // Words of the page where its indices start,
    vertexStart: u32     // its vertices
    extraStart:  u32     // and its second stream.
    words:       u32
    texelScales: [2] f32
    reserved:    u32
}

// The head of the second stream of a page: six coordinates of more sets, then the four channels of a color.
struct ClusterPageExtraHead
{
    coordinateBits: u32          // Five bits for the width of each coordinate.
    colorBits:      u32          // The same for each channel, then the bits of a vertex in the 12 high ones.
    setExponents:   u32          // Signed exponents of the step of each set, 8 bits each,
    colorExponents: u32          // and of each channel.
    smallest:       [10] s32     // Smallest value of each field on the grid.
}

// A vertex of a page.
struct ClusterPageVertex
{
    position: F32x3
    normal:   F32x3
    texCoord: F32x2
    tangent:  F32x4     // Zero when the page has none.
}

// A page: the words of its chunk, and its first one there.
struct ClusterPageView
{
    words: [*] const u32
    page:  u32
}

// Returns the page of a corner address of a chunk, by the descriptor of the chunk.
func pageOf(chunk, address: u32)->ClusterPageView => {bufferAt!{u32}(chunk), address >> ClusterPageCornerBits}

impl ClusterPageView
{
    const HasTangents    = 1_u32 << 25
    const HasWideIndices = 1_u32 << 26
    const HasColors      = 1_u32 << 27     // The second stream has a color after the coordinate sets.
    const HasFlatNormals = 1_u32 << 28     // The primitive has no normals of its own.
    const ExtraSetShift  = 29_u32          // Coordinate sets of the second stream, 2 bits.
    const ColorField     = 6_u32           // First field of the color in the second stream, after those of three sets.

    mtd const head()->*const ClusterPageHead => recordAt!{ClusterPageHead}(.words, .page)

    // Returns the head of the second stream.
    mtd const extraHead()->*const ClusterPageExtraHead => recordAt!{ClusterPageExtraHead}(.words, .page + .head().extraStart)

    // Returns the `count` bits from bit `offset` of the chunk, 32 at most.
    mtd const bits(offset, count: u32)->u32
    {
        if count == 0
        {
            return 0
        }

        let word  = offset >> 5
        let shift = offset & 31
        var value = .words[word] >> shift
        if shift + count > 32
        {
            value |= .words[word + 1] << (32 - shift)
        }

        return count == 32 ? value : value & ((1_u32 << count) - 1)
    }

    // Returns the vertex of a corner.
    mtd const vertexOf(corner: u32)->u32
    {
        let head  = deref .head()
        let first = .page + head.indexStart
        if head.layout & HasWideIndices != 0
        {
            return (.words[first + corner / 2] >> ((corner & 1) * 16)) & 0xFFFF
        }

        return (.words[first + corner / 4] >> ((corner & 3) * 8)) & 0xFF
    }

    // Returns the box that holds the positions of the page, by the widths of its grid.
    mtd const box()->{low, high: F32x3}
    {
        let head  = .head()
        let step  = powerOfTwo(signedByte(head.exponents, 0))
        let steps = cast(F32x3, [largestOf(head.layout), largestOf(head.layout >> 5), largestOf(head.layout >> 10)])
        let least = cast(F32x3, [cast(f32, head.positionMin[0]), cast(f32, head.positionMin[1]), cast(f32, head.positionMin[2])])
        return {least * step, (least + steps) * step}
    }

    // Returns the position of a vertex, and the bit after it.
    mtd const positionOf(vertex: u32)->{place: F32x3, next: u32}
    {
        // One read of what the axes need, before their branches.
        let head = deref .head()
        var at   = (.page + head.vertexStart) * 32 + vertex * (head.vertexBits & 0xFFFF)
        var grid: [3] f32
        for axis in 3_u32
        {
            let count = (head.layout >> (axis * 5)) & 31
            grid[axis] = cast(f32, head.positionMin[axis] + cast #bit (s32, .bits(at, count)))
            at         += count
        }

        let place: F32x3 = [grid[0], grid[1], grid[2]]
        return {place * powerOfTwo(signedByte(head.exponents, 0)), at}
    }

    mtd const vertex(index: u32)->ClusterPageVertex
    {
        let head    = .head()
        let normal  = (head.vertexBits >> 16) & 0xFF
        let tangent = head.vertexBits >> 24
        let first   = .positionOf(index)
        var at      = first.next
        var result: ClusterPageVertex
        result.position = first.place
        result.normal   = unfoldDirection(.bits(at, normal), .bits(at + normal, normal), normal)
        at += normal * 2
        if head.layout & HasTangents != 0
        {
            let direction = unfoldDirection(.bits(at, tangent), .bits(at + tangent, tangent), tangent)
            let side      = .bits(at + tangent * 2, 1) != 0 ? -1.0_f32 : 1.0_f32
            result.tangent = [direction.x, direction.y, direction.z, side]
            at += tangent * 2 + 1
        }

        let across = (head.layout >> 15) & 31
        let down   = (head.layout >> 20) & 31
        let u      = cast(f32, head.texCoordMin[0] + cast #bit (s32, .bits(at, across)))
        let v      = cast(f32, head.texCoordMin[1] + cast #bit (s32, .bits(at + across, down)))
        result.texCoord = cast(F32x2, [u, v]) * powerOfTwo(signedByte(head.exponents, 8))
        return result
    }

    // Returns what reads the second stream of a vertex.
    mtd const extraOf(vertex: u32)->ClusterPageExtra
    {
        let head = .extraHead()
        return {deref me, head, (.page + .head().extraStart + cast(u32, #sizeof(ClusterPageExtraHead) / 4)) * 32 + vertex * (head.colorBits >> 20)}
    }

    // Returns a float of a vertex of the second stream: a coordinate of a set after the first, or a channel of the color.
    mtd const extra(vertex, index: u32)->f32
    {
        var stream = .extraOf(vertex)
        let field  = extraField((.head().layout >> ExtraSetShift) & 3, index)
        for before in field
        {
            stream.at += widthOf(stream.head, before)
        }

        return stream.read(field)
    }

    mtd const extra2(vertex, index: u32)->F32x2 => [.extra(vertex, index), .extra(vertex, index + 1)]
    mtd const extra4(vertex, index: u32)->F32x4 => [.extra(vertex, index), .extra(vertex, index + 1), .extra(vertex, index + 2), .extra(vertex, index + 3)]
}

// Reads the second stream of a vertex, field after field: the coordinates of the sets that the page has, then the channels of the color.
struct ClusterPageExtra
{
    view: ClusterPageView
    head: *const ClusterPageExtraHead
    at:   u32     // Bit where the next field starts.
}

impl ClusterPageExtra
{
    mtd read(field: u32)->f32
    {
        let width    = widthOf(.head, field)
        let exponent = exponentOf(.head, field)
        let grid     = .head.smallest[field] + cast #bit (s32, .view.bits(.at, width))
        .at += width
        return cast(f32, grid) * powerOfTwo(exponent)
    }

    // Returns the coordinates of set `set`, counted from the second one, after those of the sets before it.
    mtd readSet(set: u32)->F32x2
    {
        let u = .read(set * 2)
        return [u, .read(set * 2 + 1)]
    }

    // Returns the color, after the sets.
    mtd readColor()->F32x4
    {
        var result: [4] f32
        for channel in 4_u32
        {
            result[channel] = .read(ClusterPageView.ColorField + channel)
        }

        return [result[0], result[1], result[2], result[3]]
    }
}

// Returns the position of a corner of a page of a chunk, counted from the one of a corner address.
func cornerPosition(chunk, address, corner: u32)->F32x3
{
    let page = pageOf(chunk, address)
    return page.positionOf(page.vertexOf((address & ClusterPageCornerMask) + corner)).place
}

// Returns a power of two, exactly.
func powerOfTwo(exponent: s32)->f32 => cast #bit (f32, cast #bit (u32, exponent + 127) << 23)

// Returns the field of a float of a vertex of the second stream of a page of `sets` further coordinate sets.
func extraField(sets, index: u32)->u32 => index < sets * 2 ? index : ClusterPageView.ColorField + index - sets * 2

// Returns the bits of a field of the second stream.
func widthOf(head: *const ClusterPageExtraHead, field: u32)->u32
{
    return field < 6 ? (head.coordinateBits >> (field * 5)) & 31 : (head.colorBits >> ((field - 6) * 5)) & 31
}

// Returns the exponent of the step of a field of the second stream.
func exponentOf(head: *const ClusterPageExtraHead, field: u32)->s32
{
    return field < ClusterPageView.ColorField ? signedByte(head.setExponents, field / 2 * 8) : signedByte(head.colorExponents, (field - ClusterPageView.ColorField) * 8)
}

// Returns the signed byte from bit `shift`.
func signedByte(word, shift: u32)->s32 => cast #bit (s32, word << (24 - shift)) >> 24

// Returns the largest number of the width in the five low bits.
private func largestOf(width: u32)->f32 => cast(f32, (1_u32 << (width & 31)) - 1)

// Returns the unit direction of two octahedral coordinates of `count` bits each.
func unfoldDirection(u, v, count: u32)->F32x3
{
    let scale = cast(f32, (1_u32 << count) - 1)
    let x     = cast(f32, u) / scale * 2 - 1
    let y     = cast(f32, v) / scale * 2 - 1
    let z     = 1 - Swag.abs(x) - Swag.abs(y)
    let fold  = Swag.max(-z, 0)
    return normalize([x + (x >= 0 ? -fold : fold), y + (y >= 0 ? -fold : fold), z])
}
