#global internal
#global namespace Shading

// Lights the cells of the volumetric fog: see `fog.swg`.

struct FogLightPush
{
    view:        ConstElements!{ScreenView}
    depth:       Sampled
    destination: u32       // Cells, or the marks of the frame for `markCells`.
    history:     u32       // Cells of the frame before, or the image of the extinction that `markCells` writes.
    size:        u32       // Columns across, then down from bit 16.
    probes:      u32       // Constants of the probe volume, zero for none.
    slices:      u32       // Slices, then fog volumes from bit 16.
    volumes:     u32       // Descriptor of these volumes, or the texture of the extinction once `markCells` found it.
    medium:      F32x4     // Density, base height, falloff with the height, anisotropy.
    toward:      F32x3     // Unit direction to a light that the light data does not have.
    far:         f32
    illuminance: F32x3     // What this light scatters, zero for none.
    noise:       f32
    irradiance:  u32     // Texture of the irradiance of the sky, and the share of it that the medium scatters.
    skyShare:    f32
    albedo:      f32
    blend:       f32     // Least share of the frame over its history.
    lights:      u32     // Descriptors of the light data and of the shadow atlas.
    atlas:       u32
    flags:       u32         // `FogLightData` and the ones after it, then the local lights that a cell can have, from bit 8.
    reach:       Sampled     // Depths of the columns.
    wind:        F32x3       // Offset of the noise in the world.
    probeShare:  f32         // Share of the light of the probes that the medium scatters.
}

#assert(#sizeof(FogLightPush) == 128)

const FogLightData          = 1_u32           // The light data has the lights of the scene.
const FogLightShadows       = 2_u32           // The atlas has their shadows.
const FogLocalShadows       = 4_u32           // Local lights read theirs too.
const FogHistory            = 8_u32           // The cells of the frame before are valid.
const FogVirtualShadows     = 16_u32          // Directional lights read their pages of the virtual shadow maps.
const FogPagesMarked        = 32_u32          // `markCells` ran.
const FogMediumBins         = 64_u32          // The volume buffer includes particles or local edits in its bins.
const FogParticleShadows    = 128_u32         // Puffs attenuate the dominant direct source.
const FogParticleTwoSamples = 1_u32 << 16     // Sample particle media twice along the cell depth.
const FogSceneBins          = 1_u32 << 18     // Local scene volumes have a mask per block.
const FogShadowRejection     = 1_u32 << 19     // Speed up changes supported by the local shadow maps.
const FogLightRejectionShift = 24_u32         // High byte holds the faster history rejection after a light edit.

// Bits above the sixteen particle indices in the medium mask.
const FogParticleHistory    = 1_u32 << 16     // Current or previous particle media can contribute.
const FogExtinctionChanged  = 1_u32 << 17     // A local volume's current or previous bounds cover this block.

// A fog volume: the columns that take a point to its space.
struct FogShape
{
    axisX, axisY, axisZ: F32x4
    density: f32
    edge:    f32     // Share of the way to its center where it fades in.
    kind:    f32     // Zero for a box, one for a sphere.
    unused:  f32
}

private func hash(p: F32x3)->f32
{
    let q = p + Swag.vecDot(p, p.yzx + 33.33)
    return fraction((q.x + q.y) * q.z)
}

private func valueNoise(p: F32x3)->f32
{
    // The corners of a cell of the noise only have two places on each axis.
    let cell = Swag.floor(p)
    let low  = fraction(cell * 0.1031)
    let high = fraction((cell + 1) * 0.1031)
    let part = p - cell
    let f    = part * part * (3 - 2 * part)
    let a    = mix(hash(low), hash([high.x, low.y, low.z]), f.x)
    let b    = mix(hash([low.x, high.y, low.z]), hash([high.x, high.y, low.z]), f.x)
    let c    = mix(hash([low.x, low.y, high.z]), hash([high.x, low.y, high.z]), f.x)
    let d    = mix(hash([low.x, high.y, high.z]), hash(high), f.x)
    return mix(mix(a, b, f.y), mix(c, d, f.y), f.z)
}

// What a cell is lit at: a point in it.
struct FogPoint
{
    place:  F32x3
    ray:    F32x3     // Unit direction from the camera.
    across: F32x2     // Of the view, from -1 to 1.
    depth:  f32
}

// An unshadowed local contribution at the point where a fog cell is lit.
private struct FogLocalContribution
{
    color:    F32x3
    toward:   F32x3
    distance: f32
    light:    u32
}

// The strongest visible direct contribution at a fog cell.
struct DominantFogLight
{
    color, toward: F32x3
    distance:      f32
    score:         f32
    runnerUp:      f32
    enabled:       bool
}

impl DominantFogLight
{
    mtd consider(color, toward: F32x3, distance: f32)
    {
        if .enabled and distance > 1e-5
        {
            let score = Swag.vecDot(color, Luminance)
            if score > .score
            {
                .runnerUp = .score
                .color    = color
                .toward   = toward
                .distance = distance
                .score    = score
            }
            else
            {
                .runnerUp = Swag.max(.runnerUp, score)
            }
        }
    }
}

// Integral of the squared spherical falloff along a unit-radius chord.
private func particlePrimitive(u, height: f32)->f32
{
    let square = u * u
    return u * (height * height - (2.0_f32 / 3.0_f32) * height * square + 0.2 * square * square)
}

// Broad deformation carries the mass, billows reshape it, and grain erodes its exposed edges.
private func particleProfile(local: F32x3, parameters: F32x4, footprint, envelope: f32)->f32
{
    let frequency    = 3.8 * parameters.y
    let broadWeight  = 1 - smoothstep(0.52, 1.18, footprint * 1.85)
    let billowWeight = 1 - smoothstep(0.40, 1.06, footprint * frequency)
    let grainWeight  = 1 - smoothstep(0.37, 1.02, footprint * frequency * 2.03)
    if Swag.max(broadWeight, billowWeight) <= 0
    {
        return envelope
    }

    let seed = fraction(cast(F32x3, [parameters.z, parameters.w, parameters.z + parameters.w]) *
                        cast(F32x3, [0.618034, 0.754878, 0.569840])) * 79
    let rotated: F32x3 = [Swag.vecDot(local, cast(F32x3, [0.8, -0.6, 0])),
                          Swag.vecDot(local, cast(F32x3, [0.36, 0.48, -0.8])),
                          Swag.vecDot(local, cast(F32x3, [0.48, 0.64, 0.6]))]
    let warp     = valueNoise(rotated * 1.39 + seed + 13.7) - 0.5
    let warped   = rotated + cast(F32x3, [0.65, -0.41, 0.52]) * warp
    let strength = parameters.x
    var mass     = envelope
    if broadWeight > 0
    {
        let broad = valueNoise(rotated * 1.85 + seed)
        mass += (broad - 0.54) * (1.42 * broadWeight * strength)
    }

    if billowWeight > 0
    {
        let billow    = 1 - Swag.abs(valueNoise(warped.zxy * frequency + seed + 8.9) * 2 - 1)
        let edge      = 1 - smoothstep(0.40, 0.96, mass)
        let porosity  = smoothstep(0.30, 0.78, billow)
        let influence = billowWeight * strength
        mass += (billow - 0.62) * (1.24 * influence) * (0.42 + 0.58 * edge)
        mass *= mix(1.0_f32, 0.22 + 1.10 * porosity, influence)
    }

    if grainWeight > 0
    {
        let grain   = valueNoise(warped.yzx * (frequency * 2.03) + seed + 23.7)
        let exposed = 1 - smoothstep(0.33, 0.86, mass)
        mass -= Swag.max(0.64 - grain, 0) * (1.45 * grainWeight * strength) * exposed
    }

    return clamp(mass, 0.0_f32, Swag.min(1, envelope * 3.2))
}

private func particleShadowDetail(local: F32x3, parameters: F32x4, footprint: f32)->f32
{
    let envelope = Swag.max(1 - Swag.vecDot(local, local), 0)
    return particleProfile(local, parameters, footprint, envelope) - envelope
}

// The segment between a point and a light, in the image.
struct FogSight
{
    start, step: F32x4
    along:       f32
}

impl FogLightPush
{
    mtd const gridSize()->U32x2         => [.size & 0xFFFF, .size >> 16]
    mtd const sliceCount()->u32         => .slices & 0xFFFF
    mtd const has(flag: u32)->bool      => (.flags & flag) != 0
    mtd const phase(cosine: f32)->f32   => fogPhase(cosine, clamp(.medium.w, -0.95_f32, 0.95_f32))
    mtd const texels()->[*] const U32x4 => bufferAt!{U32x4}(.lights)

    // Returns the point of the ray at the place `across` of the grid, at `depth`.
    mtd const pointAt(view: *const ScreenView, across: F32x2, depth: f32)->FogPoint
    {
        let uv  = across / cast(F32x2, .gridSize())
        let ray = FogRay.through(view, uv)
        return {ray.origin + ray.toward * depth, ray.toward / ray.stretch, uv * 2 - 1, depth}
    }

    // Returns the extinction one shape adds at `point` in homogeneous world coordinates.
    private func shapeExtinction(shape: FogShape, point: F32x4)->f32
    {
        let at       = Swag.abs(cast(F32x3, [Swag.vecDot(point, shape.axisX), Swag.vecDot(point, shape.axisY), Swag.vecDot(point, shape.axisZ)]))
        let distance = shape.kind < 0.5 ? Swag.max(at.x, Swag.max(at.y, at.z)) : Swag.sqrt(Swag.vecDot(at, at))
        return distance < 1 ? shape.density * clamp((1 - distance) / Swag.max(shape.edge, 1e-3), 0.0_f32, 1.0_f32) : 0
    }

    private mtd const blockIndex(cell: U32x3)->u32
    {
        let groups = (.gridSize() + 7) / 8
        let bin    = cell / 8
        return bin.x + (bin.y + bin.z * groups.y) * groups.x
    }

    // Returns the scene volume mask, stored after the shapes, particles and optional particle masks.
    private mtd const sceneMask(cell: U32x3)->u32
    {
        var first = ((.slices >> 16) & 255) * 16 + (.slices >> 24) * 12
        if .has(FogMediumBins)
        {
            let groups = (.gridSize() + 7) / 8
            let blocks = groups.x * groups.y * ((.sliceCount() + 7) / 8)
            first += (blocks + 3) & ~3_u32
        }

        return bufferAt!{u32}(.volumes)[first + .blockIndex(cell)]
    }

    // Returns the extinction that the scene volumes add at `place`.
    private mtd const volumeExtinction(place: F32x3, cell: U32x3)->f32
    {
        let point  = withAlpha(place, 1)
        let shapes = bufferAt!{FogShape}(.volumes)
        var result = 0.0_f32
        if .has(FogSceneBins)
        {
            var active = .sceneMask(cell)
            while active != 0
            {
                let index = Swag.trailingZeros(active)
                active &= active - 1
                result += shapeExtinction(shapes[index], point)
            }
        }
        else
        {
            for index in (.slices >> 16) & 255
            {
                result += shapeExtinction(shapes[index], point)
            }
        }

        return result
    }

    // Returns the mask of the 8 by 8 by 8 bin that contains the cell.
    mtd const mediumMask(cell: U32x3)->u32
    {
        if not .has(FogMediumBins)
        {
            return 0
        }

        let first = ((.slices >> 16) & 255) * 16 + (.slices >> 24) * 12
        return bufferAt!{u32}(.volumes)[first + .blockIndex(cell)]
    }

    // Returns emitted RGB per meter and extinction of the puffs named by the bin.
    mtd const particleMedium(mask: u32, place: F32x3, footprint: f32)->F32x4
    {
        var active = mask & 0xFFFF
        if not active
        {
            return splat4(0)
        }

        let first   = ((.slices >> 16) & 255) * 4
        let volumes = bufferAt!{F32x4}(.volumes)
        var result: F32x4
        while active != 0
        {
            let i = Swag.trailingZeros(active)
            active &= active - 1
            let at     = first + i * 3
            let sphere = volumes[at]
            let local  = (place - sphere.xyz) / sphere.w
            let square = Swag.vecDot(local, local)
            if square >= 1
            {
                continue
            }

            let envelope   = 1 - square
            let parameters = volumes[at + 2]
            var shaped     = envelope
            if parameters.x > 0
            {
                shaped = particleProfile(local, parameters, footprint / sphere.w, envelope)
            }

            result += volumes[at + 1] * (shaped * shaped)
        }

        return result
    }

    // Integrates the smooth extinction envelope of each selected puff along one light ray.
    mtd const particleTransmittance(place, toward: F32x3, distance: f32)->f32
    {
        let first   = ((.slices >> 16) & 255) * 4
        let volumes = bufferAt!{F32x4}(.volumes)
        var optical, strongest, runnerUp: f32
        var chordOrigin: F32x3
        var chordNoise:  F32x4
        var chordLength: f32
        let refine  = .has(FogParticleTwoSamples)
        for i in .slices >> 24
        {
            let at     = first + i * 3
            let sphere = volumes[at]
            let local  = (place - sphere.xyz) / sphere.w
            let axis   = Swag.vecDot(local, toward)
            let height = 1 - Swag.max(Swag.vecDot(local, local) - axis * axis, 0)
            if height > 0
            {
                let reach = Swag.sqrt(height)
                let lo    = Swag.max(-reach, axis)
                let hi    = Swag.min(reach, axis + distance / sphere.w)
                if hi > lo
                {
                    let parameters = volumes[at + 2]
                    let density    = volumes[at + 1].w * mix(1.0_f32, 0.65_f32, parameters.x)
                    let depth      = Swag.max(particlePrimitive(hi, height) - particlePrimitive(lo, height), 0) * sphere.w * density
                    optical += depth
                    if refine
                    {
                        if depth > strongest
                        {
                            runnerUp    = strongest
                            strongest   = depth
                            chordOrigin = local + toward * (lo - axis)
                            chordLength = hi - lo
                            chordNoise  = parameters
                        }
                        else
                        {
                            runnerUp = Swag.max(runnerUp, depth)
                        }
                    }
                }
            }
        }

        // Keep the analytic integral and refine at most one chord. Fade its detail at ties.
        if strongest > runnerUp and chordNoise.x > 0 and optical < 16
        {
            let step       = toward * chordLength
            let footprint  = chordLength * 0.25
            let near       = particleShadowDetail(chordOrigin + step * 0.22, chordNoise, footprint)
            let middle     = particleShadowDetail(chordOrigin + step * 0.50, chordNoise, footprint)
            let far        = particleShadowDetail(chordOrigin + step * 0.78, chordNoise, footprint)
            let correction = clamp((near + 2 * middle + far) * 0.75, -0.75_f32, 1.0_f32)
            optical += (strongest - runnerUp) * correction
        }

        return Swag.exp(-Swag.min(optical, 16))
    }

    // Returns the extinction of the medium at `place`: its profile with the height and the fog volumes, that two octaves of noise shape. The
    // wind carries the finer one faster.
    mtd const extinctionAt(place: F32x3, cell: U32x3)->f32
    {
        let profile = .medium.z > 0 ? .medium.x * Swag.exp(-Swag.max(place.y - .medium.y, 0) * .medium.z) : .medium.x
        let density = profile + .volumeExtinction(place, cell)
        if .noise <= 0
        {
            return density
        }

        let coarse = valueNoise((place - .wind) * 0.19)
        let detail = valueNoise((place - .wind * 1.7) * 0.71 + 19.17)
        return density * mix(1.0_f32, mix(0.35_f32, 1.65_f32, coarse * 0.7 + detail * 0.3), .noise)
    }

    // Returns the light of a source that a point scatters along `ray`, by unit of extinction, after its way of `distance` through the medium.
    //
    // The share that the medium takes from the beam scatters once more, in every direction: dense fog stays bright.
    private mtd const scattered(illuminance: F32x3, place, toward, ray: F32x3, distance: f32)->F32x3
    {
        let passing = Swag.exp(-heightOpticalDepth(.medium.xyz, place.y, toward.y, distance))
        return illuminance * (passing * .phase(Swag.vecDot(ray, toward)) + (1 - passing) * .albedo * (0.25 / Pi))
    }

    // Reports whether the light toward `toward` reaches a point, from the depth of the image at four places on the way, as far as half the
    // depth of the point.
    //
    // A surface has a thickness of a fifth of its depth: it does not shadow the medium far behind it.
    private mtd const isSeen(view: *const ScreenView, point: *const FogPoint, toward: F32x3, jitter: f32)->bool
    {
        let start = transform(view.viewProjection, withAlpha(point.place, 1))
        let step  = transform(view.viewProjection, withAlpha(toward, 0))
        let along = -Swag.vecDot(cast(F32x3, [view.view[0].z, view.view[1].z, view.view[2].z]), toward)
        for i in 4
        {
            let t        = (cast(f32, i) + jitter) * 0.25
            let way      = point.depth * 0.5 * t * t
            let clip     = start + step * way
            let uv       = clip.xy / clip.w * 0.5 + 0.5
            let distance = point.depth + along * way
            if distance <= 0 or Swag.vecAny(uv < 0) or Swag.vecAny(uv > 1)
            {
                continue
            }

            let stored = .depth.sample(view.nearest(), uv).x
            if stored < 1
            {
                let blocker = view.linearDepth(stored)
                let behind  = distance - blocker
                if behind > Swag.max(distance * 0.025, 1e-3) and behind < blocker * 0.2
                {
                    return false
                }
            }
        }

        return true
    }

    // Returns the share of the light that reaches `place` in a view of the atlas, or -1 when this view does not cover it.
    private mtd const viewLight(index: u32, sampler: u32, place: F32x3)->f32
    {
        let shadow = cast(*const ShadowView, ref .texels()[bufferAt!{LightDataHeader}(.lights)[0].sections.y + index * 8])
        let clip   = transform(shadow.toView, withAlpha(place, 1))
        if clip.w <= 0 or clip.z < 0 or clip.z > clip.w
        {
            return -1
        }

        let at   = clip.xyz / clip.w
        let rect = shadow.rect
        if Swag.vecAny(at.xy < rect.xy) or Swag.vecAny(at.xy > rect.zw)
        {
            return -1
        }

        let atlas = textureAt(.atlas)
        let f     = fraction(at.xy * cast(F32x2, Swag.Shader.extent(atlas, 0)) - 0.5)
        return litWeight(splat4(at.z - 1e-4), Swag.Shader.gather(atlas, samplerAt(sampler), at.xy), tapWeights(f))
    }

    // Returns the share of a directional light that reaches a point, from the finest of its cascades that covers it.
    private mtd const cascadeLight(light: *const LightRecord, index, sampler: u32, point: *const FogPoint)->f32
    {
        let count  = light.shadowViewCount()
        let header = bufferAt!{LightDataHeader}(.lights)
        let end    = header[0].splits[index][count - 1]
        if point.depth <= end
        {
            for cascade in count
            {
                let lit = .viewLight(light.shadow + cascade, sampler, point.place)
                if lit >= 0
                {
                    return fadeCascadeShadow(lit, point.depth, header[0].cascadeFade[index], end)
                }
            }
        }

        return 1
    }

    // Returns the level of the pages whose texels have the size of a cell at `depth`.
    private mtd const pageLevel(view: *const ScreenView, pages: ShadowPages, depth: f32)->f32
    {
        return pages.shadow().levelOf(view.spread(depth) * 2 / (Swag.abs(view.projection.y) * cast(f32, .gridSize().y)))
    }

    // Marks the pages of the directional lights that a point reads.
    mtd const markPages(view: *const ScreenView, point: *const FogPoint)
    {
        let header = bufferAt!{LightDataHeader}(.lights)
        for light in header[0].clusterCounts.w
        {
            let record = header[0].directional[light].w
            if record != 0
            {
                let pages = ShadowPages{.lights, record}
                PageMarks.ofLight(.destination, light).markPoint(pages, point.place, .pageLevel(view, pages, point.depth))
            }
        }
    }

    // Finds the share of a directional light that reaches a point through its pages, that it marks when nothing did. Returns false when no
    // drawn page has it.
    private mtd const pageLight(view: *const ScreenView, light: u32, point: *const FogPoint, lit: *f32)->bool
    {
        let record = bufferAt!{LightDataHeader}(.lights)[0].directional[light].w
        if record == 0
        {
            return false
        }

        let pages = ShadowPages{.lights, record}
        let level = .pageLevel(view, pages, point.depth)
        let marks = pages.shadow().marks
        if marks != 0 and not .has(FogPagesMarked)
        {
            PageMarks.ofLight(marks, light).markPoint(pages, point.place, level)
        }

        return pages.pointVisibility(point.place, level, view.samplers.x, lit)
    }

    // Returns the share of a local light that reaches the point `away` from it, or -1 without a valid shadow sample.
    // Read the view of a spot or the cube face on the longest axis.
    private mtd const localLight(light: *const LightRecord, sampler: u32, away: F32x3)->f32
    {
        var index = light.shadow
        if light.shape() != .Spot
        {
            let size  = Swag.abs(away)
            let axis  = size.x >= size.y and size.x >= size.z ? 0_u32 : size.y >= size.z ? 1_u32 : 2_u32
            let along = axis == 0 ? away.x : axis == 1 ? away.y : away.z
            let bit   = 1_u32 << (axis * 2 + (along > 0 ? 0 : 1))
            let faces = light.shadows.y
            if (faces & bit) == 0
            {
                return -1
            }

            index += Swag.countOnes(faces & (bit - 1))
        }

        return .viewLight(index, sampler, light.position.xyz + away)
    }

    private mtd const localContribution(point: *const FogPoint, records, index: u32)->FogLocalContribution
    {
        let place    = bufferAt!{u32}(.lights)[index]
        let light    = cast(*const LightRecord, ref .texels()[records + place * 6])
        let toLight  = light.position.xyz - point.place
        let distance = Swag.sqrt(Swag.vecDot(toLight, toLight))
        let toward   = toLight / Swag.max(distance, 1e-6)
        let arriving = light.fogIlluminance(toward, distance)
        let color    = arriving.x + arriving.y + arriving.z > 0
                       ? .scattered(arriving, point.place, toward, point.ray, distance)
                       : splat3(0)
        return {color, toward, distance, place}
    }

    // Reserve the final slot for the strongest remaining contribution at this cell. Rank
    // before sampling shadows so the number of shadow reads still follows the light budget.
    private mtd const strongestLocal(point: *const FogPoint, records, first, end: u32, best: FogLocalContribution)->FogLocalContribution
    {
        var result = best
        var score  = Swag.vecDot(best.color, Luminance)
        for i in first until end
        {
            let sample = .localContribution(point, records, i)
            let weight = Swag.vecDot(sample.color, Luminance)
            if weight > score
            {
                result = sample
                score  = weight
            }
        }

        return result
    }

    // Returns the light of the light data that a point scatters toward the camera, by unit of extinction.
    mtd const sceneLight(view: *const ScreenView, point: *const FogPoint, jitter, footprint: f32, dominant: *DominantFogLight, shadowLight: *F32x2)->F32x3
    {
        let texels      = .texels()
        let header      = bufferAt!{LightDataHeader}(.lights)
        let counts      = header[0].clusterCounts
        let places      = header[0].sections
        let sampler     = view.samplers.x
        var result      = splat3(0)
        let directional = .has(FogAuthoredInscattering) ? 0_u32 : counts.w
        for i in directional
        {
            let light   = cast(*const LightRecord, ref texels[places.x + header[0].directional[i].x * 6])
            let toward  = -light.direction
            var visible = 0.0_f32
            if not .has(FogVirtualShadows) or not .pageLight(view, i, point, ref visible)
            {
                if .has(FogLightShadows) and light.shadow != NoShadowView
                {
                    visible = .cascadeLight(light, i, sampler, point)
                }
                else
                {
                    visible = .isSeen(view, point, toward, jitter) ? 1 : 0
                }
            }

            // The sun crosses the medium as far as the volume goes.
            if visible > 0
            {
                let contribution = .scattered(light.scatteredIntensity() * visible, point.place, toward, point.ray, .far)
                dominant.consider(contribution * .albedo, toward, .far)
                result += contribution
            }
        }

        let budget = (.flags >> 8) & 255
        if budget == 0
        {
            return result
        }

        // The cluster of the point.
        let scale = header[0].clusterScale
        let ndc   = point.across * Swag.vecSelect(view.projection.xy < 0, splat2(-1), splat2(1))
        let tile  = cast(U32x2, clamp(Swag.floor((ndc * 0.5 + 0.5) * cast(F32x2, counts.xy)), splat2(0), cast(F32x2, counts.xy) - 1))
        let slice = cast(u32, clamp(Swag.floor(Swag.log(Swag.max(point.depth, 1e-6)) * scale.z + scale.w), 0.0_f32, cast(f32, counts.z) - 1))
        let index = tile.x + tile.y * counts.x + slice * counts.x * counts.y
        let texel = texels[places.z + index / 2]
        let range = (index & 1) == 0 ? texel.xy : texel.zw

        // A cluster lists candidates for a whole tile and slice, including some that do
        // not reach this point. Only a light with a positive contribution consumes a slot.
        let first     = places.w * 4 + range.x
        let end       = first + range.y
        let shadows   = .has(FogLightShadows) and .has(FogLocalShadows)
        var remaining = budget
        for i in first until end
        {
            var sample = .localContribution(point, places.x, i)
            if sample.color.x + sample.color.y + sample.color.z <= 0
            {
                continue
            }

            if remaining == 1 and range.y > budget and i + 1 < end
            {
                sample = .strongestLocal(point, places.x, i + 1, end, sample)
            }

            if shadows
            {
                let light = cast(*const LightRecord, ref texels[places.x + sample.light * 6])
                if light.shadow != NoShadowView
                {
                    let shadow  = .localLight(light, sampler, point.place - light.position.xyz)
                    let visible = shadow < 0 ? 1.0_f32 : shadow
                    if .has(FogShadowRejection) and shadow >= 0
                    {
                        // Near a light or at the edge of a spot, jitter alone can make a cell much brighter.
                        // A gain counts toward shadow recovery only where the cell resolves the light.
                        let interior = smoothstep(0.3, 0.9, light.falloff(sample.toward))
                        let resolved = smoothstep(3, 8, sample.distance / Swag.max(footprint, 1e-5))
                        let split: F32x2 = [1 - visible, visible * interior * resolved]
                        deref shadowLight += Swag.vecReduceMax(sample.color) * split
                    }

                    sample.color *= visible
                }
            }

            dominant.consider(sample.color * .albedo, sample.toward, sample.distance)
            result    += sample.color
            remaining -= 1
            if remaining == 0
            {
                break
            }
        }

        return result
    }

    // Returns the light of the probes that a point scatters, by unit of extinction, then how much they cover it.
    //
    // It is the mean of the two hemispheres above and below, so that walls and roofs shade the medium that they enclose.
    mtd const probeLight(place: F32x3)->F32x4
    {
        let field = ProbeField{volume: .probes, data: bufferAt!{ProbeConstants}(.probes)[0].atlases.w}
        let light = field.volumeRadiance(place)
        return withAlpha(light.xyz * .probeShare, light.w)
    }

    // Returns the light of the surroundings that a point scatters: the one of the probes, then the mean radiance of the sky, which is the
    // first coefficient of its irradiance.
    mtd const ambientLight(probes: F32x4)->F32x3
    {
        let sky = .skyShare > 0 ? fetchTexel(.irradiance, [0, 0]).xyz * (0.282095 * .skyShare) : splat3(0)
        return mix(sky, probes.xyz, probes.w)
    }

    // Returns what the frame before had at the place of a cell, then its weight, zero when it saw nothing there.
    mtd const previousCell(view: *const ScreenView, place: F32x3, old: *F32x4)->f32
    {
        let clip   = view.previousClip(place)
        let bounds = cast #bit (F32x2, view.samplers.zw)
        let depth  = view.previousClipDepth(clip)
        if depth < bounds.x or depth >= bounds.y or Swag.vecAny(Swag.abs(clip.xy) > clip.w)
        {
            return 0
        }

        let image  = Swag.Shader.texture3D(TableSet, TextureTable, .history)
        let last   = Swag.Shader.extent(image, 0) - 1
        let across = clip.xy / clip.w * 0.5 + 0.5
        let along  = Swag.log(Swag.max(depth, bounds.x) / bounds.x) / Swag.log(bounds.y / bounds.x)
        let at     = cast(F32x3, [across.x, across.y, along]) * cast(F32x3, last + 1) - 0.5
        let base   = Swag.floor(at)
        let part   = at - base
        let first  = cast(S32x3, base)
        let low    = clamp(first, cast(S32x3, [0, 0, 0]), last)
        let high   = clamp(first + 1, cast(S32x3, [0, 0, 0]), last)

        // A sampler would mix the negative cells, which nothing lit, with the other ones.
        var sum   = splat4(0)
        var total = 0.0_f32
        for i in 8_s32
        {
            let isRight = (i & 1) != 0
            let isUpper = (i & 2) != 0
            let isFar   = (i & 4) != 0
            let value   = Swag.Shader.fetch(image, [isRight ? high.x : low.x, isUpper ? high.y : low.y, isFar ? high.z : low.z])
            let share   = (isRight ? part.x : 1 - part.x) * (isUpper ? part.y : 1 - part.y) * (isFar ? part.z : 1 - part.z)
            let weight  = value.w >= 0 ? share : 0.0_f32
            sum   += value * weight
            total += weight
        }

        deref old = sum
        return total
    }
}

impl LightRecord
{
    // Returns the intensity that the fog scatters: the light can have a gain for it, in the high half of the word of its kind.
    mtd const scatteredIntensity()->F32x3 => .intensity * (1 + cast #bit (f32, .kind & 0xFFFF0000))

    // Returns the illuminance of a local light at `distance` from its center, toward which `toward` goes.
    //
    // A panel lights as a disk of its area seen from the front, whose solid angle has a limit even in its own cell. Another light has a least
    // distance.
    mtd const fogIlluminance(toward: F32x3, distance: f32)->F32x3
    {
        var window = .window(distance)
        let least  = Swag.max(Swag.max(.axisX.w, .axisY.w), .position.w * 0.01)
        var square = Swag.max(distance * distance, Swag.max(least * least, 1e-6))
        let facing = -Swag.vecDot(.direction, toward)
        if .shape() == .Spot
        {
            let cone = clamp(facing * .cone.x + .cone.y, 0.0_f32, 1.0_f32)
            window *= cone * cone
        }
        else if .isFlat()
        {
            let area = .shape() == .Rect ? 4 * .axisX.w * .axisY.w : Pi * .axisX.w * .axisX.w
            square = Swag.max(distance * distance + area / Pi, 1e-6)
            window *= area * (.isTwoSided() ? Swag.abs(facing) : Swag.max(facing, 0))
        }

        return .scatteredIntensity() * (window / square)
    }
}

// Light of the probes for each block of two by two cells of a group, and depths of its columns with a border of one, in rows of ten.
private groupshared var BlockLight:  [16] F32x4
private groupshared var BlockDepths: [100] f32

// Returns how deep the cells of the columns from `first` to `last` of a group are seen.
private func groupReach(first, last: U32x2)->f32
{
    var reach = 0.0_f32
    for y in first.y until last.y + 3
    {
        for x in first.x until last.x + 3
        {
            reach = Swag.max(reach, BlockDepths[y * 10 + x])
        }
    }

    return reach
}

// Lights the cells of a slice at a point that moves in each of them from frame to frame, and blends them with their history.
//
// `IsDilated` tells that the depths of the columns include those of their neighbors. With `OnlyMarks`, the entry only marks the pages of the
// virtual shadow maps that the cells will read, before the frame gives them their room, and keeps the extinction for the entry that lights
// them.
#[Swag.Shader.Compute(8, 8)]
func lightCells!{IsDilated: bool, OnlyMarks: bool}(push: FogLightPush)
{
    let cell   = Swag.Shader.globalInvocationId()
    let local  = Swag.Shader.localInvocationId().xy
    let lane   = Swag.Shader.localInvocationIndex()
    let view   = screenView(push.view)
    let size   = push.gridSize()
    let count  = push.sliceCount()
    let slices = FogSlices.of(ref view, count, push.far)
    let frame  = cast(u32, view.camera.w)
    let slice  = cast(f32, cell.z)
    let start  = slices.depthOf(slice)
    let origin = Swag.Shader.workgroupId().xy * 8

    // The sequence R2 across the column, and in depth a noise that differs from a cell to the next.
    let across = fraction(cast(F32x2, [0.7548777, 0.5698403]) * cast(f32, frame % 1024) + 0.5)
    let shift  = slice * cast(F32x2, [7.13, 3.71])
    let along  = interleavedGradientNoise(cast(F32x2, cell.xy) + shift, frame)
    #static if not IsDilated
    {
        let last = cast(S32x2, size) - 1
        var i    = lane
        while i < 100
        {
            let at = cast(S32x2, origin) - 1 + cast(S32x2, cast(U32x2, [i % 10, i / 10]))
            BlockDepths[i] = push.reach.fetch(clamp(at, cast(S32x2, [0, 0]), last)).x
            i += 64
        }

        Swag.Shader.workgroupBarrier()
    }

    // The light of the probes changes little from a cell to the next: the first invocations find it together, once for each block. The point
    // moves in the block, and the history averages it.
    let hasProbes = not OnlyMarks and push.probes != 0 and push.probeShare > 0
    #static if not OnlyMarks
    {
        if hasProbes
        {
            if lane < 16
            {
                let corner = cast(U32x2, [lane & 3, lane >> 2]) * 2
                let first  = origin + corner
                var light  = splat4(0)
                if Swag.vecAll(first < size) and cell.z < count
                {
                    var reach: f32
                    #static if IsDilated
                    {
                        let low  = cast(S32x2, first)
                        let high = cast(S32x2, Swag.min(first + 1, size - 1))
                        reach = Swag.max(Swag.max(push.reach.fetch(low).x, push.reach.fetch([high.x, low.y]).x),
                                         Swag.max(push.reach.fetch([low.x, high.y]).x, push.reach.fetch(high).x))
                    }
                    else
                    {
                        reach = groupReach(corner, corner + 1)
                    }

                    if start <= reach
                    {
                        let jitter = interleavedGradientNoise(cast(F32x2, first) + shift, frame)
                        light = push.probeLight(push.pointAt(ref view, cast(F32x2, first) + across * 2, slices.depthOf(slice + jitter)).place)
                    }
                }

                BlockLight[lane] = light
            }

            Swag.Shader.workgroupBarrier()
        }
    }

    if Swag.vecAny(cell.xy >= size) or cell.z >= count
    {
        return
    }

    let at    = cast(S32x3, cell)
    let reach = IsDilated ? push.reach.fetch(at.xy).x : groupReach(local, local)
    if start > reach
    {
        #static if not OnlyMarks
        {
            Swag.Shader.store(Swag.Shader.image3D(TableSet, ImageTable, push.destination, .Rgba16F), at, [0, 0, 0, -1])
        }

        return
    }

    let point        = push.pointAt(ref view, cast(F32x2, cell.xy) + across, slices.depthOf(slice + along))
    let mediumMask   = push.mediumMask(cell)
    var particles: F32x4
    var densityPlace = point.place
    if (mediumMask & 0xFFFF) != 0
    {
        let center    = push.pointAt(ref view, cast(F32x2, cell.xy) + 0.5, slices.depthOf(slice + 0.5))
        let spread    = view.isOrthographic() ? 1.0_f32 : center.depth
        let across    = (2 * spread) / (Swag.abs(view.projection.xy) * cast(F32x2, size))
        let pixel     = Swag.max(across.x, across.y)
        let thickness = slices.depthOf(slice + 1) - start
        densityPlace = center.place
        if push.has(FogParticleTwoSamples)
        {
            let footprint = Swag.max(pixel, thickness * 0.5)
            let first     = push.pointAt(ref view, cast(F32x2, cell.xy) + 0.5, slices.depthOf(slice + 0.25))
            let second    = push.pointAt(ref view, cast(F32x2, cell.xy) + 0.5, slices.depthOf(slice + 0.75))
            particles = (push.particleMedium(mediumMask, first.place, footprint) +
                         push.particleMedium(mediumMask, second.place, footprint)) * 0.5
        }
        else
        {
            particles = push.particleMedium(mediumMask, densityPlace, Swag.max(pixel, thickness))
        }
    }

    var extinction: f32
    #static if OnlyMarks
    {
        extinction = push.extinctionAt(point.place, cell) + particles.w
        if not push.has(FogMediumBins)
        {
            Swag.Shader.store(Swag.Shader.image3D(TableSet, ImageTable, push.history, .R32F), at, splat4(extinction))
        }
    }
    else
    {
        extinction = push.has(FogPagesMarked) and not push.has(FogMediumBins)
                     ? Swag.Shader.fetch(Swag.Shader.texture3D(TableSet, TextureTable, push.volumes), at).x
                     : push.extinctionAt(point.place, cell) + particles.w
    }

    // A cell whose medium is too thin to show, as high over the fog, needs no light.
    let facing    = -Swag.vecDot(point.ray, cast(F32x3, [view.view[0].z, view.view[1].z, view.view[2].z]))
    let isVisible = extinction * (slices.depthOf(slice + 1) - start) > 1e-5 * Swag.max(facing, 1e-3)
    #static if OnlyMarks
    {
        if isVisible and push.has(FogLightData) and push.has(FogVirtualShadows) and push.albedo > 0
        {
            push.markPages(ref view, ref point)
        }
    }
    else
    {
        var light      = splat3(0)
        var dominant   = DominantFogLight{enabled: particles.w > 1e-5 and push.has(FogParticleShadows)}
        var shadowLight: F32x2
        if isVisible and push.has(FogLightData) and push.albedo > 0
        {
            var footprint: f32
            if push.has(FogShadowRejection)
            {
                let far = slices.depthOf(slice + 1)
                let xy  = 2 * view.spread(far) / (Swag.abs(view.projection.xy) * cast(F32x2, size))
                footprint = Swag.vecLength(xy) + (far - start) / Swag.max(facing, 1e-3)
            }
            light = push.sceneLight(ref view, ref point, along, footprint, ref dominant, ref shadowLight) * push.albedo
        }

        if isVisible and push.illuminance.x + push.illuminance.y + push.illuminance.z > 0
        {
            let toward = normalize(push.toward)
            if push.isSeen(ref view, ref point, toward, along)
            {
                let contribution = push.illuminance * push.phase(Swag.vecDot(point.ray, toward))
                dominant.consider(contribution, toward, push.far)
                light += contribution
            }
        }

        if dominant.score > dominant.runnerUp
        {
            // Fade the one-ray shadow as two sources trade places.
            let weight  = smoothstep(0.0_f32, 0.22_f32, 1 - dominant.runnerUp / dominant.score)
            let through = push.particleTransmittance(densityPlace, dominant.toward, dominant.distance)
            light -= dominant.color * ((1 - through) * weight)
        }

        light += push.ambientLight(hasProbes ? BlockLight[(local.y >> 1) * 4 + (local.x >> 1)] : splat4(0))
        var result = Swag.min(withAlpha(light * (extinction / FogScale) + particles.xyz / FogScale, extinction), splat4(FogMost))
        if push.has(FogHistory) and (mediumMask & FogParticleHistory) == 0
        {
            var old: F32x4
            let center = push.pointAt(ref view, cast(F32x2, cell.xy) + 0.5, slices.depthOf(slice + 0.5))
            let weight = push.previousCell(ref view, center.place, ref old)
            if weight > 0
            {
                let historyShare = weight * (1 - Swag.max(push.blend, 1.0_f32 / 32))
                if (mediumMask & FogExtinctionChanged) != 0
                {
                    // In edited cells use today's extinction. RGB stores light times
                    // extinction, so renormalize it to keep the light history.
                    let light = old.w > weight * 1e-5 ? old.xyz * (result.w / old.w) : result.xyz
                    result = withAlpha(mix(result.xyz, Swag.min(light, splat3(FogMost)), historyShare), result.w)
                }
                else
                {
                    let history        = old / weight
                    let lightRejection = push.flags >> FogLightRejectionShift
                    let shadowOnly     = push.has(FogShadowRejection)
                    if lightRejection != 0 and (not shadowOnly or Swag.vecAny(shadowLight > 0))
                    {
                        // Compare illumination at the same extinction so that a density change alone keeps its history.
                        let oldLight   = history.xyz * result.w
                        let newLight   = result.xyz * history.w
                        let signal     = Swag.vecReduceMax(Swag.max(oldLight, newLight))
                        let change     = Swag.vecReduceMax(Swag.abs(oldLight - newLight))
                        let difference = smoothstep(0.4, 0.9, change / Swag.max(signal, 1e-8))
                        let distance   = (slices.depthOf(slice + 1) - start) / Swag.max(facing, 1e-3)
                        let radiance   = change * (distance * FogScale * view.exposure.x) / Swag.max(Swag.max(result.w, history.w), 1e-6)
                        var refresh    = difference * smoothstep(0.0002, 0.0012, radiance)
                        if shadowOnly
                        {
                            // A local shadow can explain a loss only where it blocks light, or a gain only where it lets light through.
                            let darkening = Swag.vecReduceMax(oldLight) > Swag.vecReduceMax(newLight)
                            let support   = (darkening ? shadowLight.x : shadowLight.y) * push.albedo * (result.w / FogScale) * history.w
                            refresh *= smoothstep(0.35, 0.8, support / Swag.max(change, 1e-8))
                        }

                        let faster        = Swag.min(historyShare, weight * (1 - cast(f32, lightRejection) / 255))
                        let radianceShare = mix(historyShare, faster, refresh)
                        result = withAlpha(mix(result.xyz, history.xyz, radianceShare), mix(result.w, history.w, historyShare))
                    }
                    else
                    {
                        result = mix(result, history, historyShare)
                    }
                }
            }
        }

        Swag.Shader.store(Swag.Shader.image3D(TableSet, ImageTable, push.destination, .Rgba16F), at, result)
    }
}
