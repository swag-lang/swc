#global internal
#global namespace Shading

// The push constants of the culling shader.
struct CullPush
{
    viewProjection: Columns4x4
    viewport:       F32x4                           // Width and height in pixels, view depth where segments are clipped, unused.
    bounds:         ConstElements!{BlockBounds}     // Buffer descriptor of the block bounds.
    ranges:         ConstElements!{ShapeRange}      // Buffer descriptor of the shape ranges.
    args:           Elements!{DrawArguments}        // Buffer descriptor of the arguments written.
    count:          u32                             // Blocks.
    first:          u32                             // First argument written.
    shapes:         u32                             // Shape ranges.
    styles:         ConstElements!{F32x4}           // Buffer descriptor of the block styles.
    placement:      u32                             // Block style entry where the rows of a batch's transform start, zero for none.
}

#assert(#sizeof(CullPush) == 112)

// What the culling shader reads for each block.
private struct BlockBounds
{
    kind:  u32     // Kind of record in the low byte, flags from bit 16: the first one places the block on the view.
    shape: u32
    used:  u32     // Records.
    pad:   u32
    low:   F32x4     // Lowest anchor, then the reach of a shape in its own units.
    high:  F32x4     // Highest anchor, then the reach in pixels.
}

// Where the edges and faces of a shape are in the buffers of the shapes.
struct ShapeRange
{
    firstEdge:   u32
    edgeCount:   u32
    firstVertex: u32
    vertexCount: u32     // Corners of its faces, three a triangle.
    radius:      f32     // Farthest point from its origin.
    pad:         [3] f32
}

private struct DrawArguments
{
    vertices, instances:        u32
    firstVertex, firstInstance: u32
}

// Kinds of the blocks of shapes, records of a block, and vertices drawn for each record.
private const KindWire  = 4_u32
private const KindSolid = 5_u32
const BlockRecords      = 256_u32
const RecordVertices    = 6_u32

// Reports whether the box from `low` to `high` lies past one side of the view, the sides moved out by `margin`, in clip
// units, or behind the clip depth.
//
// Each side is a half-space of the clip coordinates, so the test holds for corners behind the camera too. The corners of
// a batch placed by a transform move with it.
private func isOutside(push: *const CullPush, low, high: F32x3, margin: F32x2)->bool
{
    var place: Columns4x4 = [[1, 0, 0, 0], [0, 1, 0, 0], [0, 0, 1, 0], [0, 0, 0, 1]]
    if push.placement != 0
    {
        let rows = push.styles.items()
        let x    = rows[push.placement]
        let y    = rows[push.placement + 1]
        let z    = rows[push.placement + 2]
        place = [[x.x, y.x, z.x, 0], [x.y, y.y, z.y, 0], [x.z, y.z, z.z, 0], [x.w, y.w, z.w, 1]]
    }

    var toClip: Columns4x4
    for i in 4
    {
        toClip[i] = transform(push.viewProjection, place[i])
    }

    var all = 31_u32
    for i in 8_u32
    {
        let corner: F32x4 = [i & 1 != 0 ? high.x : low.x, i & 2 != 0 ? high.y : low.y, i & 4 != 0 ? high.z : low.z, 1]
        let clip          = transform(toClip, corner)
        let sideX         = clip.w * (1 + margin.x)
        let sideY         = clip.w * (1 + margin.y)
        var sides         = 0_u32
        sides |= clip.x < -sideX ? 1_u32 : 0
        sides |= clip.x > sideX ? 2_u32 : 0
        sides |= clip.y < -sideY ? 4_u32 : 0
        sides |= clip.y > sideY ? 8_u32 : 0
        sides |= clip.w < push.viewport.z ? 16_u32 : 0
        all   &= sides
    }

    return all != 0
}

// Writes the indirect arguments of the blocks of a frame or a batch of debug geometry, one invocation a block, with no
// instance for a block the view cannot show.
//
// A block is culled when the box around its anchors, grown by the radius of its shapes, lies wholly past one side of the
// view, past its margin in pixels, or wholly behind the clip depth. Blocks placed on the view are never culled.
#[Swag.Shader(.Compute), Swag.Workgroup(64)]
func cull(push: CullPush)
{
    let index = Swag.Gpu.globalInvocationId().x
    if index >= push.count
    {
        return
    }

    let block = push.bounds[index]
    let kind  = block.kind & 255

    // As the upload writes them without culling.
    var args:  DrawArguments
    var reach: f32 = 0
    if kind == KindWire or kind == KindSolid
    {
        if block.shape < push.shapes
        {
            let shape  = push.ranges[block.shape]
            let isWire = kind == KindWire
            args.vertices      = isWire ? shape.edgeCount * RecordVertices : shape.vertexCount
            args.instances     = block.used / 2
            args.firstVertex   = isWire ? shape.firstEdge * RecordVertices : shape.firstVertex
            args.firstInstance = index * BlockRecords / 2
            reach              = block.low.w * shape.radius
        }
    }
    else
    {
        args.vertices    = block.used * RecordVertices
        args.instances   = 1
        args.firstVertex = index * BlockRecords * RecordVertices
    }

    const DiagonalPixels: f32 = 2.8284271     // Twice the diagonal of a square of one pixel.
    let isScreen = (block.kind >> 16) & 1 != 0
    if not isScreen and
       block.used > 0 and
       isOutside(ref push, block.low.xyz - reach, block.high.xyz + reach, block.high.w * DiagonalPixels / push.viewport.xy)
    {
        args.instances = 0
    }

    push.args[push.first + index] = args
}
