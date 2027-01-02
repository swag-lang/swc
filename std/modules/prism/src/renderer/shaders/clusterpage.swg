#global internal
#global namespace Shading

// Decoding of the packed pages of clusters. [[Prism.ClusterPage]] writes the pages, and decodes them on the CPU by the same functions.
//
// A page is in the words of its chunk of the pool, and starts at a multiple of `1 << ClusterPageUnitBits` words. A corner address names
// a corner of a page: the place of the page, in these units, above `ClusterPageCornerBits` bits, then the corner. An indexed draw of a cluster takes the address of its first corner as its vertex
// offset, so the index of a vertex holds the page above the same bits, then the vertex in the page.

const ClusterPageCornerBits = 10_u32
const ClusterPageCornerMask = (1_u32 << ClusterPageCornerBits) - 1
const ClusterPageUnitBits   = 4_u32

// The head of a page. Its indices, its vertices and its second stream follow.
struct ClusterPageHead
{
    counts:      u32         // Vertices, then triangles, 16 bits each.
    layout:      u32         // Five bits for the width of each axis of the position and of each texture coordinate, then the flags.
    vertexBits:  u32         // Bits of a vertex, then of a coordinate of its normal and of its tangent.
    exponents:   u32         // Signed exponents of the step of the positions, then of the coordinates, 8 bits each.
    positionMin: [3] s32     // Smallest position on the grid, or the bits of the exact lower bound.
    texCoordMin: [2] s32
    indexStart:  u32     // Words of the page where its indices start,
    vertexStart: u32     // its vertices
    extraStart:  u32     // and its second stream.
    words:       u32
    texelScales: [2] f32
    flags:       u32     // Trailing UV densities and optional lengths after each vertex.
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
//
// The view keeps the head, which every vertex needs: a device can pay for each read of a buffer that the pixels choose.
struct ClusterPageView
{
    words: [*] const u32
    page:  u32
    top:   ClusterPageHead
}

// Returns the page of a corner address of a chunk, by the descriptor of the chunk.
func pageOf(chunk, address: u32)->ClusterPageView => ClusterPageView.at(bufferAt!{u32}(chunk), (address >> ClusterPageCornerBits) << ClusterPageUnitBits)

// Returns the address of the first corner of the page that starts at a word of its chunk.
func cornerAddressOf(page: u32)->u32 => (page >> ClusterPageUnitBits) << ClusterPageCornerBits

impl ClusterPageView
{
    const HasTangents       = 1_u32 << 25
    const HasWideIndices    = 1_u32 << 26
    const HasColors         = 1_u32 << 27     // The second stream has a color after the coordinate sets.
    const HasFlatNormals    = 1_u32 << 28     // The primitive has no normals of its own.
    const ExtraSetShift     = 29_u32          // Coordinate sets of the second stream, 2 bits.
    const HasExactPositions = 1_u32 << 31     // Upper bound at vertexStart, then three float fields per position.
    // Flags in ClusterPageHead.flags.
    const HasExtraDensities = 1_u32
    const HasNormalLengths  = 1_u32 << 1
    const HasTangentLengths = 1_u32 << 2

    const ColorField        = 6_u32           // First field of the color in the second stream, after those of three sets.

    // Returns the page that starts at word `page` of a chunk.
    func at(words: [*] const u32, page: u32)->ClusterPageView => {words, page, deref recordAt!{ClusterPageHead}(words, page)}

    mtd const head()->*const ClusterPageHead => ref .top

    // Returns the head of the second stream.
    mtd const extraHead()->*const ClusterPageExtraHead => recordAt!{ClusterPageExtraHead}(.words, .page + .head().extraStart)

    // Returns the fields from bit `at` of the chunk. Three words hold 65 bits of them at least, and four words 97.
    //
    // They are read at once, whatever the widths of the fields: a word more costs a device less than a read more, or than a choice.
    mtd const fieldsAt!{Words: u32}(at: u32)->ClusterPageFields
    {
        let first  = at >> 5
        let a      = .wordAt(first)
        let b      = .wordAt(first + 1)
        let c      = .wordAt(first + 2)
        let d      = Words == 4 ? .wordAt(first + 3) : 0_u32
        var result = ClusterPageFields{[a, b, c, d]}
        discard result.next(at & 31)
        return result
    }

    // Returns a word of the chunk. The last fields of a page can read a few words after it.
    private mtd const wordAt(index: u32)->u32
    {
        #static if #arch != .SpirV
        {
            if index >= .page + .head().words
            {
                return 0
            }
        }

        return .words[index]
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
    mtd const box()->struct {low, high: F32x3}
    {
        let head = .head()
        if head.layout & HasExactPositions != 0
        {
            let first       = .page + head.vertexStart
            let low:  F32x3 = [cast #bit (f32, head.positionMin[0]), cast #bit (f32, head.positionMin[1]), cast #bit (f32, head.positionMin[2])]
            let high: F32x3 = [cast #bit (f32, .wordAt(first)), cast #bit (f32, .wordAt(first + 1)), cast #bit (f32, .wordAt(first + 2))]
            return {low, high}
        }

        let step  = powerOfTwo(signedByte(head.exponents, 0))
        let steps = cast(F32x3, [largestOf(head.layout), largestOf(head.layout >> 5), largestOf(head.layout >> 10)])
        let least = cast(F32x3, [cast(f32, head.positionMin[0]), cast(f32, head.positionMin[1]), cast(f32, head.positionMin[2])])
        return {least * step, (least + steps) * step}
    }

    // Returns the position of a vertex, and the bit after it.
    mtd const positionOf(vertex: u32)->struct {place: F32x3, next: u32}
    {
        let head = deref .head()
        let at   = (.page + head.vertexStart) * 32 + vertex * (head.vertexBits & 0xFFFF)
        if head.layout & HasExactPositions != 0
        {
            let words        = .fieldsAt!{4}(at + 96).words
            let place: F32x3 = [cast #bit (f32, words.x), cast #bit (f32, words.y), cast #bit (f32, words.z)]
            return {place, at + 192}
        }

        let x            = head.layout & 31
        let y            = (head.layout >> 5) & 31
        let z            = (head.layout >> 10) & 31
        var axes         = .fieldsAt!{4}(at)
        let place: F32x3 = [axes.steps(x, head.positionMin[0]), axes.steps(y, head.positionMin[1]), axes.steps(z, head.positionMin[2])]
        return {place * powerOfTwo(signedByte(head.exponents, 0)), at + x + y + z}
    }

    mtd const vertex(index: u32)->ClusterPageVertex
    {
        let head       = .head()
        let normal     = (head.vertexBits >> 16) & 0xFF
        let tangent    = head.vertexBits >> 24
        let first      = .positionOf(index)
        var at         = first.next
        var result: ClusterPageVertex
        var directions = .fieldsAt!{3}(at)
        result.position = first.place
        result.normal   = directions.direction(normal)
        at += normal * 2
        if head.layout & HasTangents != 0
        {
            let direction = directions.direction(tangent)
            let side      = directions.next(1) != 0 ? -1.0_f32 : 1.0_f32
            result.tangent = [direction.x, direction.y, direction.z, side]
            at += tangent * 2 + 1
        }

        var coordinates = .fieldsAt!{3}(at)
        let u = coordinates.steps((head.layout >> 15) & 31, head.texCoordMin[0])
        let v = coordinates.steps((head.layout >> 20) & 31, head.texCoordMin[1])
        result.texCoord = cast(F32x2, [u, v]) * powerOfTwo(signedByte(head.exponents, 8))
        if head.flags & (HasNormalLengths | HasTangentLengths)
        {
            let lengths = .directionLengths(index)
            result.normal *= lengths.x
            result.tangent = withAlpha(result.tangent.xyz * lengths.y, result.tangent.w)
        }

        return result
    }

    // The optional float lengths are the last fields of a vertex, normal first.
    mtd const directionLengths(index: u32)->F32x2
    {
        let head       = .head()
        let normal     = head.flags & HasNormalLengths != 0
        let tangent    = head.flags & HasTangentLengths != 0
        let boundsBits = head.layout & HasExactPositions != 0 ? 96_u32 : 0_u32
        let end        = (.page + head.vertexStart) * 32 + boundsBits + (index + 1) * (head.vertexBits & 0xFFFF)
        let at         = end - (normal ? 32 : 0) - (tangent ? 32 : 0)
        let fields     = .fieldsAt!{3}(at).words
        return [normal ? cast #bit (f32, fields.x) : 1,
                tangent ? cast #bit (f32, normal ? fields.y : fields.x) : 1]
    }

    // Returns what reads the second stream of a vertex, whose head is `head`.
    mtd const extraOf(vertex: u32, head: *const ClusterPageExtraHead)->ClusterPageExtra
    {
        return {deref me, head, (.page + .head().extraStart + cast(u32, #sizeof(ClusterPageExtraHead) / 4)) * 32 + vertex * (head.colorBits >> 20)}
    }
}

// Fields of a vertex, one after the other from the first bit.
struct ClusterPageFields
{
    words: U32x4
}

impl ClusterPageFields
{
    // Returns the next field, of `count` bits, 31 at most.
    mtd next(count: u32)->u32
    {
        let result = .words.x & ((1_u32 << count) - 1)
        let after  = cast(U32x4, [.words.y, .words.z, .words.w, 0])
        .words = (.words >> count) | ((after << 1) << (31 - count))
        return result
    }

    // Returns the next field as a number of steps from `smallest`.
    mtd steps(count: u32, smallest: s32)->f32 => cast(f32, smallest + cast #bit (s32, .next(count)))

    // Returns the unit direction of the next two fields.
    mtd direction(count: u32)->F32x3
    {
        let u = .next(count)
        return unfoldDirection(u, .next(count), count)
    }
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
    // Returns the coordinates of set `set`, counted from the second one, after those of the sets before it.
    mtd readSet(set: u32)->F32x2 => .pair(set * 2)

    // Returns the color, after the sets.
    mtd readColor()->F32x4
    {
        let first  = .pair(ClusterPageView.ColorField)
        let second = .pair(ClusterPageView.ColorField + 2)
        return [first.x, first.y, second.x, second.y]
    }

    // Returns field `field` and the next one.
    private mtd pair(field: u32)->F32x2
    {
        let width  = widthOf(.head, field)
        let next   = widthOf(.head, field + 1)
        var fields = .view.fieldsAt!{3}(.at)
        let x      = fields.steps(width, .head.smallest[field]) * powerOfTwo(exponentOf(.head, field))
        let y      = fields.steps(next, .head.smallest[field + 1]) * powerOfTwo(exponentOf(.head, field + 1))
        .at += width + next
        return [x, y]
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
