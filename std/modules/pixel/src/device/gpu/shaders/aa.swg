#global internal
#global namespace DeviceShaders
#global #[Swag.StrictSafety]

using Swag, Core.Math.Simd

private const StrokeCoverageBias = 4_f32

struct CoverageVertex
{
    #[Swag.ShaderField(.Smooth, 0)]
    position: F32x2

    #[Swag.ShaderField(.Smooth, 2)]
    bgra: F32x4

    #[Swag.ShaderField(.Smooth, 3)]
    coverage: f32
}

struct CoverageVaryings
{
    #[Swag.ShaderField(.Position)]
    position: F32x4

    #[Swag.ShaderField(.Smooth, 0)]
    color: F32x4

    #[Swag.ShaderField(.Smooth, 1)]
    uv: F32x2

    #[Swag.ShaderField(.Smooth, 2)]
    path: F32x2

    #[Swag.ShaderField(.Smooth, 3)]
    coverage: f32
}

#[Swag.Shader(.Vertex)]
func coverageVertex(#[Swag.StageInput] vertex: CoverageVertex, push: BrushPush)->CoverageVaryings
{
    return {
        position: clipPosition(push.transform, vertex.position),
        color: vertex.bgra.zyxw,
        uv: textureCoordinates(push.mapping, vertex.position),
        path: vertex.position,
        coverage: vertex.coverage}
}

func finishCoverage(coverage: f32, push: BrushPush, shaded: F32x4)->F32x4
{
    // Fringes encode a ramp. Measured strokes encode both sides around a bias.
    // Differentiate the original span so folding the stroke does not cancel its gradient.
    let distance = coverage > StrokeCoverageBias * 0.5 ? 0.5 - Swag.abs(coverage - StrokeCoverageBias) : coverage - 0.5
    let opacity  = clampUnit(distance / Swag.max(Swag.Gpu.fwidth(coverage), 1e-5_f32) + 0.5)
    var color    = shaded
    color.w *= opacity
    if color.w == 0 and push.output != .Copy
    {
        Swag.Gpu.discardFragment()
    }

    return finishPaint(push, color)
}

#[Swag.Shader(.Fragment)]
func coverageFragment(input: CoverageVaryings, push: BrushPush)->F32x4
{
    return finishCoverage(input.coverage, push, input.color * sampleBrush(push, input.path, input.uv))
}
