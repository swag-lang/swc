#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

// What the previous frame showed at a hit.
struct ScreenHitHistory
{
    light:    F32x4     // Premultiplied by its support, in W.
    changing: f32       // Luminance of the view textures in it.
}

// Returns the light of the previous frame at `uv`, where its surface lies at the depth `expected`.
//
// The base level's bilinear footprint can straddle two unrelated depth layers. Keep its compatible color premultiplied by
// support. Rougher mips intentionally integrate across a cone and retain the nearest receiver's depth test.
// Hybrid hits require the nearest base-level tap to agree before they filter the matching taps.
func screenHitHistory!{MatchNearest: bool}(view: *const ScreenView, lit, previousDepth: Sampled, uv: F32x2, expected, depthTolerance, level: f32)->ScreenHitHistory
{
    if expected <= 0 or Swag.vecAny(uv < 0) or Swag.vecAny(uv >= 1)
    {
        return {}
    }

    let tolerance = depthTolerance * expected
    if level >= 1
    {
        if Swag.abs(previousDepth.sample(view.nearest(), uv).x - expected) > tolerance
        {
            return {}
        }

        let color = lit.sample(view.linear(), uv, level)
        return {[color.x, color.y, color.z, 1], color.w}
    }

    let errors = Swag.abs(Swag.Shader.gather(previousDepth.texture(), view.nearest().sampler(), uv).wzxy - expected)
    if Swag.vecAll(errors <= tolerance)
    {
        let color = lit.sample(view.linear(), uv, level)
        return {[color.x, color.y, color.z, 1], color.w}
    }

    if not Swag.vecAny(errors <= tolerance)
    {
        return {}
    }

    let size    = previousDepth.extent()
    let pixel   = uv * cast(F32x2, size) - 0.5
    let base    = cast(S32x2, Swag.floor(pixel))
    let f       = fraction(pixel)
    let column  = f.x >= 0.5 ? errors.yw : errors.xz
    let nearest = f.y >= 0.5 ? column.y : column.x
    #static if MatchNearest
    {
        if nearest > tolerance
        {
            return {}
        }
    }

    var result: ScreenHitHistory
    for i in 4_s32
    {
        if errors[i] > tolerance
        {
            continue
        }

        let offset: S32x2 = [i & 1, i >> 1]
        let weights       = Swag.vecSelect(offset == 1, f, 1 - f)
        let share         = weights.x * weights.y
        let tap           = Swag.min(Swag.max(base + offset, 0), size - 1)
        let color         = lit.fetch(tap)
        result.changing += color.w * share
        result.light    += cast(F32x4, [color.x, color.y, color.z, 1]) * share
    }

    #static if MatchNearest
    {
        // Hybrid hits use only the base level.
        return result
    }

    // The nearest texel of the four answers for the first coarser level.
    var coarse: F32x4
    if nearest <= tolerance
    {
        coarse = lit.sample(view.linear(), uv, 1)
    }

    return {mix(result.light, [coarse.x, coarse.y, coarse.z, nearest <= tolerance ? 1.0_f32 : 0.0_f32], level), mix(result.changing, coarse.w, level)}
}
