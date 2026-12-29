#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

private const LobeRays = 256_u32

// Gather each ray once. The distance maps pack the clamped distance beside the direction for a single shared read per ray.
// The irradiance maps store the odd-ray flag there.
private groupshared var RayDirections: [LobeRays] F32x4

private const EmitterRays = 32_u32
private groupshared var RayResults:        [LobeRays] F32x4
private groupshared var RaySettled:        [LobeRays] F32x4
private groupshared var EmitterDirections: [EmitterRays] F32x3
private groupshared var EmitterFluxes:     [EmitterRays] F32x3

// Per texel, then summed over the probe: the difference of luminance between the update and the stored irradiance, half the
// difference between the halves of the update, the stored luminance, the luminance of the update.
private groupshared var TileChange: [64] F32x4

private const NoiseFloor       = 0.02_f32     // Smallest noise an update is judged against, relative to the luminance of the probe.
private const ChangeHysteresis = 0.3_f32      // Least hysteresis after an edit of the lighting.
private const RampPower        = 3_u32        // Early updates emphasize the new indirect bounces.
private const BootstrapUpdates = 12_u32

// Returns the direction that a texel of a map `texels` across stands for.
func texelDirection(texel: U32x2, texels: u32)->F32x3 => probeDecode((cast(F32x2, texel) + 0.5) / cast(f32, texels) * 2 - 1)

// Returns the texels of the border of a map `size` across that repeat a texel of its edge, counted from its first interior texel: an edge folds
// onto itself, mirrored, a corner onto the opposite corner. Bilinear filtering across the edges of a map then reads the texels the sphere
// puts there.
func borderTexels(texel: S32x2, size: s32)->struct {side, end, corner: S32x2}
{
    let mirrored = size - 1 - texel.yx
    let isFirst  = texel == 0
    return {[isFirst.x ? -1 : size, mirrored.x], [mirrored.y, isFirst.y ? -1 : size], Swag.vecSelect(isFirst, cast(S32x2, [size, size]), cast(S32x2, [-1, -1]))}
}

// Writes a texel of a map, and the border texels that repeat it.
private func storeTile(image: *Swag.Shader.Image2D, origin, texel: U32x2, texels: u32, value: F32x4)
{
    let base   = cast(S32x2, origin)
    let t      = cast(S32x2, texel)
    let size   = cast(s32, texels)
    let border = borderTexels(t, size)
    let isEdge = (t == 0) | (t == size - 1)
    Swag.Shader.store(image, base + t, value)
    if isEdge.x
    {
        Swag.Shader.store(image, base + border.side, value)
    }

    if isEdge.y
    {
        Swag.Shader.store(image, base + border.end, value)
    }

    if Swag.vecAll(isEdge)
    {
        Swag.Shader.store(image, base + border.corner, value)
    }
}

// How the maps of a probe keep their history.
private struct ProbeAge
{
    updates, period, relit: u32
    hysteresis: f32
}

private func probeAge(field: *const ProbeField, probe: u32)->ProbeAge
{
    let history = field.history(probe)
    let period  = Swag.max(history.y, 1)
    return {Swag.max(field.stored(probe).w, 1), period, Swag.max(history.w, 1), Swag.pow(field.constants().params.x, cast(f32, period))}
}

// Blends the rays of the probes this frame updates into their irradiance maps, one workgroup per probe and one texel per
// invocation.
//
// Age the history by elapsed frames, with a shorter history for newly active probes and edits to the lighting. Settled
// irradiance discounts the gaps between batches so an infrequent update does not replace many samples at once. The blend also
// measures how far its update lies beyond its noise, which the schedule reads to update a probe whose light changed before
// the others.
#[Swag.Shader.Compute(8, 8)]
func updateProbeIrradiance(push: ProbePush)
{
    const Texels = ProbeIrradianceTexels
    let passes = probePasses(ref push, isWritten: true)
    let field  = passes.field
    let volume = field.constants()
    let slot   = Swag.Shader.workgroupId().x
    if slot >= passes.listed().x
    {
        return
    }

    let probe = passes.probeOf(slot)
    if field.state(probe) != ProbeActive
    {
        return
    }

    let local   = Swag.Shader.localInvocationIndex()
    let rays    = volume.rays
    let blended = rays.x - rays.y
    let results = passes.raysOf(slot)

    // Integrate the zeroth and first angular moments over the sphere before convolution. Power-sampled emitters already include
    // their inverse PDF.
    var moment: ProbeMoments

    // With no sampled mesh lights, skip both the fixed-ray payloads and the per-texel convolution of 32 zero fluxes.
    let emitters = volume.schedule.z == 0 ? rays.y : 0_u32
    if local < emitters
    {
        let data      = results.surface(local)
        let packed    = cast #bit (u32, data.x)
        let direction = probeDecode(Swag.Shader.unpackSnorm2x16(packed))
        let flux      = packed == 0 ? splat3(0) : data.yzw
        EmitterDirections[local] = direction
        EmitterFluxes[local]     = flux
        moment.add(direction, flux / (4 * Pi))
    }

    let isCellClosed = results.surface(rays.y).x < 0
    var index        = local
    while index < blended
    {
        let ray    = rays.y + index
        let result = results.light(ray)

        // A probe facing a back face sees no light that way. Only direct sky misses depend on the cell connection: keep the hit
        // radiance, including local emission and all indirect bounces.
        let isMiss   = result.w >= ProbeMissDistance
        let isHidden = isMiss and isCellClosed
        let radiance = result.w < 0 or isHidden ? splat3(0) : result.xyz
        let direct   = isHidden ? splat3(0) : results.surface(ray).yzw

        // Mark sky misses independently of their radiance, including a black sky. The odd rays also count apart, in luminance, for
        // the estimate of the noise of the update.
        let odd       = cast(f32, index & 1)
        let direction = field.rayDirection(probe, ray)
        RaySettled[index]    = [direct.x, direct.y, direct.z, isMiss and not isHidden ? 1.0_f32 : 0.0_f32]
        RayDirections[index] = [direction.x, direction.y, direction.z, odd]
        RayResults[index]    = [radiance.x, radiance.y, radiance.z, Swag.vecDot(radiance, Luminance) * odd]
        moment.add(direction, radiance / cast(f32, blended))
        index += Texels * Texels
    }

    Swag.Shader.workgroupBarrier()

    let image     = imageAt!{.Rgba16F}(push.target)
    let texel     = Swag.Shader.localInvocationId().xy
    let origin    = field.tileOrigin(probe, Texels)
    let age       = probeAge(ref field, probe)
    let direction = texelDirection(texel, Texels)
    var settled, localDirect: F32x3
    var sum, reflectedSky:    F32x4
    var weight, weightOdd, lobes = 0.0_f32
    for i in blended
    {
        let ray    = RayDirections[i]
        let sky    = RaySettled[i]
        let cosine = Swag.max(Swag.vecDot(direction, ray.xyz), 0)
        sum       += RayResults[i] * cosine
        weight    += cosine
        weightOdd += cosine * ray.w
        settled   += sky.xyz * cosine

        // A diffuse hemisphere can see the sky above a wall even when the reflection points into it. Measure the open fraction with
        // the same lobe as the distance atlas. Use geometry, not HDR brightness, so an open sky stays unattenuated.
        let c2   = cosine * cosine
        let c4   = c2 * c2
        let c8   = c4 * c4
        let lobe = c8 * c8 * c8
        localDirect  += sky.xyz * ((1 - sky.w) * cosine)
        reflectedSky += cast(F32x4, [sky.x, sky.y, sky.z, 1]) * (sky.w * lobe)
        lobes        += lobe
    }

    // Give new bounces more weight during bootstrap. Once they have propagated, a running mean makes individual noisy batches
    // count less. Start it with the effective sample count of the bootstrap so the blend stays continuous at the changeover. An
    // edit of the lighting restarts a plain mean from the first update after it, never below `ChangeHysteresis`, which a light
    // animated every frame then keeps: the probe forgets the old light at once, and its noise falls as the updates since the edit
    // grow.
    const BootstrapWeight = cast(f32, RampPower + 1) / cast(f32, BootstrapUpdates + RampPower)
    let updates        = age.updates
    let count          = cast(f32, updates)
    var settledHistory = Swag.min(age.hysteresis, 1 - 1 / count)
    let sampleWeight   = updates <= BootstrapUpdates ?
                         cast(f32, RampPower + 1) / (count + cast(f32, RampPower)) :
                         1 / (1 / BootstrapWeight + cast(f32, updates - BootstrapUpdates))
    var hysteresis = Swag.min(age.hysteresis, 1 - sampleWeight)
    let relit      = cast(f32, age.relit)
    if age.relit < updates
    {
        let edited = Swag.max(1 - 1 / relit, ChangeHysteresis)
        hysteresis     = Swag.min(hysteresis, edited)
        settledHistory = Swag.min(settledHistory, edited)
    }

    // The tile may still hold data from a different world cell or origin.
    let hasHistory = updates > 1
    let pixel      = cast(S32x2, origin + texel)
    let previous   = hasHistory ? Swag.Shader.load(image, pixel).xyz : splat3(0)

    // Power samples already include the inverse combined sample density. Add them to both terms so only diffuse bounces use
    // bootstrap history.
    var direct: F32x3
    var oddFlux = 0.0_f32
    for i in emitters
    {
        let flux = EmitterFluxes[i] * Swag.max(Swag.vecDot(direction, EmitterDirections[i]), 0)
        direct  += flux
        oddFlux += Swag.vecDot(flux, Luminance) * cast(f32, i & 1)
    }

    // A texel no ray reached keeps its value. The cosine-weighted mean of the radiance, times pi, is the irradiance.
    let isReached = weight > 1e-6
    let toMean    = Pi / weight
    let value     = (isReached ? sum.xyz * toMean : previous) + direct

    // How far this update lies from the stored irradiance, over the whole probe, against how far its two halves, the even and the
    // odd rays, lie from each other: half their difference has the spread of the noise of the update. Within the noise, the probe
    // keeps its full hysteresis and does not flicker; well beyond it, the light changed (after the adaptive hysteresis of
    // Majercik et al. 2021). The fixed rays come in pairs. Each power sample already carries the full batch PDF, so each half
    // needs twice its share of the flux.
    let newLuminance  = Swag.vecDot(value, Luminance)
    let oldLuminance  = Swag.vecDot(previous, Luminance)
    let weightEven    = weight - weightOdd
    let fluxLuminance = Swag.vecDot(direct, Luminance)
    let sphere        = newLuminance - fluxLuminance
    let oddLight      = (weightOdd > 1e-6 ? sum.w * Pi / weightOdd : sphere) + 2 * oddFlux
    let evenLight     = (weightEven > 1e-6 ? (Swag.vecDot(sum.xyz, Luminance) - sum.w) * Pi / weightEven : sphere) + 2 * (fluxLuminance - oddFlux)
    TileChange[local] = [Swag.abs(newLuminance - oldLuminance), 0.5 * Swag.abs(oddLight - evenLight), oldLuminance, newLuminance]

    // Recycle the ray directions once every lane has convolved them.
    Swag.Shader.workgroupBarrier()
    for c in 3_u32
    {
        RayDirections[local + 64 * c] = moment.rows[c]
    }

    // Fold two binary levels at a time, keeping the same pairwise sums. Each lane owns four distinct entries. Only lane zero
    // consumes the final value.
    var stride = Texels * Texels / 4
    while stride > 0
    {
        Swag.Shader.workgroupBarrier()
        if local < stride
        {
            let even = TileChange[local] + TileChange[local + 2 * stride]
            let odd  = TileChange[local + stride] + TileChange[local + 3 * stride]
            TileChange[local] = even + odd
            for c in 3_u32
            {
                let i = local + 64 * c
                RayDirections[i] = RayDirections[i] + (RayDirections[i + stride] + RayDirections[i + 2 * stride] + RayDirections[i + 3 * stride])
            }
        }

        stride >>= 2
    }

    // Excess orders the schedule. For blending, require a sustained signed change above the noise floor instead. Apply the
    // response one batch late so an unusually bright sample cannot increase its own weight.
    if local == 0
    {
        let data  = writableAt!{U32x4}(push.data)
        let total = TileChange[0]
        let noise = Swag.max(Swag.max(total.y, NoiseFloor * Swag.max(total.z, total.w)), 1e-9)
        writableAt!{f32}(push.data)[(probe * ProbeDataTexels + 2) * 4 + 2] = updates <= 1 ? 0.0_f32 : total.x / noise

        // Do not mistake the bootstrap of a scrolling grid for a change in illumination. Only shorten a mature probe's history.
        let address  = field.momentIndex(probe)
        let isRelit  = age.relit > 1
        let drift    = isRelit ? cast #bit (f32, data[address + 1].w) : 0.0_f32
        let response = smoothstep(0.80, 0.98, Swag.abs(drift)) * smoothstep(12, 24, relit)
        let limit    = mix(1.0_f32, 0.65_f32, response)
        TileChange[0] = splat4(limit)
        let delta    = (total.w - total.z) / noise
        let strength = smoothstep(2, 5, Swag.abs(delta))
        let evidence = delta < 0 ? -strength : strength

        // Keep the unnormalized moment through temporal integration so a dark batch has little influence on the direction of a bright
        // one.
        var prior: ProbeMoments
        if hasHistory
        {
            prior = field.moments(address)
        }

        func packed(rays: F32x4, prior: F32x4, share: f32)->U32x2
        {
            let kept = clamp(mix(rays, prior, share), splat4(-65504), splat4(65504))
            return [Swag.Shader.packHalf2x16(kept.xy), Swag.Shader.packHalf2x16(kept.zw)]
        }

        let share = Swag.min(settledHistory, limit)
        let r     = packed(RayDirections[0], prior.rows[0], share)
        let g     = packed(RayDirections[64], prior.rows[1], share)
        let b     = packed(RayDirections[128], prior.rows[2], share)
        data[address]     = [r.x, r.y, g.x, g.y]
        data[address + 1] = [b.x, b.y, 0, cast #bit (u32, isRelit ? mix(drift, evidence, 0.35) : 0.0_f32)]
    }

    Swag.Shader.workgroupBarrier()

    // A long wait between two batches does not make the new rays independent observations of every skipped frame. When the signal
    // has settled, age it by the square root of the interval. Keep the configured per-frame response at edits and during
    // propagation.
    let limit  = TileChange[0].x
    let mature = smoothstep(8, 16, cast(f32, Swag.min(updates, age.relit)))
    let steady = Swag.pow(volume.params.x, Swag.sqrt(cast(f32, age.period)))
    let stable = Swag.min(steady, 1 - 1 / relit)
    hysteresis     = Swag.min(mix(hysteresis, Swag.max(hysteresis, stable), mature), limit)
    settledHistory = Swag.min(mix(settledHistory, Swag.max(settledHistory, stable), mature), limit)

    // The light that does not come from the probes, the emission and direct light at a hit and the environment on a miss, is
    // whole from the first update. Average that term with a plain mean, apart from the bounces: their bootstrap weighting would
    // count its noise several times over, and propagating later bounces cannot amplify a rare emissive hit.
    let row          = volume.tileOf(probe).y
    let historyPixel = cast(S32x2, cast(U32x2, [origin.x, volume.tiles.y * (Texels + 2) + row * Texels]) + texel)
    let localOrigin  = origin + cast(U32x2, [0, field.localOffset()])
    let skyOrigin    = origin + cast(U32x2, [0, field.skyOffset()])
    var history, priorLocal: F32x3
    var priorSky: F32x4
    if hasHistory
    {
        history    = Swag.Shader.load(image, historyPixel).xyz
        priorLocal = Swag.Shader.load(image, cast(S32x2, localOrigin + texel)).xyz
        priorSky   = Swag.Shader.load(image, cast(S32x2, skyOrigin + texel))
    }

    settled = isReached ? settled * toMean + direct : history
    let oldIndirect = Swag.max(previous - history, 0)
    let indirect    = mix(Swag.max(value - settled, 0), oldIndirect, hysteresis)
    settled = mix(settled, history, settledHistory)

    // Separate local transport before converting to half. Subtracting a saturated sky from a saturated total would also erase
    // local light.
    var localLight = priorLocal
    if isReached
    {
        localLight = indirect + mix(localDirect * toMean + direct, Swag.max(priorLocal - oldIndirect, 0), settledHistory)
    }

    // Integrate the actual color through the opening, including black misses in visibility. A narrow lobe may receive no rays
    // this batch.
    var sky = priorSky
    if lobes > 1e-6
    {
        sky = mix(reflectedSky * cast(F32x4, [Pi, Pi, Pi, 1]) / lobes, priorSky, settledHistory)
    }

    func opaque(light: F32x3, alpha: f32)->F32x4
    {
        let c = Swag.min(light, 65504)
        return [c.x, c.y, c.z, alpha]
    }

    Swag.Shader.store(image, historyPixel, opaque(settled, 0))
    storeTile(image, localOrigin, texel, Texels, opaque(localLight, 0))
    storeTile(image, skyOrigin, texel, Texels, Swag.min(sky, 65504))
    storeTile(image, origin, texel, Texels, opaque(indirect + settled, 1))
}

impl ProbeMoments
{
    // Adds the light that arrives from a direction.
    mtd add(direction, light: F32x3)
    {
        let place: F32x4 = [direction.x, direction.y, direction.z, 1]
        .rows[0] += place * light.x
        .rows[1] += place * light.y
        .rows[2] += place * light.z
    }
}

// Blends the rays of the probes this frame updates into their distance maps, one workgroup per probe.
//
// Each invocation blends four texels, which share the same ray data when accumulating the mean and mean square distances.
#[Swag.Shader.Compute(8, 8)]
func updateProbeVisibility(push: ProbePush)
{
    const Texels = ProbeVisibilityTexels
    const Half   = Texels / 2
    let passes = probePasses(ref push)
    let field  = passes.field
    let slot   = Swag.Shader.workgroupId().x
    if slot >= passes.listed().x
    {
        return
    }

    let probe = passes.probeOf(slot)
    if field.state(probe) != ProbeActive
    {
        return
    }

    let rays    = field.constants().rays
    let blended = rays.x - rays.y
    let results = passes.raysOf(slot)
    let inverse = field.cascade(probe / field.storage().w).inverseSpacing
    var index   = Swag.Shader.localInvocationIndex()
    while index < blended
    {
        // A corner probe can be a cell diagonal from the receiver even before relocation. Include another 0.45 cells per axis so a
        // distant miss cannot occlude a receiver within the relocated probe's interpolation support.
        //
        // A front hit on a proxy level of detail counts as far as the drawn surface may lie behind it, so that the points of that
        // surface stay visible from the probe. Store both moments in cell units. Squared world distances overflow half precision on
        // wide grids and lose precision on miniature scenes. After resolving front and back faces, use the sign to mark a sky miss.
        let ray       = rays.y + index
        let hit       = results.light(ray).w
        let travel    = hit >= 0 ? hit + Swag.abs(results.surface(ray).x) : -hit
        let distance  = Swag.min(travel * inverse, 2.52)
        let direction = field.rayDirection(probe, ray)
        RayDirections[index] = [direction.x, direction.y, direction.z, hit >= ProbeMissDistance ? -distance : distance]
        index += 64
    }

    Swag.Shader.workgroupBarrier()

    // Opposite directions fold across the diagonals of the octahedron. Pair each left-half texel with its antipode on the right.
    // At most one member of a pair can contribute to a ray's visibility lobe.
    let image  = imageAt!{.Rg16F}(push.target)
    let texel  = Swag.Shader.localInvocationId().xy
    let origin = field.tileOrigin(probe, Texels)
    let d0     = texelDirection(texel, Texels)
    let d1     = texelDirection(texel + cast(U32x2, [0, Half]), Texels)
    var sum, squared, weights: F32x4
    for i in blended
    {
        // A cosine to the power 24 keeps the kernel wide enough to blend several rotating rays at blocker edges. Truncate weights
        // below 2^-24.
        let ray           = RayDirections[i]
        let cosine: F32x2 = [Swag.vecDot(d0, ray.xyz), Swag.vecDot(d1, ray.xyz)]
        let c2            = cosine * cosine
        let c4            = c2 * c2
        let c8            = c4 * c4
        let kernel        = c8 * c8 * c8
        let facing: F32x4 = [cosine.x, cosine.y, -cosine.x, -cosine.y]

        // A sky miss supplies only a lower bound. Near a roof edge, giving that bound the same weight as a measured hit pushes the
        // mean past the roof. Normalize both moments with the same weights so open sky stays open.
        let lobe = Swag.vecSelect(facing >= 0.5, kernel.xyxy, splat4(0)) * (ray.w < 0 ? 0.125_f32 : 1.0_f32)
        sum     += lobe * Swag.abs(ray.w)
        squared += lobe * (ray.w * ray.w)
        weights += lobe
    }

    let age               = probeAge(ref field, probe)
    let hysteresis        = Swag.min(age.hysteresis, 1 - 1 / cast(f32, age.updates))
    let pixels: [4] U32x2 = [texel, texel + cast(U32x2, [0, Half]), texel.yx + Half, cast(U32x2, [Texels - 1 - texel.y, Half - 1 - texel.x])]
    for i in 4_u32
    {
        // The tile may still hold data from a different world cell or origin.
        let pixel    = pixels[i]
        let previous = age.updates > 1 ? Swag.Shader.load(image, cast(S32x2, origin + pixel)) : splat4(0)
        let value    = weights[i] > 1e-6 ? cast(F32x4, [sum[i] / weights[i], squared[i] / weights[i], 0, 1]) : previous
        storeTile(image, origin, pixel, Texels, mix(value, previous, hysteresis))
    }
}
