#global public
#global namespace DebugDraw

using Core, Core.Math

/*
How the reference grid of a viewer looks.

The grid lies on the horizontal plane at `height` and fades out sixty camera heights away, at
least four major cells. Minor lines are `cellSize` apart, and every `majorEvery` cells a major
line is drawn. Lines fade out where they would crowd closer than a few pixels apart, so the
coarser lines carry on alone into the distance and at a wide zoom. The line along X, where Z is zero, and the line along Z, where X is zero, are
drawn in their axis colors.
*/
struct GridSettings
{
    public
    {
        visible:    bool                                // Whether the grid is drawn.
        cellSize:   f32     = 1                         // Distance between minor lines, in scene units.
        majorEvery: u32     = 10                        // Minor cells along the side of a major cell.
        height:     f32     = 0                         // Height of the plane.
        minorColor: Vector4 = {0.5, 0.5, 0.5, 0.35}     // Display color of the minor lines, opacity in W.
        majorColor: Vector4 = {0.6, 0.6, 0.6, 0.7}      // Display color of the major lines, opacity in W.
        axisXColor: Vector4 = {0.85, 0.3, 0.3, 0.9}     // Display color of the line along X.
        axisZColor: Vector4 = {0.3, 0.45, 0.9, 0.9}     // Display color of the line along Z.
    }
}

impl GridSettings
{
    // Smallest distance between minor lines.
    const MinCellSize: f32 = 0.0001

    // Returns the settings with a usable cell size and major spacing.
    mtd const sanitized()->GridSettings
    {
        var result = deref me
        result.cellSize   = Math.max(Math.abs(.cellSize), MinCellSize)
        result.majorEvery = Math.max(.majorEvery, 2)
        return result
    }
}

/*
Writes the reference grid of [[Prism.DebugDraw.GridSettings]] as lines, an emitter of a
[[Prism.DebugDraw.Overlay]].

Each frame, the grid writes the lines of three levels around the camera: the minor cells, the
major cells, and cells as many times larger again. A level reaches as far as its lines stay a few
pixels apart, and fades out on the way: its records carry that distance in their style. Lines a
coarser level draws are left to it, and the two axis lines carry the fade of the whole grid. The
owner changes the settings with `set` from any thread; a hidden grid writes nothing.
*/
#[Swag.NoCopy]
struct Grid
{
    mutex:    Swag.Mutex
    settings: GridSettings
}

impl Grid
{
    // Changes what the next frames draw.
    mtd set(settings: GridSettings)
    {
        Sync.scopedLock(ref .mutex)
        .settings = settings
    }

    // Returns what the next frames draw.
    mtd get()->GridSettings
    {
        Sync.scopedLock(ref .mutex)
        return .settings
    }
}

impl IEmitter for Grid
{
    mtd impl emit(context: *const OverlayContext, writer: *Writer)
    {
        let settings = .get()
        if settings.visible
        {
            writeGrid(writer, settings, context)
        }
    }
}

// Distance at which the grid has faded out, in heights of the camera above the plane.
const GridFadeHeights: f32 = 60

// Pixels between the lines of a level where it has faded out.
const GridMinSpacing: f32 = 3

// Smallest spacing of the level chosen for the center of the view.
const GridLodSpacing: f32 = 12

// Most lines of one level along one axis.
const GridMaxLines = 2048_u32

// Writes the lines of the grid of `settings` seen from `context` with `writer`.
func writeGrid(writer: *Writer, settings: GridSettings, context: *const OverlayContext)
{
    let valid  = settings.sanitized()
    let eye    = context.eye
    let height = Math.abs(eye.y - valid.height)
    let major  = valid.cellSize * cast(f32, valid.majorEvery)
    let fade   = Math.max(height * GridFadeHeights, major * 4)

    // Pixels a unit spans across the view, at a view depth of one in perspective.
    let scale = pixelScale(context)
    let minor = gridCellAtZoom(valid.cellSize, valid.majorEvery, valid.height, context)
    let cells: [3] f32 = [minor, minor * cast(f32, valid.majorEvery), minor * cast(f32, valid.majorEvery * valid.majorEvery)]
    for level in 3
    {
        let cell  = cells[level]
        var reach = fade
        if scale.perspective
        {
            reach = Math.min(fade, cell * scale.pixels / GridMinSpacing)
        }
        else if cell * scale.pixels < GridMinSpacing
        {
            continue
        }

        let color = level ? valid.majorColor : valid.minorColor
        let skip  = level < 2 ? valid.majorEvery : 0
        writeLevel(writer, eye, valid.height, cell, skip, reach, color)
    }

    // The axes run through the whole grid.
    if fade > height
    {
        let radius = Math.sqrt(fade * fade - height * height)
        let style  = Style{fadeDistance: fade}
        writer.line({eye.x - radius, valid.height, 0}, {eye.x + radius, valid.height, 0}, valid.axisXColor, 1.5, style)
        writer.line({0, valid.height, eye.z - radius}, {0, valid.height, eye.z + radius}, valid.axisZColor, 1.5, style)
    }
}

// Chooses a coarser power of the configured grid when its cells would crowd the view center.
// Each coarser level follows the same world-space grid, so zooming changes only which lines show.
private func gridCellAtZoom(cell: f32, majorEvery: u32, plane: f32, context: *const OverlayContext)->f32
{
    let near = context.inverseViewProjection.transformPoint({0, 0, 1})
    let far  = context.inverseViewProjection.transformPoint({0, 0, -1})
    let ray  = far - near
    if Math.abs(ray.y) < 1e-5
    {
        return cell
    }

    let t = (plane - near.y) / ray.y
    if t < 0 or t > 1
    {
        return cell
    }

    let center = near + ray * t
    let origin = context.viewProjection.transformVector({center.x, plane, center.z, 1})
    let xPoint = context.viewProjection.transformVector({center.x + 1, plane, center.z, 1})
    let zPoint = context.viewProjection.transformVector({center.x, plane, center.z + 1, 1})
    if origin.w <= 0 or xPoint.w <= 0 or zPoint.w <= 0
    {
        return cell
    }

    let halfWidth  = cast(f32, context.width) * 0.5
    let halfHeight = cast(f32, context.height) * 0.5
    let dx = (xPoint.x / xPoint.w - origin.x / origin.w) * halfWidth
    let dy = (xPoint.y / xPoint.w - origin.y / origin.w) * halfHeight
    let zx = (zPoint.x / zPoint.w - origin.x / origin.w) * halfWidth
    let zy = (zPoint.y / zPoint.w - origin.y / origin.w) * halfHeight
    let pixelsPerUnit = Math.min(Math.sqrt(dx * dx + dy * dy), Math.sqrt(zx * zx + zy * zy))
    if pixelsPerUnit <= 0
    {
        return cell
    }

    var result  = cell
    var spacing = result * pixelsPerUnit
    for 32
    {
        if spacing >= GridLodSpacing
        {
            break
        }

        result  *= cast(f32, majorEvery)
        spacing *= cast(f32, majorEvery)
    }

    return result
}

// Writes the lines `cell` apart within `reach` of `eye` on the plane at `plane`, except the axes
// and every `skip`-th line, which a coarser level draws.
private func writeLevel(writer: *Writer, eye: Vector3, plane: f32, cell: f32, skip: u32, reach: f32, color: Vector4)
{
    let height = Math.abs(eye.y - plane)
    if reach <= height
    {
        return
    }

    let radius = Math.min(Math.sqrt(reach * reach - height * height), cell * cast(f32, GridMaxLines / 2))
    let style  = Style{fadeDistance: reach}
    for axis in 2
    {
        let center = axis ? eye.z : eye.x
        let across = axis ? eye.x : eye.z
        let first  = cast(s64, Math.floor((center - radius) / cell))
        let last   = cast(s64, Math.ceil((center + radius) / cell))
        for i in first to last
        {
            if i == 0 or (skip and i % cast(s64, skip) == 0)
            {
                continue
            }

            let at = cast(f32, i) * cell
            if axis
            {
                writer.line({across - radius, plane, at}, {across + radius, plane, at}, color, 1, style)
            }
            else
            {
                writer.line({at, plane, across - radius}, {at, plane, across + radius}, color, 1, style)
            }
        }
    }
}

// Returns the pixels a unit spans across the view of `context`: at a view depth of one in
// perspective, anywhere in an orthographic view.
private func pixelScale(context: *const OverlayContext)->{ pixels: f32, perspective: bool }
{
    let m = context.viewProjection.m
    let perspective = m[0, 3] != 0 or m[1, 3] != 0 or m[2, 3] != 0

    // A point one unit ahead of the eye and a point one unit beside it, at the same depth.
    let ahead   = context.inverseViewProjection.transformPoint({0, 0, 1}) - context.inverseViewProjection.transformPoint({0, 0, -1})
    let forward = ahead.normalizedOrZero()
    let seed    = Math.abs(forward.y) < 0.9 ? Vector3{0, 1, 0} : Vector3{1, 0, 0}
    let side    = seed.cross(forward).normalizedOrZero()
    let center  = context.eye + forward
    let a       = context.viewProjection.transformVector({center.x, center.y, center.z, 1})
    let b       = context.viewProjection.transformVector({center.x + side.x, center.y + side.y, center.z + side.z, 1})
    if a.w <= 0 or b.w <= 0
    {
        return {0, perspective}
    }

    let dx = (b.x / b.w - a.x / a.w) * cast(f32, context.width) * 0.5
    let dy = (b.y / b.w - a.y / a.w) * cast(f32, context.height) * 0.5
    return {Math.sqrt(dx * dx + dy * dy), perspective}
}
