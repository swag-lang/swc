#global internal
#global namespace Shading

// Declarations shared by the debug draw shaders.
//
// The shaders pull their records from buffers, and text samples the font atlas: the push constants name their entries.

// The push constants of the debug draw shaders.
struct DebugPush
{
    viewProjection: Columns4x4
    eye:            F32x4     // Camera position, view depth where segments are clipped.
    viewport:       F32x4     // Width, height, alpha scale, color scale for the target.
    records:        u32       // Buffer descriptor of the records.
    styles:         u32       // Buffer descriptor of the block styles.
    edges:          u32       // Buffer descriptor of the edges of the shapes.
    vertices:       u32       // Buffer descriptor of the faces of the shapes.
    glyphs:         u32       // Buffer descriptor of the glyph table.
    atlas:          u32       // Texture descriptor of the font atlas.
    sampler:        u32       // Sampler descriptor of the font atlas.
    placement:      u32       // Block style entry where the rows of a batch's transform start, zero for none.
}

#assert(#sizeof(DebugPush) == 128)

// A record of two rows: a position with a packed color, then what depends on its kind.
struct DebugRecord { place, rest: U32x4 }

// How a block of records is drawn.
struct DebugStyle
{
    fade:  f32     // Distance where its records are gone, or zero.
    flags: u32     // The bit 16 places the records in pixels on the view.
    pad:   [2] u32
}

// Records of a block, whose draw starts at the first one, and vertices of the two triangles drawn for each record.
const DebugBlockRecords   = 256_u32
const DebugRecordVertices = 6_u32

// Shapes of a block: each takes two records.
const DebugBlockShapes = DebugBlockRecords / 2

// A position outside the view, for a record that draws nothing.
const DebugCulled: F32x4 = [2, 2, 2, 1]

func debugRecord(push: *const DebugPush, index: u32)->DebugRecord => bufferAt!{DebugRecord}(push.records)[index]

func debugStyle(push: *const DebugPush, block: u32)->DebugStyle => bufferAt!{DebugStyle}(push.styles)[block]

// Reports whether the records of a block are placed in pixels on the view.
func isOnScreen(style: DebugStyle)->bool => ((style.flags >> 16) & 1) != 0

func positionOf(row: U32x4)->F32x3 => cast #bit (F32x4, row).xyz

// Returns the clip position of a record's anchor: a world position, or pixels from the top left of the view.
func anchorClip(push: *const DebugPush, position: F32x3, isScreen: bool)->F32x4
{
    if isScreen
    {
        return [position.x / push.viewport.x * 2 - 1, 1 - position.y / push.viewport.y * 2, 0, 1]
    }

    return transform(push.viewProjection, withAlpha(position, 1))
}

// Returns `clip` with its place on the view moved by `offset`, in clip units.
func movedClip(clip: F32x4, offset: F32x2)->F32x4
{
    let place = clip.xy + offset * clip.w
    return [place.x, place.y, clip.z, clip.w]
}

// Returns `clip` moved by `pixels`, right and down, on the view, from the nearest pixel corner, so that boxes keep sharp edges.
func offsetFromCorner(push: *const DebugPush, clip: F32x4, pixels: F32x2)->F32x4
{
    let size         = push.viewport.xy
    let pixel        = (clip.xy / clip.w * 0.5 + 0.5) * size
    let moved        = Swag.floor(pixel + 0.5) - pixel
    let shift: F32x2 = [moved.x + pixels.x, moved.y - pixels.y]
    return movedClip(clip, shift / (size * 0.5))
}

// Returns the place of `local` by three rows of a transform.
func placeByRows(rows: [3] F32x4, local: F32x3)->F32x3
{
    let point = withAlpha(local, 1)
    return [Swag.vecDot(rows[0], point), Swag.vecDot(rows[1], point), Swag.vecDot(rows[2], point)]
}

// Returns where the transform of a batch places `local`, a position its records hold in the scene: three rows among the block
// styles, from the entry the push constants name. Positions on the view, and those of a batch left where it was written, stay as they
// are.
func placeRecord(push: *const DebugPush, local: F32x3, isScreen: bool)->F32x3
{
    if push.placement == 0 or isScreen
    {
        return local
    }

    let rows = bufferAt!{F32x4}(push.styles)
    return placeByRows([rows[push.placement], rows[push.placement + 1], rows[push.placement + 2]], local)
}

// One shape: the rows of its transform, its color, and the width of its edges.
struct DebugShape
{
    rows:  [3] F32x4
    color: u32
    width: f32
    pad:   [2] u32
}

func debugShape(push: *const DebugPush, index: u32)->DebugShape => bufferAt!{DebugShape}(push.records)[index]

// Returns the alpha of a fragment at `world` once faded with distance from the camera.
func distanceFade(push: *const DebugPush, alpha: f32, world: F32x3, fade: f32)->f32
{
    if fade <= 0
    {
        return alpha
    }

    // From half of the distance to all of it.
    let slope  = 2 / fade
    let toEye  = world - push.eye.xyz
    let beyond = clamp(Swag.sqrt(Swag.vecDot(toEye, toEye)) * slope - 1, 0.0_f32, 1.0_f32)
    return alpha * (1 - beyond * beyond * (3 - 2 * beyond))
}

// Returns the premultiplied color with its coverage, scaled for the target, or ends a fragment that would not show.
func storedColor(push: *const DebugPush, color: F32x4, coverage: f32)->F32x4
{
    if coverage * color.w <= 1.0 / 512.0
    {
        Swag.Shader.discardFragment()
    }

    let alpha = color.w * coverage * push.viewport.z
    return withAlpha(color.xyz * push.viewport.w * alpha, alpha)
}

// Returns corner `corner` of the unit box of a record, whose triangles are top left, top right, bottom right, then top left, bottom
// right, bottom left: a bit for each corner tells the side.
func boxCorner(corner: u32)->F32x2
{
    const Right  = 0b010110_u32
    const Bottom = 0b110100_u32
    return [cast(f32, (Right >> corner) & 1), cast(f32, (Bottom >> corner) & 1)]
}
