#global internal
#global namespace Shading

// The constants of the grid, in a buffer of the buffer table the push constants name.
struct GridConstants
{
    camera:     F32x4     // World eye position and height of the plane relative to it.
    rayCenter:  F32x4
    rayStepX:   F32x4
    rayStepY:   F32x4
    stripEdges: [4] f32
    grid:       F32x4     // Base cell, major interval, exposure, log2 of the major interval.
    projection: F32x4     // Depth scale, depth offset, reciprocal log2 of the interval, then the slope of the rays of an orthographic view, zero in perspective.
    minorColor: F32x4
    majorColor: F32x4
    axisXColor: F32x4
    axisZColor: F32x4
}

struct GridPush { constants: ConstElements!{GridConstants} }

// A corner of a strip of the ground.
struct GridVertex
{
    #[Swag.Shader.Position]
    position: F32x4
    worldRay: F32x3
}

private func gridConstants(push: GridPush)->*const GridConstants => push.constants.items()

// Covers only the visible side of the horizon. Inside each strip, the window depth is linear in screen Y. Splitting at the two clip
// limits lets fixed function depth testing handle the infinite grid, including its clamped ends.
#[Swag.Shader.Vertex]
func placeGrid(push: GridPush)->GridVertex
{
    // The sides of the corners of the two triangles of a strip, a bit for each: (-1, 0), (1, 0), (1, 1), (-1, 0), (1, 1), (-1, 1).
    const Right = 0b010110_u32
    const Up    = 0b110100_u32
    let from   = gridConstants(push)
    let index  = Swag.Shader.vertexIndex()
    let strip  = index / 6
    let corner = index - strip * 6
    let x      = ((Right >> corner) & 1) != 0 ? 1.0_f32 : -1.0
    let y      = from.stripEdges[strip + ((Up >> corner) & 1)]
    let ray    = from.rayCenter.xyz + from.rayStepX.xyz * x + from.rayStepY.xyz * y

    // In an orthographic view the rays are the ground points themselves, and their depth is linear in screen Y as well.
    let along = from.projection.w == 0 ? ray.y / from.camera.w : y
    let depth = clamp(from.projection.x + from.projection.y * along, 0.0_f32, 1.0_f32)
    return {position: [x, y, depth * 2 - 1, 1], worldRay: ray}
}

// Integrates a one-dimensional stroke over a pixel. Both axes use the gradient of the world coordinate, so diagonal strokes have the
// same apparent width.
private func strokeCoverage(distance: F32x2, width: f32)->F32x2
{
    return clamp(splat2(0.5 * (1 + width)) - distance, splat2(0), splat2(Swag.min(width, 1.0_f32)))
}

private func gridCoverage(coordinate, pixelsPerUnit: F32x2, cell: f32)->f32
{
    let scaled  = coordinate / cell
    let spacing = pixelsPerUnit * cell
    let nearest = Swag.abs(scaled - Swag.Shader.roundEven(scaled)) * spacing

    // At grazing angles one family of lines can become too dense before the other.
    let coverage = strokeCoverage(nearest, 1) * clamp((spacing - 2) * 0.5, splat2(0), splat2(1))
    return Swag.max(coverage.x, coverage.y)
}

private func overColor(below, above: F32x4, coverage: f32)->F32x4
{
    let alpha = above.w * coverage
    return withAlpha(above.xyz * alpha + below.xyz * (1 - alpha), alpha + below.w * (1 - alpha))
}

// Draws the lines of the ground plane that a ray of the view meets.
#[Swag.Shader.Fragment]
func paintGrid(vertex: GridVertex, push: GridPush)->F32x4
{
    let from       = gridConstants(push)
    let grid       = from.grid
    let projection = from.projection
    let camera     = from.camera
    let ray        = vertex.worldRay
    let isParallel = projection.w != 0
    let rayHeight  = Swag.abs(ray.y)
    let rayY       = (ray.y < 0 ? -1.0_f32 : 1.0) * Swag.max(rayHeight, 1e-7)
    let along      = camera.w / rayY
    let ground     = isParallel ? ray.xz : camera.xz + ray.xz * along

    // Take derivatives across the quad before rejecting sky or near-plane fragments.
    let dx = Swag.Shader.dFdx(ground)
    let dy = Swag.Shader.dFdy(ground)
    if not isParallel and (rayHeight < 1e-7 or along <= 0)
    {
        Swag.Shader.discardFragment()
    }

    // Crossfade two nested pairs. The major lines of one pair are the minor lines of the next, so the pattern and its brightness agree
    // at each level boundary.
    const TargetCellPixels = 16.0_f32
    let pixelsPerUnit   = 1 / Swag.sqrt(Swag.max(dx * dx + dy * dy, splat2(1e-16)))
    let finestFrequency = Swag.min(pixelsPerUnit.x, pixelsPerUnit.y) * grid.x
    let level           = clamp(Swag.log2(TargetCellPixels / finestFrequency) * projection.z, 0.0_f32, 24.0_f32)
    let cell            = grid.x * Swag.exp2(Swag.floor(level) * grid.w)
    let blend           = smoothstep(0, 1, fraction(level))
    let fine            = gridCoverage(ground, pixelsPerUnit, cell)
    let middle          = gridCoverage(ground, pixelsPerUnit, cell * grid.y)
    let coarse          = gridCoverage(ground, pixelsPerUnit, cell * grid.y * grid.y)
    let minor           = withAlpha(from.minorColor.xyz * from.minorColor.w, from.minorColor.w)
    let finer           = overColor(minor * fine, from.majorColor, middle)
    let coarser         = overColor(minor * middle, from.majorColor, coarse)

    // Fade only where the view ray becomes parallel to the plane. There is no world-space radius or line-count cutoff, so every
    // visible ground pixel can contribute to the grid.
    let horizon = smoothstep(0.003, 0.065, isParallel ? projection.w : rayHeight * (1 / Swag.sqrt(Swag.vecDot(ray, ray))))
    let axes    = strokeCoverage(Swag.abs(ground) * pixelsPerUnit, 1.15)
    var color   = mix(finer, coarser, blend)
    color = overColor(color, from.axisXColor, axes.y)
    color = overColor(color, from.axisZColor, axes.x)
    color *= horizon
    if color.w <= 1.0 / 512.0
    {
        Swag.Shader.discardFragment()
    }

    return withAlpha(color.xyz * grid.z, color.w)
}
