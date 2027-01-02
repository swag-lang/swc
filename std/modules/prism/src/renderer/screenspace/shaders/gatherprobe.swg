#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

// What the passes of the final gather share: where the records, the light and the irradiance of its probes are, the directions of their
// texels, and how much one probe says about the place of another.
//
// Each tile of the screen has one probe on a regular grid, which turns with the frame, and up to three more where a surface of the tile
// is out of the planes of the grid. A probe keeps the light of 64 directions of the world: probes of one wall then share their light
// whatever the relief of its texture does to their normals, and each pixel reads it with its own normal.

// The records have one column for each probe: position and validity, normal and luminance of the probe volume, then pixel, size of a
// pixel and depth.
const GatherTileProbes    = 4_s32
const GatherRecordRows    = 3_s32
const GatherRecordSurface = 1_s32
const GatherRecordPixel   = 2_s32

const GatherProbeTexels      = 8_s32     // Directions along each side of the map of a probe.
const GatherIrradianceTexels = 3_s32     // Nine coefficients of spherical harmonics.
const GatherMissDistance     = 60000.0_f32     // Of a ray that reaches the sky. A texel that no ray serves has a negative distance.

// Returns the first texel of the record, of the light or of the irradiance of a probe of a tile.
func recordCell(tile: S32x2, slot: u32)->S32x2 => [tile.x * GatherTileProbes + cast(s32, slot), tile.y * GatherRecordRows]

func radianceCell(tile: S32x2, slot: u32)->S32x2 => (tile * 2 + cast(S32x2, [cast(s32, slot & 1), cast(s32, slot >> 1)])) * GatherProbeTexels

func irradianceCell(tile: S32x2, slot: u32)->S32x2 => [(tile.x * GatherTileProbes + cast(s32, slot)) * GatherIrradianceTexels, tile.y * GatherIrradianceTexels]

// Returns a row of the record whose first texel is `cell`.
func recordRow(cell: S32x2, row: s32)->S32x2 => [cell.x, cell.y + row]

// Returns the direction of a point of a map that gives every direction the same area.
func gatherDirection(uv: F32x2)->F32x3
{
    let f      = uv * 2 - 1
    let a      = Swag.abs(f)
    let height = 1 - a.x - a.y
    let radius = 1 - Swag.abs(height)
    let phi    = radius <= 0 ? 0.0_f32 : ((a.y - a.x) / radius + 1) * (Pi / 4)
    let across = radius * Swag.sqrt(Swag.max(2 - radius * radius, 0))
    let x      = across * Swag.cos(phi)
    let y      = across * Swag.sin(phi)
    let z      = 1 - radius * radius
    return [f.x < 0 ? -x : x, f.y < 0 ? -y : y, height < 0 ? -z : z]
}

// Returns the point of the map whose direction this is, the reverse of [[gatherDirection]].
func gatherMapPoint(direction: F32x3)->F32x2
{
    let a      = Swag.abs(direction)
    let radius = Swag.sqrt(Swag.max(1 - a.z, 0))
    let across = radius * Swag.atan2(a.y, Swag.max(a.x, 1e-12)) * (2 / Pi)
    var place: F32x2 = [radius - across, across]
    if direction.z < 0
    {
        place = [1 - place.y, 1 - place.x]
    }

    return cast(F32x2, [direction.x < 0 ? -place.x : place.x, direction.y < 0 ? -place.y : place.y]) * 0.5 + 0.5
}

// Returns the direction of the center of a texel.
func gatherTexelDirection(texel: S32x2)->F32x3 => gatherDirection((cast(F32x2, texel) + 0.5) / cast(f32, GatherProbeTexels))

const GatherCycle = 8_u32     // Frames after which the grid and the rays take the same places again, fewer than the history holds.

// Returns place `index` of the cycle, as two numbers from 0 to 1.
func gatherCyclePlace(index: u32)->F32x2
{
    let i = index % GatherCycle
    return [cast(f32, i) / cast(f32, GatherCycle), cast(f32, Swag.Shader.reverseBits(i) >> 16) / 65536]
}

// Returns the place of the rays of a probe in their texels.
//
// Each probe goes through the cycle in an order of its own, from a start of its own. Rays that turned along with the grid would bring
// the same directions to a surface in every frame, and their error would never average out.
func gatherRayPlace(probe: U32x2, frame: u32)->F32x2
{
    let hash  = ((probe.x * #wrap 1597334677) ^ (probe.y * #wrap 3812015801)) * #wrap 1597334677
    let mixed = (hash ^ (hash >> 15)) * #wrap 747796405
    let index = (frame * #wrap (((mixed >> 27) & 6) + 1)) ^ (mixed >> 29)
    let start: F32x2 = [cast(f32, (mixed >> 2) & 0xFFF) / 4096, cast(f32, (mixed >> 14) & 0xFFF) / 4096]
    return fraction(gatherCyclePlace(index).yx + start)
}

// The regular grid of the probes of a frame.
struct GatherGrid
{
    spacing: s32       // Pixels between two probes.
    offset:  S32x2     // Pixels that the grid moves by, toward the origin.
}

// A place between four probes of the grid.
struct GatherCorner
{
    tile: S32x2     // Of the first probe.
    f:    F32x2     // Share of the way to the last one.
}

impl GatherGrid
{
    func of(layout, frame: u32)->GatherGrid
    {
        let spacing = cast(s32, layout >> 8)
        return {spacing, cast(S32x2, gatherCyclePlace(frame) * cast(f32, spacing))}
    }

    mtd const origin(tile: S32x2)->S32x2 => tile * .spacing - .offset

    // Returns the pixel of the probe of a tile.
    mtd const pixel(tile, size: S32x2)->S32x2 => Swag.min(Swag.max(.origin(tile) + .spacing / 2, 0), size - 1)

    mtd const corner(pixel: F32x2)->GatherCorner
    {
        let place = Swag.max((pixel + cast(F32x2, .offset) - cast(f32, .spacing / 2)) / cast(f32, .spacing), 0.0_f32)
        let tile  = Swag.floor(place)
        return {cast(S32x2, tile), place - tile}
    }
}

impl GatherCorner
{
    mtd const weight(offset: S32x2)->f32
    {
        let tent = Swag.vecSelect(offset == 1, .f, 1 - .f)
        return tent.x * tent.y
    }
}

// The strength of the distance to the plane of a receiver, then that of a last resort, and the least weight that lights one.
const GatherPlaneStrength    = 10000.0_f32
const GatherFallbackStrength = 1000.0_f32
const GatherLeastWeight      = 0.01_f32

// Returns how much a probe at `other` says about a receiver, by its distance to the plane of the receiver relative to `depth`.
func planeWeight(position, normal, other: F32x3, depth, strength: f32)->f32
{
    let away = Swag.vecDot(other - position, normal) / depth
    return Swag.exp2(-strength * away * away)
}

// Returns the weight of a probe out of the grid, `delta` pixels away.
func extraProbeWeight(delta: F32x2, spacing: f32)->f32
{
    let away = Swag.abs(delta)
    return 1 - clamp(Swag.min(away.x, away.y) / spacing, 0, 1)
}
