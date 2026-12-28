// The grid of Prism, from `grid.vert` and `grid.frag`, whose comments explain the method.
using Swag

alias F32x2 = #simd [2] f32
alias F32x3 = #simd [3] f32
alias F32x4 = #simd [4] f32

struct GridConstants
{
    camera, rayCenter, rayStepX, rayStepY: F32x4
    stripEdges: [4] f32
    grid, projection, minorColor, majorColor, axisXColor, axisZColor: F32x4
}

struct GridPush { constants: u32 }

struct GridVertex
{
    #[Swag.Shader.Position]
    position: F32x4
    worldRay: F32x3
}

func clamp!{T}(x, low, high: T)->T => Swag.min(Swag.max(x, low), high)
func mix!{T}(a, b: T, t: f32)->T   => a + (b - a) * t
func pair(x: f32)->F32x2           => [x, x]

func smoothstep(low, high, x: f32)->f32
{
    let t = clamp((x - low) / (high - low), 0.0_f32, 1.0_f32)
    return t * t * (3 - 2 * t)
}

func constantsOf(push: GridPush)->*GridConstants => Shader.buffer!{GridConstants}(0, 2, push.constants)

#[Swag.Shader.Vertex]
func gridVertex(push: GridPush)->GridVertex
{
    const Quad: [6] F32x2 = [[-1, 0], [1, 0], [1, 1], [-1, 0], [1, 1], [-1, 1]]
    let from   = constantsOf(push)
    let index  = Shader.vertexIndex()
    let strip  = index / 6
    let corner = Quad[index % 6]
    let y      = mix(from.stripEdges[strip], from.stripEdges[strip + 1], corner.y)
    let ray    = from.rayCenter.xyz + from.rayStepX.xyz * corner.x + from.rayStepY.xyz * y
    let along  = from.projection.w == 0 ? ray.y / from.camera.w : y
    let depth  = clamp(from.projection.x + from.projection.y * along, 0.0_f32, 1.0_f32)
    return {position: [corner.x, y, depth * 2 - 1, 1], worldRay: ray}
}

func strokeCoverage(distance: F32x2, width: f32)->F32x2
{
    return clamp(pair(0.5 * (1 + width)) - distance, pair(0), pair(Swag.min(width, 1.0_f32)))
}

func gridCoverage(coordinate, pixelsPerUnit: F32x2, cell: f32)->f32
{
    let scaled   = coordinate / cell
    let spacing  = pixelsPerUnit * cell
    let nearest  = Swag.abs(scaled - Shader.roundEven(scaled)) * spacing
    let coverage = strokeCoverage(nearest, 1) * clamp((spacing - 2) * 0.5, pair(0), pair(1))
    return Swag.max(coverage.x, coverage.y)
}

func overColor(below, above: F32x4, coverage: f32)->F32x4
{
    let alpha = above.w * coverage
    let color = above.xyz * alpha + below.xyz * (1 - alpha)
    return [color.x, color.y, color.z, alpha + below.w * (1 - alpha)]
}

#[Swag.Shader.Fragment, Swag.Shader.EarlyDepthTest]
func gridFragment(input: GridVertex, push: GridPush)->F32x4
{
    let from       = constantsOf(push)
    let grid       = from.grid
    let projection = from.projection
    let camera     = from.camera
    let ray        = input.worldRay
    let isParallel = projection.w != 0
    let rayHeight  = Swag.abs(ray.y)
    let rayY       = (ray.y < 0 ? -1.0_f32 : 1.0) * Swag.max(rayHeight, 1e-7)
    let along      = camera.w / rayY
    let ground     = isParallel ? ray.xz : camera.xz + ray.xz * along

    // Take derivatives across the quad before rejecting sky or near-plane fragments.
    let dx = Shader.dFdx(ground)
    let dy = Shader.dFdy(ground)
    if not isParallel and (rayHeight < 1e-7 or along <= 0)
    {
        Shader.discardFragment()
    }

    const TargetCellPixels = 16.0_f32
    let pixelsPerUnit   = 1 / Swag.sqrt(Swag.max(dx * dx + dy * dy, pair(1e-16)))
    let finestFrequency = Swag.min(pixelsPerUnit.x, pixelsPerUnit.y) * grid.x
    let level           = clamp(Swag.log2(TargetCellPixels / finestFrequency) * projection.z, 0.0_f32, 24.0_f32)
    let cell            = grid.x * Swag.exp2(Swag.floor(level) * grid.w)
    let blend           = smoothstep(0, 1, level - Swag.floor(level))
    let fine            = gridCoverage(ground, pixelsPerUnit, cell)
    let middle          = gridCoverage(ground, pixelsPerUnit, cell * grid.y)
    let coarse          = gridCoverage(ground, pixelsPerUnit, cell * grid.y * grid.y)

    let given        = from.minorColor
    let minor: F32x4 = [given.x * given.w, given.y * given.w, given.z * given.w, given.w]
    let finer        = overColor(minor * fine, from.majorColor, middle)
    let coarser      = overColor(minor * middle, from.majorColor, coarse)

    let horizon = smoothstep(0.003, 0.065, isParallel ? projection.w : rayHeight * (1 / Swag.sqrt(dot(ray, ray))))
    let axes    = strokeCoverage(Swag.abs(ground) * pixelsPerUnit, 1.15)
    var color   = mix(finer, coarser, blend)
    color = overColor(color, from.axisXColor, axes.y)
    color = overColor(color, from.axisZColor, axes.x)
    color *= horizon
    if color.w <= 1.0 / 512.0
    {
        Shader.discardFragment()
    }

    return [color.x * grid.z, color.y * grid.z, color.z * grid.z, color.w]
}

func dot(a, b: F32x3)->f32 => a.x * b.x + a.y * b.y + a.z * b.z
