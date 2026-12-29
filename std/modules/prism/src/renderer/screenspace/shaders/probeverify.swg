#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

// How far a segment to a probe stops before it.
private const SightEnd = 1e-4_f32

// Whether the receivers see the probes that light them.
private struct ProbeCheck
{
    error:    f32     // Mean difference between the bound of the distances and a ray, by corner.
    bound:    f32     // Mean of that bound.
    seen:     f32     // Mean visibility of the rays.
    coverage: f32     // How much the probes cover the point: see [[ProbeLight.coverage]].
}

impl Tracer
{
    // Tells whether a surface sees the center of a probe.
    //
    // The segment starts from the surface itself: the larger bias of the volume can cross a wall next to it.
    private mtd seesProbe(position, normal, toCenter: F32x3)->bool
    {
        let origin = traceOffset(position, normal, normal)
        let ray    = toCenter - (origin - position)
        let reach  = Swag.vecLength(ray)
        if reach <= SightEnd
        {
            return true
        }

        .guard = [normal.x, normal.y, normal.z, 1]
        return not .isBlocked(origin, ray / reach, reach - SightEnd)
    }

    // Compares the visibility of the probes of a cascade with rays, those behind the surface included.
    private mtd checkCascade(field: *const ProbeField, level: u32, position, normal: F32x3)->ProbeCheck
    {
        let cascade  = field.cascade(level)
        let spacing  = cascade.spacing
        let cell     = field.cellOf(level, position, normal)
        let scale    = field.constants().atlasScale
        var result: ProbeCheck
        var covered  = 0.0_f32
        var eligible = 0.0_f32
        for corner in 8_u32
        {
            let offset = probeCorner(corner)
            let grid   = cell.base + offset
            if not field.isInCascade(level, grid)
            {
                continue
            }

            let influence = cell.influence(offset)
            if influence <= 0
            {
                continue
            }

            let index = field.indexAt(level, grid)
            let state = field.isStoredAt(index, grid) ? field.state(index) : ProbeFresh
            if state == ProbeInactive
            {
                continue
            }

            eligible += influence
            let updates = field.stored(index).w
            if state != ProbeActive or updates == 0
            {
                continue
            }

            let share = influence * field.warmup(level, updates)
            covered += share
            let center   = field.position(index, grid)
            let toCenter = center - position
            let height   = Swag.vecDot(toCenter, normal) / spacing
            let toProbe  = center - cell.biased
            let distance = Swag.vecLength(toProbe)
            let place    = field.atlasCoordinates(index, distance > 1e-6 ? -toProbe : -normal, ProbeVisibilityTexels, scale.zw)
            let moments  = field.sampleAtlas(field.constants().atlases.y, place).xy
            let facing   = Swag.vecDot(toCenter, normal) / Swag.sqrt(Swag.max(Swag.vecDot(toCenter, toCenter), 1e-12))
            let bound    = probeDepthBound(moments, distance * cascade.inverseSpacing, facing, height)
            let isSeen   = .seesProbe(position, normal, toCenter)
            result.error += share * Swag.abs(bound - (isSeen ? 1.0_f32 : 0.0_f32))
            result.bound += share * bound
            result.seen  += isSeen ? share : 0.0_f32
        }

        if covered > 0
        {
            result.error    /= covered
            result.bound    /= covered
            result.seen     /= covered
            result.coverage = covered / Swag.max(eligible, 0.125)
        }

        return result
    }

    // Returns the error, the bound and the visibility at a point, where each cascade fills what the finer ones do not cover.
    private mtd checkProbes(field: *const ProbeField, position, normal: F32x3)->F32x3
    {
        var sum: F32x3
        var remaining = 1.0_f32
        for level in field.counts().w
        {
            let coverage = field.cascadeCoverage(level, position)
            if coverage <= 0 or remaining <= 1e-5
            {
                continue
            }

            let check = .checkCascade(field, level, position, normal)
            let share = coverage * Swag.min(check.coverage, 1) * remaining
            sum       += cast(F32x3, [check.error, check.bound, check.seen]) * share
            remaining -= share
        }

        return remaining < 1 ? sum / (1 - remaining) : sum
    }
}

// Shows how the probes light each surface of the image.
//
// The first view has the confidence, the relative weight and the visibility that the distances give. The second one compares that
// visibility with rays for each corner before the mean, so that opposite errors cannot cancel: the error in red, the estimate in green
// and the result of the rays in blue.
#[Swag.Shader.Compute(8, 8)]
func verifyProbes!{Mode: TraceMode}(push: GatherPush)
{
    const CheckedView = 3_u32
    let pixel = cast(S32x2, Swag.Shader.globalInvocationId().xy)
    let view  = screenView({push.pass.x})
    if Swag.vecAny(pixel >= cast(S32x2, view.viewport.xy))
    {
        return
    }

    let depth = fetchTexel(push.pass.y, pixel).x
    var color: F32x3
    if depth < 1 and push.pass.w != 0
    {
        let field    = ProbeField{volume: push.pass.w, data: push.params.x}
        let position = view.worldPosition(texelCenter(pixel, view.viewport.xy), depth)
        let normal   = readGBuffer({push.pass.z}, pixel).normal
        if push.params.z == CheckedView
        {
            var tracer = Tracer!{Mode}{scene: push.traceScene()}
            color = tracer.checkProbes(ref field, position, normal)
        }
        else
        {
            color = field.gather({position: position, normal: normal, diffuse: normal, specular: normal}).diagnostics.xyz
        }
    }

    Swag.Shader.store(imageAt!{.Rgba16F}(push.params.y), pixel, [color.x, color.y, color.z, 1])
}
