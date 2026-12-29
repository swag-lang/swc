#global internal
#global namespace Shading

// Probe volumes: dynamic diffuse global illumination after Majercik et al., "Dynamic Diffuse Global Illumination with
// Ray-Traced Irradiance Fields" (2019) and "Scaling Probe-Based Real-Time Dynamic Global Illumination for Production" (2021).
//
// The placement table holds three texels per probe: the relocation offset and the state; the world grid coordinate the probe
// was last traced at and the number of updates since it became active there; the frame of its last blend, the frames between
// its last two blends, how far its last irradiance update lay beyond its noise, and the number of updates since the last edit
// of the lighting. A probe whose stored coordinate is not its current one gives no light until its first update. The placement
// table is followed by two texels per slot for the RGB radiance moments and the signed change used for adaptive hysteresis.

// One cascade of a volume.
struct ProbeCascade
{
    origin:         S32x4     // World grid coordinate of its first probe, then in the first cascade the frame when its geometry settled.
    spacing:        f32
    inverseSpacing: f32
    scaleKey:       u32
    baseSpacing:    f32     // Spacing that bounds the bias, in the first cascade.
}

// Returns how much of a probe a receiver sees, from the moments of the distances in the direction of the receiver.
//
// The lengths are parts of the spacing: `distance` is that of the probe, and `height` how far it is above the receiver, which it sees
// with the cosine `facing`.
func probeDepthBound(moments: F32x2, distance, facing, height: f32)->f32
{
    // Only a receiver beyond the mean depth needs Chebyshev attenuation. Guard zero variance and zero excess, which occur together at
    // an unoccluded probe.
    let excess = Swag.max(distance - moments.x, 0)

    // Keep the depth spread small at grazing angles: at a beam edge the filter mixes nearby hits with distant sky, which would let
    // light leak. A probe looking nearly straight into the receiving surface can see a perpendicular surface in the same angular
    // footprint. Allow the spread of those distances when the probe is well in front of the receiver.
    let deviation = mix(0.05_f32, 0.20_f32, smoothstep(0.75, 0.95, facing) * smoothstep(0.35, 0.70, height))
    let variance  = clamp(moments.y - moments.x * moments.x, 0.0_f32, deviation * deviation)
    return excess > 0 ? variance / (variance + excess * excess) : 1.0_f32
}

// The constants of a volume, which the renderer fills.
struct ProbeConstants
{
    counts:     U32x4         // Probes along X, Y, Z, then cascades.
    rays:       U32x4         // Rays per probe, fixed rays, ray budget of a frame, frame.
    atlases:    U32x4         // Irradiance atlas, distance atlas, linear clamped sampler, probe data buffer (descriptors).
    atlasScale: F32x4         // One over the irradiance atlas size, one over the distance atlas size.
    params:     F32x4         // Hysteresis per frame, bias over spacing, intensity, bits of the frame of the last lighting edit.
    rotation:   [3] F32x4     // Rows of the rotation of the random rays of this frame.
    cascades:   [4] ProbeCascade
    schedule:   U32x4     // Schedule buffer (descriptor), last occluder edit, direct mesh lighting, sheet cache.
    storage:    U32x4     // Atlas slots along X, Y, Z, then slots per cascade.
    tiles:      U32x4     // Tiles across and down each atlas, then the bits of one over the tiles across.
}

#assert(#sizeof(ProbeConstants) == 19 * 16)

const ProbeIrradianceTexels = 8_u32
const ProbeVisibilityTexels = 16_u32
const ProbeDataTexels       = 3_u32

const ProbeFresh    = 0_u32
const ProbeActive   = 1_u32
const ProbeInactive = 2_u32
const ProbePending  = 3_u32

// Transmitted radiance for thin surfaces with too little space for probes on the far side, in two hash tables after the
// directional cache. The probe rays of a frame add their light to the cells of `SheetAdded`. The schedule of the next frame
// folds each cell into the running mean that `SheetKept` holds for it, and empties the first table. A reader blends both.
//
// Cell of `SheetAdded`: key, rays, frame, then the sum of their light in fixed point.
// Cell of `SheetKept`: key, frame of its last ray, rays behind the mean and rays a frame as floats, then the mean.
const SheetCells  = 4096_u32
const SheetAdded  = 0_u32
const SheetKept   = 1_u32
const SheetFrames = 32.0_f32     // Frames of rays the mean of a cell keeps, at its rate of rays.
const SheetLeast  = 8.0_f32      // Rays the mean keeps whatever its rate.
const SheetIdle   = 128_u32      // Frames without a ray after which another surface may take a cell.

func floatsOf(v: U32x4)->F32x4 => cast #bit (F32x4, v)

// Returns the coordinate of a cell in a grid from its index.
func probeCoordinate(local: u32, counts: U32x3)->U32x3
{
    return [local % counts.x, (local / counts.x) % counts.y, local / (counts.x * counts.y)]
}

// Returns `value` modulo `count`, from zero to `count - 1` whatever its sign.
func probeWrap(value, count: S32x3)->S32x3
{
    // Divide at cell centers. At an exact boundary a rounded reciprocal can otherwise put the last slice outside the grid (e.g. 33
    // / 33). For distant cells the quotient can lose integer precision. Only pay for integer division if the remainder is outside
    // the valid interval.
    let quotient = cast(S32x3, Swag.floor((cast(F32x3, value) + 0.5) / cast(F32x3, count)))
    let wrapped  = value - count * quotient
    if Swag.vecAll(cast #bit (U32x3, wrapped) < cast #bit (U32x3, count))
    {
        return wrapped
    }

    // Reflect negative coordinates about -0.5 before unsigned division. This also handles the most negative integer without
    // negating it.
    let isNegative = value < 0
    let positive   = cast #bit (U32x3, Swag.vecSelect(isNegative, value ^ -1, value))
    let size       = cast #bit (U32x3, count)
    let cell       = cast(S32x3, cast(U32x3, [positive.x % size.x, positive.y % size.y, positive.z % size.z]))
    return Swag.vecSelect(isNegative, count - 1 - cell, cell)
}

// The place of the probes.
//
// A probe is named by the index of its slot: the slots of a cascade follow each other, X fastest, then Y, then Z. The probe at the
// world grid coordinate `g` is in the slot `g` modulo the counts, so a cascade that moves by one probe replaces one plane of them.
// A volume can have more slots than active probes, which then keep their light when they leave the grid. Each atlas has one tile by
// slot, in the order of the slots: one row of tiles by plane of constant Z, or rows as wide as the device takes when that layout is
// too large for it.
impl ProbeConstants
{
    // Returns the world grid coordinate of probe `index`.
    mtd const gridOf(index: u32)->S32x3
    {
        let storage = .storage
        let origin  = .cascades[index / storage.w].origin.xyz
        return origin + probeWrap(cast(S32x3, probeCoordinate(index % storage.w, storage.xyz)) - origin, cast(S32x3, storage.xyz))
    }

    // Returns the probe of `cascade` at world grid coordinate `grid`, which the cascade holds.
    mtd const indexAt(cascade: u32, grid: S32x3)->u32
    {
        let storage = .storage
        let slot    = cast(U32x3, probeWrap(grid, cast(S32x3, storage.xyz)))
        return cascade * storage.w + slot.x + storage.x * (slot.y + storage.y * slot.z)
    }

    // Maps an entry in the active, scrolled grid to the larger atlas ring, and returns its world grid coordinate in `grid`.
    mtd const activeIndex(index: u32, grid: *S32x3)->u32
    {
        let counts  = .counts
        let active  = counts.x * counts.y * counts.z
        let cascade = index / active
        let origin  = .cascades[cascade].origin.xyz
        let place   = origin + probeWrap(cast(S32x3, probeCoordinate(index % active, counts.xyz)) - origin, cast(S32x3, counts.xyz))
        deref grid = place
        return active == .storage.w ? index : .indexAt(cascade, place)
    }

    // Reports whether `cascade` holds the probe at world grid coordinate `grid`.
    mtd const isInCascade(cascade: u32, grid: S32x3)->bool
    {
        let offset = grid - .cascades[cascade].origin.xyz
        return Swag.vecAll(offset >= 0) and Swag.vecAll(offset < cast(S32x3, .counts.xyz))
    }

    // Returns the integer coordinates that a probe stores for `grid`.
    //
    // A change of scale moves even probes whose integer coordinates have not changed. Include the scale in the stored key without
    // growing the atlas.
    mtd const gridKey(cascade: u32, grid: S32x3)->U32x3 => cast #bit (U32x3, grid) ^ .cascades[cascade].scaleKey

    // Returns the column and the row of the tile of probe `index`.
    //
    // The reciprocal is exact at the middle of an index for the million probes that a volume holds at most, and spares each lookup
    // an integer division.
    mtd const tileOf(index: u32)->U32x2
    {
        let row = cast(u32, (cast(f32, index) + 0.5) * cast #bit (f32, .tiles.z))
        return [index - row * .tiles.x, row]
    }

    // Returns the first interior texel of the tile of probe `index` in an atlas of maps `texels` across.
    mtd const tileOrigin(index, texels: u32)->U32x2 => .tileOf(index) * (texels + 2) + 1

    // Returns the direction of a ray of a probe in this frame, from the one that it has in the pattern of all the probes.
    //
    // Rotate a different ray pattern in nearby probes. Otherwise they can all miss the same opening on one frame and see it on the
    // next, making a patch of indirect light pulse.
    mtd const turned(probe: u32, direction: F32x3)->F32x3
    {
        let pattern = ((probe ^ (probe >> 3)) * #wrap 0x9E3779B9) >> 30
        let x       = 1 - 2 * cast(f32, pattern & 1)
        let y       = 1 - 2 * cast(f32, pattern >> 1)
        let d       = direction * cast(F32x3, [x, y, x * y])
        return [Swag.vecDot(.rotation[0].xyz, d), Swag.vecDot(.rotation[1].xyz, d), Swag.vecDot(.rotation[2].xyz, d)]
    }
}

// Returns the octahedral coordinates, from -1 to 1, of a direction of any length.
func probeEncode(direction: F32x3)->F32x2
{
    let p = direction.xy / (Swag.abs(direction.x) + Swag.abs(direction.y) + Swag.abs(direction.z))
    return direction.z < 0 ? (1 - Swag.abs(p.yx)) * Swag.vecSelect(p >= 0, splat2(1), splat2(-1)) : p
}

func probeDecode(p: F32x2)->F32x3
{
    let z    = 1 - Swag.abs(p.x) - Swag.abs(p.y)
    let fold = (1 - Swag.abs(p.yx)) * Swag.vecSelect(p >= 0, splat2(1), splat2(-1))
    let side = z < 0 ? fold : p
    return normalize([side.x, side.y, z])
}

// Returns point `index` of `count` spread over the unit sphere along a spherical Fibonacci spiral.
func probeSphericalFibonacci(index, count: u32)->F32x3
{
    let phi      = 2 * Pi * fraction((cast(f32, index) + 0.5) * 0.6180339887498949)
    let cosTheta = 1 - (2 * cast(f32, index) + 1) / cast(f32, count)
    let sinTheta = Swag.sqrt(clamp(1 - cosTheta * cosTheta, 0.0_f32, 1.0_f32))
    return [Swag.cos(phi) * sinTheta, Swag.sin(phi) * sinTheta, cosTheta]
}

// Cell of eight probes around a surface point, and the place of the point in it.
struct ProbeCell
{
    base:   S32x3
    alpha:  F32x3
    biased: F32x3
}

func probeCorner(corner: u32)->S32x3 => [cast(s32, corner & 1), cast(s32, (corner >> 1) & 1), cast(s32, (corner >> 2) & 1)]

impl ProbeCell
{
    // Returns the trilinear weight of a corner.
    mtd const influence(offset: S32x3)->f32
    {
        let weights = Swag.vecSelect(offset == 1, .alpha, 1 - .alpha)
        return weights.x * weights.y * weights.z
    }
}

// The lobes a surface asks the probes for.
//
// Visibility belongs to the receiving surface. Changing a lobe direction reads a different texel of the same visible probes,
// without moving the receiver across a wall or a grid cell.
struct ProbeRequest
{
    position, normal: F32x3
    diffuse:          F32x3
    specular:         F32x3
    hasDiffuse, hasSpecular, hasLocal: bool     // `hasLocal` separates the local light of the specular lobe from the sky.
    hasDiffuseSky:                    bool     // Keep the sky's share of the diffuse hemisphere for sheen.
}

// What the probes give to a surface.
struct ProbeLight
{
    irradiance:  F32x3
    coverage:    f32     // How much the volumes cover the point. The caller blends the rest from the environment.
    specular:    F32x3
    sky:         F32x4
    displayGain: f32       // Intensity applied to the covered light, separately from geometric sky visibility.
    diffuseSky:  F32x3     // Irradiance from the sky in physical units, before applying display gain.
    diagnostics: F32x4     // Confidence, relative weight, mean depth bound.
}

// First-order spherical representation of incident radiance. Each row stores the mean of L times direction followed by the
// mean of L.
struct ProbeMoments
{
    rows: [3] F32x4
}

// Direction that the incident radiance of a probe favors, how much, and its RGB angular moments.
struct ProbeGuide
{
    direction: F32x3
    contrast:  f32
    moments:   [3] F32x3
}

struct SheetPlace
{
    at:    F32x2
    plane: u32
}

func sheetKey(cell: S32x2, plane: u32)->u32
{
    let mixed = (cast #bit (u32, cell.x) * #wrap 73856093) ^
                (cast #bit (u32, cell.y) * #wrap 19349663) ^
                (plane * #wrap 83492791)
    let h = (mixed ^ (mixed >> 16)) * #wrap 0x7FEB352D
    return Swag.max(1, h ^ (h >> 15))
}

// Returns the rays a frame of a cell that held `samples` rays at `rate` a frame and receives `count`.
func sheetRate(rate, samples, count: f32)->f32 => samples > 0 ? mix(rate, count, 1.0_f32 / 16) : count

// Returns the mean of a cell and the rays behind it, after `count` rays of mean `light` reach a cell whose `mean` stands on
// `samples` rays. A frame with few rays weighs as little as its rays.
func sheetBlend(mean: F32x3, samples, rate: f32, light: F32x3, count: f32)->F32x4
{
    let total   = Swag.min(samples + count, Swag.max(Swag.max(rate * SheetFrames, SheetLeast), count))
    let blended = mix(mean, light, count / total)
    return [blended.x, blended.y, blended.z, total]
}

// Returns the share of a glossy reflection that the probes give instead of the traced rays.
//
// Their lobe is more stable for broad reflections: fade out the per-pixel rays as roughness grows, over a higher range for
// conductors, whose lighting depends on the reflected lobe alone. The directional probe lobe already spans rough dielectric
// reflections. Keep dedicated rays longer for conductors, especially polished metal.
func probeReflectionShare(roughness, metallic: f32)->f32 => smoothstep(0.28, 0.46, roughness - 0.22 * metallic)

// A volume of probes, by the descriptors of its buffers.
struct ProbeField
{
    volume:        u32
    data:          u32
    isTransport:   bool     // Transport remains in physical units: the gain of the display applies once, elsewhere.
    isLinear:      bool     // Interpolates the light itself, not its square root.
    hasDirections: bool     // The schedule holds the directions of the rays.
    isWritten:     bool     // The shader writes the data of the probes too.
}

impl ProbeField
{
    mtd const constants()->*const ProbeConstants       => ref bufferAt!{ProbeConstants}(.volume)[0]
    mtd const cascade(level: u32)->*const ProbeCascade => ref bufferAt!{ProbeConstants}(.volume)[0].cascades[level]
    mtd const texel(index: u32)->U32x4                 => .isWritten ? writableAt!{U32x4}(.data)[index] : bufferAt!{U32x4}(.data)[index]
    mtd const scheduled(index: u32)->U32x4             => bufferAt!{U32x4}(.constants().schedule.x)[index]
    mtd const counts()->U32x4                          => .constants().counts
    mtd const storage()->U32x4                         => .constants().storage
    mtd const lightingEdit()->u32                      => cast #bit (u32, .constants().params.w)

    mtd const sampleAtlas(texture: u32, uv: F32x2)->F32x4 => sampleTexture(texture, .constants().atlases.z, uv)

    // The place of the probes: see [[ProbeConstants]].
    mtd const gridOf(index: u32)->S32x3 => .constants().gridOf(index)
    mtd const indexAt(cascade: u32, grid: S32x3)->u32      => .constants().indexAt(cascade, grid)
    mtd const activeIndex(index: u32, grid: *S32x3)->u32   => .constants().activeIndex(index, grid)
    mtd const isInCascade(cascade: u32, grid: S32x3)->bool => .constants().isInCascade(cascade, grid)
    mtd const gridKey(cascade: u32, grid: S32x3)->U32x3    => .constants().gridKey(cascade, grid)
    mtd const tileOrigin(index, texels: u32)->U32x2        => .constants().tileOrigin(index, texels)

    // Returns the place of the directional cache of a probe.
    //
    // It follows the placement records in the same scrolling rings, and shares their validity keys, relocation, update budget and
    // barriers.
    mtd const momentIndex(index: u32)->u32 => .storage().w * .counts().w * ProbeDataTexels + 2 * index

    mtd const sheetBase(table: u32)->u32 => .momentIndex(.storage().w * .counts().w) + table * SheetCells * 2

    // Projects onto the dominant plane. Distinguish opposite faces and parallel sheets with much finer depth bins than the
    // spacing along the surface.
    mtd const sheetPlace(position, normal, origin: F32x3)->SheetPlace
    {
        let n     = Swag.abs(normal)
        let axis  = n.x > n.y and n.x > n.z ? 0_u32 : n.y > n.z ? 1_u32 : 2_u32
        let side  = axis == 0 ? normal.x : axis == 1 ? normal.y : normal.z
        let pitch = .cascade(0).spacing
        let p     = (position - origin) / pitch
        let id    = cast #bit (U32x3, origin)
        let mixed = (id.x * #wrap 1664525) ^ (id.y * #wrap 1013904223) ^ (id.z * #wrap 2246822519)
        let bin   = cast #bit (u32, cast(s32, Swag.Shader.roundEven(Swag.vecDot(p, normal) * 32)))
        let plane = bin * #wrap 7 + #wrap axis * 2 + #wrap (side < 0 ? 1_u32 : 0_u32)
        let at    = axis == 0 ? p.yz : axis == 1 ? p.xz : p.xy
        return {at * 2, plane ^ cast #bit (u32, pitch) ^ mixed}
    }

    // Returns the mean light of cell `key` and the rays behind it: its running mean with the rays of this frame.
    //
    // `first` is the first frame whose rays still hold.
    mtd const sheetCell(key, frame, first: u32)->F32x4
    {
        let index   = (key % SheetCells) * 2
        var mean: F32x3
        var samples = 0.0_f32
        var rate    = 0.0_f32
        let kept    = .texel(.sheetBase(SheetKept) + index)
        if kept.x == key and kept.y >= first
        {
            mean    = floatsOf(.texel(.sheetBase(SheetKept) + index + 1)).xyz
            samples = cast #bit (f32, kept.z)
            rate    = cast #bit (f32, kept.w)
        }

        let added = .texel(.sheetBase(SheetAdded) + index)
        if added.x != key or added.z != frame or added.y == 0
        {
            return [mean.x, mean.y, mean.z, samples]
        }

        let count = cast(f32, Swag.min(added.y, 4096))
        let light = cast(F32x3, .texel(.sheetBase(SheetAdded) + index + 1).xyz) / (1024 * count)
        return sheetBlend(mean, samples, sheetRate(rate, samples, count), light, count)
    }

    // Returns the light behind a sheet, then how far its cells have rays to tell it.
    mtd const sheetRadiance(position, normal, origin: F32x3)->F32x4
    {
        let schedule = .constants().schedule
        if schedule.w == 0
        {
            return splat4(0)
        }

        let place = .sheetPlace(position, normal, origin)
        let uv    = place.at - 0.5
        let base  = cast(S32x2, Swag.floor(uv))
        let f     = fraction(uv)
        let first = Swag.max(schedule.y, .lightingEdit())
        var sum: F32x4
        for i in 4_s32
        {
            let offset: S32x2 = [i & 1, i >> 1]
            let w    = Swag.vecSelect(offset == 1, f, 1 - f)
            let cell = .sheetCell(sheetKey(base + offset, place.plane), .constants().rays.w, first)

            // Four rays make a cell count in full: the cells then blend by distance alone, and a cell with many rays does not pull its
            // neighbors to its own light.
            let known = Swag.min(cell.w, 4) * w.x * w.y
            sum += cast(F32x4, [cell.x, cell.y, cell.z, 1]) * known
        }

        if sum.w <= 0
        {
            return splat4(0)
        }

        let light = sum.xyz * (Pi * .constants().params.z / sum.w)
        return [light.x, light.y, light.z, clamp(sum.w / 4, 0.0_f32, 1.0_f32)]
    }

    mtd const offset(index: u32)->F32x3 => floatsOf(.texel(index * ProbeDataTexels)).xyz
    mtd const state(index: u32)->u32    => .texel(index * ProbeDataTexels).w

    // Returns the grid coordinate that a probe stores, then its updates.
    mtd const stored(index: u32)->U32x4 => .texel(index * ProbeDataTexels + 1)

    // Returns the frame of the last blend of a probe, the frames between its last two, the bits of its excess, then its updates
    // since the last edit of the lighting.
    mtd const history(index: u32)->U32x4 => .texel(index * ProbeDataTexels + 2)

    mtd const isStoredAt(index: u32, grid: S32x3)->bool => Swag.vecAll(.stored(index).xyz == .gridKey(index / .storage().w, grid))

    // Reports whether probe `index` was updated at its current grid coordinate `grid`.
    mtd const isCurrent(index: u32, grid: S32x3)->bool => .isStoredAt(index, grid) and .state(index) != ProbeFresh

    // Reports whether the fixed rays of a probe still tell its place.
    //
    // Fixed rays are deterministic at the same origin in the same scene. A probe that still needs to move has no placement stamp,
    // even if its most recent classification was inactive.
    mtd const isPlacementCurrent(index: u32, grid: S32x3)->bool
    {
        let state = .state(index)
        let stamp = .history(index).x
        return (state == ProbeActive or state == ProbeInactive) and
               .isStoredAt(index, grid) and
               stamp != 0 and
               stamp >= .constants().schedule.y
    }

    mtd const moments(address: u32)->ProbeMoments
    {
        func pair(a, b: u32)->F32x4
        {
            let low  = Swag.Shader.unpackHalf2x16(a)
            let high = Swag.Shader.unpackHalf2x16(b)
            return [low.x, low.y, high.x, high.y]
        }

        let a = .texel(address)
        let b = .texel(address + 1)
        return {[pair(a.x, a.y), pair(a.z, a.w), pair(b.x, b.y)]}
    }

    // Returns the first angular moment of incident radiance, normalized by its mean luminance.
    //
    // Search outwards from the finest grid. Only use this as a proposal density: a bright source visible from the probe may be
    // hidden from the receiver.
    mtd const guide(position, normal: F32x3)->ProbeGuide
    {
        let params = .constants().params
        for level in .counts().w
        {
            let grid = cast(S32x3, Swag.floor(position * .cascade(level).inverseSpacing + normal * params.y + 0.5))
            if not .isInCascade(level, grid)
            {
                continue
            }

            let index = .indexAt(level, grid)
            if .state(index) != ProbeActive or not .isPlacementCurrent(index, grid)
            {
                continue
            }

            let radiance = .moments(.momentIndex(index))
            let energy   = radiance.rows[0] * Luminance.x + radiance.rows[1] * Luminance.y + radiance.rows[2] * Luminance.z
            let moment   = energy.xyz / Swag.max(energy.w, 1e-8)
            let contrast = Swag.vecLength(moment)
            if contrast > 1e-4 and Swag.vecDot(moment, normal) > 0
            {
                return {moment / contrast, Swag.min(contrast, 1), [radiance.rows[0].xyz * params.z, radiance.rows[1].xyz * params.z, radiance.rows[2].xyz * params.z]}
            }
        }

        return {direction: normal}
    }

    // Returns the world position of probe `index` at grid coordinate `grid`, relocated once it was updated there.
    mtd const position(index: u32, grid: S32x3)->F32x3
    {
        let result = cast(F32x3, grid) * .cascade(index / .storage().w).spacing
        return .isCurrent(index, grid) ? result + .offset(index) : result
    }

    // Returns the first of the directions of the rays in the schedule.
    mtd const directionBase()->u32
    {
        let counts = .counts()
        return ProbeScheduleHeader + (counts.x * counts.y * counts.z * counts.w + 3) / 4
    }

    // Returns a fixed ray, which keeps its direction for classification and relocation.
    mtd const fixedRayDirection(ray: u32)->F32x3
    {
        return .hasDirections ? floatsOf(.scheduled(.directionBase() + ray)).xyz : probeSphericalFibonacci(ray, .constants().rays.y)
    }

    // Returns the direction of a ray, which turns with the frame unless it is a fixed one.
    mtd const rayDirection(probe, ray: u32)->F32x3
    {
        let rays = .constants().rays
        if ray < rays.y
        {
            return .fixedRayDirection(ray)
        }

        let local = .hasDirections ? floatsOf(.scheduled(.directionBase() + ray)).xyz : probeSphericalFibonacci(ray - rays.y, rays.x - rays.y)
        return .constants().turned(probe, local)
    }

    // Returns how far the maps of the local light lie below those of the irradiance. Local light and sky follow irradiance and
    // unbordered direct history.
    mtd const localOffset()->u32 => .constants().tiles.y * (ProbeIrradianceTexels * 2 + 2)

    mtd const skyOffset()->u32 => .constants().tiles.y * (ProbeIrradianceTexels * 3 + 4)

    // Returns the atlas coordinates of `direction` in the map of probe `index`, `texels` across, in an atlas whose size is one
    // over `scale`.
    mtd const atlasCoordinates(index: u32, direction: F32x3, texels: u32, scale: F32x2)->F32x2
    {
        return (cast(F32x2, .tileOrigin(index, texels)) + (probeEncode(direction) * 0.5 + 0.5) * cast(f32, texels)) * scale
    }

    // Returns the cell of a point, sampled on the outward side of the surface at a world-space position independent of the
    // camera.
    mtd const cellOf(cascade: u32, position, normal: F32x3)->ProbeCell
    {
        let spacing = .cascade(cascade).spacing
        let biased  = position + normal * .constants().params.y * Swag.min(spacing, .cascade(0).baseSpacing)
        let cell    = biased / spacing
        let base    = Swag.floor(cell)
        return {cast(S32x3, base), cell - base, biased}
    }

    // Returns how much a probe counts after `updates`.
    //
    // Returning probes already hold their history. Blend genuinely new tiles over several updates where a coarser cascade can
    // supply the missing light.
    mtd const warmup(cascade, updates: u32)->f32
    {
        let counts    = .counts()
        let isHandoff = cascade + 1 < counts.w and .storage().w != counts.x * counts.y * counts.z
        return isHandoff ? smoothstep(0, 6, cast(f32, updates)) : Swag.min(cast(f32, updates) / 2, 1)
    }

    // Returns the light of a cascade at a surface or volume point, and its usable trilinear coverage.
    private mtd const cascadeLight!{ForVolume: bool}(level: u32, request: *const ProbeRequest, diffuseUv, specularUv: F32x2)->ProbeLight
    {
        const MinimumWrapWeight = 0.2_f32
        let atlases   = .constants().atlases
        let scale     = .constants().atlasScale
        let cascade   = .cascade(level)
        let spacing   = cascade.spacing
        let position  = request.position
        let normal    = request.normal
        let cell      = .cellOf(level, position, normal)
        let counts    = cast(S32x3, .counts().xyz)
        let storage   = cast(S32x3, .storage().xyz)
        let origin    = cascade.origin.xyz
        let firstTile = probeWrap(cell.base, storage)
        let columns   = cast(u32, storage.x * storage.y)
        let localUv   = cast(f32, .localOffset())
        let skyUv     = cast(f32, .skyOffset())

        // Square-root interpolation hides the grid in the displayed image. Repeating it at every bounce suppresses isolated bright
        // samples from small mesh lights.
        var result: ProbeLight
        var reflectedPower, diffusePower, diffuseSkyPower: F32x3
        var weightSum       = 0.0_f32
        var visibleCoverage = 0.0_f32
        var eligible        = 0.0_f32
        for corner in 8_u32
        {
            let offset = probeCorner(corner)
            let grid   = cell.base + offset
            let local  = grid - origin
            if Swag.vecAny(local < 0) or Swag.vecAny(local >= counts)
            {
                continue
            }

            let influence = cell.influence(offset)
            if influence <= 0
            {
                continue
            }

            // The neighboring probes are consecutive on each toroidal axis. Wrap the first corner once, then derive atlas and data
            // addresses from the same tile coordinates.
            let next        = firstTile + offset
            let slot        = Swag.vecSelect(next == storage, next ^ next, next)
            let index     = cast(u32, slot.z + cast(s32, level) * storage.z) * columns + cast(u32, slot.x + storage.x * slot.y)
            let tile      = .constants().tileOf(index)
            let update      = .texel(index * ProbeDataTexels + 1)
            let placement   = .texel(index * ProbeDataTexels)
            let state       = Swag.vecAll(update.xyz == .gridKey(level, grid)) ? placement.w : ProbeFresh

            // A cell classified as empty or inside geometry has no missing irradiance to fill. Fresh and pending probes still take their
            // share as their lighting settles.
            if state == ProbeInactive
            {
                continue
            }

            eligible += influence
            if state != ProbeActive or update.w == 0
            {
                continue
            }

            let covered = influence * .warmup(level, update.w)
            result.coverage += covered
            let center      = cast(F32x3, grid) * spacing + floatsOf(placement).xyz
            let toCenter    = center - position
            let alongNormal = Swag.vecDot(toCenter, normal)

            // The plane fade and the clear weight are both zero behind the receiver. Keep coverage but skip the visibility and light taps.
            if not ForVolume and alongNormal <= -0.15 * spacing
            {
                continue
            }

            // Octahedral coordinates are homogeneous: visibility needs the direction ratios, not a second unit-length vector.
            let toProbe    = center - cell.biased
            let distance   = Swag.vecLength(toProbe)
            let ray        = distance > 1e-6 ? -toProbe : (ForVolume ? request.diffuse : -normal)
            let depthPlace = cast(F32x2, tile * (ProbeVisibilityTexels + 2) + 1) + (probeEncode(ray) * 0.5 + 0.5) * cast(f32, ProbeVisibilityTexels)
            let moments    = .sampleAtlas(atlases.y, depthPlace * scale.zw).xy
            let facing     = ForVolume ? 0.0_f32 : alongNormal * (1 / Swag.sqrt(Swag.max(Swag.vecDot(toCenter, toCenter), 1e-12)))
            let wrap       = 0.5 * (facing + 1)

            let bound = probeDepthBound(moments, distance * cascade.inverseSpacing, facing, alongNormal / spacing)

            // The visibility lobe can straddle the roof at a corner. Fade probes behind the receiver plane over half the default bias,
            // keeping their coverage so the environment cannot replace the blocked light.
            // A point in a medium has no receiving plane. Distance visibility still rejects probes behind solid geometry.
            let seen  = ForVolume ? bound * bound * bound :
                        (wrap * wrap + MinimumWrapWeight) * (bound * bound * bound) * smoothstep(-0.15 * spacing, 0, alongNormal)
            let crush = Swag.min(seen * 5, 1)

            // A probe that sees the front of the receiver can reconstruct its light even when most of this cell's other probes are behind
            // a nearby wall. Count its interpolation support so a probe entering at zero weight cannot abruptly change the normalization.
            let facesReceiver = ForVolume ? 1.0_f32 : smoothstep(0.1, 0.45, facing)
            visibleCoverage += covered * (smoothstep(0.65, 0.95, bound) * facesReceiver)
            let weight = seen * (crush * crush) * covered
            let place  = cast(F32x2, tile * (ProbeIrradianceTexels + 2) + 1)
            if request.hasDiffuse and weight != 0
            {
                let light = Swag.max(.sampleAtlas(atlases.x, (place + diffuseUv) * scale.xy).xyz, 0.0_f32)
                result.irradiance += (.isLinear ? light : Swag.sqrt(light)) * weight
                if request.hasDiffuseSky
                {
                    let local = .sampleAtlas(atlases.x, (place + diffuseUv + cast(F32x2, [0, localUv])) * scale.xy).xyz
                    diffusePower    += light * weight
                    diffuseSkyPower += Swag.max(light - local, 0.0_f32) * weight
                }
            }

            result.diagnostics += cast(F32x4, [0, 0, covered * bound, 0])
            if request.hasSpecular and weight != 0
            {
                let pixel = place + specularUv
                if request.hasLocal
                {
                    let local    = Swag.max(.sampleAtlas(atlases.x, (pixel + cast(F32x2, [0, localUv])) * scale.xy).xyz, 0.0_f32)
                    let incoming = .sampleAtlas(atlases.x, (pixel + cast(F32x2, [0, skyUv])) * scale.xy)
                    let sky      = Swag.max(incoming.xyz, 0.0_f32)
                    let combined = local + sky
                    // Filter the total once so switching sources cannot lose energy. Keep their shares in linear light.
                    result.specular += Swag.sqrt(combined) * weight
                    result.sky      += withAlpha(sky, incoming.w) * weight
                    reflectedPower  += combined * weight
                }
                else
                {
                    result.specular += Swag.sqrt(Swag.max(.sampleAtlas(atlases.x, pixel * scale.xy).xyz, 0.0_f32)) * weight
                }
            }

            weightSum += weight
        }

        if result.coverage <= 0
        {
            return {}
        }

        // A normalization by weight alone cancels visibility when every active probe is hidden. Keep an occlusion floor where the
        // volume lacks a clear view of the receiver. Keep the coverage of blocked probes so the environment cannot replace their
        // shadow.
        let coverage   = result.coverage
        let confidence = smoothstep(0.01, 0.15, visibleCoverage / coverage)
        let normalizer = Swag.max(weightSum, MinimumWrapWeight * coverage * mix(1.0_f32, 0.125_f32, confidence))
        let specular   = result.specular / normalizer
        let irradiance = result.irradiance / normalizer
        let reflected  = specular * specular
        let sky        = request.hasLocal ? reflected * (result.sky.xyz / Swag.max(reflectedPower, 1e-20_f32)) : splat3(0)
        // Keep the same squared visibility attenuation when the normalization floor applies.
        let diffuse    = .isLinear ? irradiance * (weightSum / normalizer) : irradiance * irradiance
        let diffuseSky = request.hasDiffuseSky ? diffuse * (diffuseSkyPower / Swag.max(diffusePower, 1e-20_f32)) : splat3(0)
        return {
            irradiance: diffuse,
            diffuseSky: diffuseSky,
            coverage: coverage / Swag.max(eligible, 0.125),
            specular: reflected - sky,
            sky: withAlpha(sky, result.sky.w / normalizer),
            diagnostics: [confidence, weightSum / coverage, result.diagnostics.z / coverage, 0]}
    }

    // Returns how fully `cascade` covers `position`.
    //
    // Fade the fine grid into the next grid over two cells to suppress abrupt changes between their estimates of the same surface.
    // The last grid reaches one cell beyond its outer probes, where the probes it holds can still light a point.
    mtd const cascadeCoverage(level: u32, position: F32x3)->f32
    {
        let counts  = .counts()
        let spacing = .cascade(level).spacing
        let low     = cast(F32x3, .cascade(level).origin.xyz) * spacing
        let high    = low + cast(F32x3, counts.xyz - 1) * spacing
        let inside  = Swag.min(position - low, high - position) / spacing
        let nearest = Swag.min(inside.x, Swag.min(inside.y, inside.z))
        if level + 1 == counts.w
        {
            return clamp(nearest + 1, 0.0_f32, 1.0_f32)
        }

        // Grids need room for the transition on both sides and an interior at full coverage.
        if level == 0 and Swag.vecAll(counts.xyz >= 6)
        {
            return smoothstep(0, 2, nearest)
        }

        return clamp(nearest, 0.0_f32, 1.0_f32)
    }

    // Returns the coverage of [[ProbeField.gather]] at a surface point, from the probe data alone.
    mtd const coverage(position, normal: F32x3)->f32
    {
        let counts    = cast(S32x3, .counts().xyz)
        let storage   = cast(S32x3, .storage().xyz)
        let columns   = cast(u32, storage.x * storage.y)
        var remaining = 1.0_f32
        for level in .counts().w
        {
            if remaining <= 1e-5
            {
                break
            }

            let inside = .cascadeCoverage(level, position)
            if inside <= 0
            {
                continue
            }

            let cell      = .cellOf(level, position, normal)
            let origin    = .cascade(level).origin.xyz
            let firstTile = probeWrap(cell.base, storage)
            var eligible  = 0.0_f32
            var covered   = 0.0_f32
            for corner in 8_u32
            {
                let offset = probeCorner(corner)
                let grid   = cell.base + offset
                let local  = grid - origin
                if Swag.vecAny(local < 0) or Swag.vecAny(local >= counts)
                {
                    continue
                }

                let influence = cell.influence(offset)
                let next      = firstTile + offset
                let slot      = Swag.vecSelect(next == storage, next ^ next, next)
                let index     = cast(u32, slot.z + cast(s32, level) * storage.z) * columns + cast(u32, slot.x + storage.x * slot.y)
                let update    = .texel(index * ProbeDataTexels + 1)
                let state     = Swag.vecAll(update.xyz == .gridKey(level, grid)) ? .state(index) : ProbeFresh
                if state == ProbeInactive
                {
                    continue
                }

                eligible += influence
                if state == ProbeActive and update.w != 0
                {
                    covered += influence * .warmup(level, update.w)
                }
            }

            remaining -= inside * clamp(covered / Swag.max(eligible, 0.125), 0.0_f32, 1.0_f32) * remaining
        }

        return 1 - remaining
    }

    // Returns the light of the cascades at a receiver.
    private mtd const gatherLight!{ForVolume: bool}(request: ProbeRequest)->ProbeLight
    {
        const Texels = cast(f32, ProbeIrradianceTexels)
        let diffuseUv  = (probeEncode(request.diffuse) * 0.5 + 0.5) * Texels
        let specularUv = request.hasSpecular ? (probeEncode(request.specular) * 0.5 + 0.5) * Texels : splat2(0)
        var result: ProbeLight
        var remaining  = 1.0_f32
        for level in .counts().w
        {
            if remaining <= 1e-5
            {
                break
            }

            let coverage = .cascadeCoverage(level, request.position)
            if coverage <= 0
            {
                continue
            }

            let light = .cascadeLight!{ForVolume}(level, ref request, diffuseUv, specularUv)
            let share = coverage * clamp(light.coverage, 0.0_f32, 1.0_f32) * remaining
            result.diagnostics += light.diagnostics * share
            result.irradiance  += light.irradiance * share
            result.specular    += light.specular * share
            result.sky         += light.sky * share
            result.diffuseSky  += light.diffuseSky * share
            remaining          -= share
        }

        let covered = 1 - remaining
        if covered <= 0
        {
            return {coverage: covered}
        }

        result.displayGain = .isTransport ? 1.0_f32 : .constants().params.z
        let intensity      = result.displayGain / covered
        result.coverage    = covered
        result.irradiance  *= intensity
        result.specular    *= intensity
        result.sky         *= cast(F32x4, [intensity, intensity, intensity, 1 / covered])
        result.diagnostics /= covered
        result.diffuseSky  /= covered
        return result
    }

    // Returns the light of the volumes at a surface point.
    mtd const gather(request: ProbeRequest)->ProbeLight => .gatherLight!{false}(request)

    // Returns the mean of the upper and lower hemispheres at a point without a surface, then its probe coverage.
    mtd const volumeRadiance(position: F32x3)->F32x4
    {
        let light = .gatherLight!{true}({position: position, diffuse: [0, 1, 0], specular: [0, -1, 0], hasDiffuse: true, hasSpecular: true})
        return withAlpha((light.irradiance + light.specular) * (0.5 / Pi), light.coverage)
    }

    // Returns the irradiance arriving at a surface point from around `direction`, then how much the volumes cover the point, from
    // zero to one.
    mtd const irradiance(position, normal, direction: F32x3)->F32x4
    {
        let light = .gather({position: position, normal: normal, diffuse: direction, specular: direction, hasDiffuse: true})
        return [light.irradiance.x, light.irradiance.y, light.irradiance.z, light.coverage]
    }

    // Returns an estimate of the radiance arriving at `position` from around `direction`, then its coverage: the irradiance of a
    // surface facing it over pi, for a reflection ray that found nothing on screen and for rough reflections.
    mtd const radiance(position, normal, direction: F32x3)->F32x4
    {
        let light = .gather({position: position, normal: normal, specular: direction, hasSpecular: true, hasLocal: true})
        let sum   = (light.specular + light.sky.xyz) / Pi
        return [sum.x, sum.y, sum.z, light.coverage]
    }
}

// Texels of the schedule before its list of probes: see [[ProbePasses]].
const ProbeScheduleHeader = 6_u32
