#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

// What the passes of the final gather share: the atlas of its probes, and how much one probe says about the place of another.

// The directional atlas has one column per adaptive probe. Rows hold position and sample count, normal and luminance of the
// probe volume, receiver data, hit distances, then eight sectors of the cosine hemisphere.
const GatherRowSurface  = 1_s32
const GatherRowReceiver = 2_s32
const GatherRowHits     = 3_s32
const GatherRowSectors  = 5_s32
const GatherRows        = 13_s32
const GatherTileProbes  = 4_s32

// Returns the first texel of a probe of a tile.
func atlasCell(tile: S32x2, slot: u32)->S32x2 => [tile.x * GatherTileProbes + cast(s32, slot), tile.y * GatherRows]

// Returns a row of the probe whose first texel is `cell`.
func atlasRow(cell: S32x2, row: s32)->S32x2 => [cell.x, cell.y + row]

// Returns how much a probe says about a receiver, by the distance of each one to the plane of the other.
//
// Use the same receiver test for adaptive placement and reconstruction.
func planeSupport(position, normal, sourcePosition, sourceNormal: F32x3, footprint: f32)->f32
{
    let offset     = position - sourcePosition
    let separation = Swag.max(Swag.abs(Swag.vecDot(normal, offset)), Swag.abs(Swag.vecDot(sourceNormal, offset)))
    return smoothstep(0.75, 0.99, Swag.vecDot(normal, sourceNormal)) * (1 - smoothstep(0.25, 2, separation / footprint))
}

// Returns how alike the hits of two probes are in the direction of a sector.
//
// Adjacent receivers may be on the same plane but see opposite sides of a nearby blocker. Zero distance denotes a ray escaping
// to the sky.
func sectorSupport(direction, delta: F32x3, hit, otherHit: f32)->f32
{
    if hit == 0 and otherHit == 0
    {
        return 1
    }

    // Project the neighbor's hit into this receiver's cone. Bound its distance by the nearer hit so distant light cannot erase
    // contact.
    let reach  = hit == 0 or otherHit == 0 ? Swag.max(hit, otherHit) : Swag.min(hit, otherHit)
    let toHit  = direction * reach + delta
    let cosine = Swag.vecDot(toHit, direction) / Swag.sqrt(Swag.max(Swag.vecDot(toHit, toHit), 1e-12))
    return smoothstep(0.8660254, 1, cosine)
}

// The place of a probe, as the comparisons of two probes read it.
struct GatherPlace
{
    position:  F32x3
    surface:   F32x4     // Normal, then the luminance of the probe volume there.
    footprint: f32
}

// Returns whether the tangent frames of two normals line up, within the cosine `cosine`.
//
// With nearly vertical normals the tangent frame can rotate even when the normals agree. Reject sectors that no longer line up.
func isSameChart(normal, other: F32x3, cosine: f32)->bool
{
    return (Swag.abs(normal.z) < 0.999) == (Swag.abs(other.z) < 0.999) and
           Swag.vecDot(TangentFrame.of(normal).tangent, TangentFrame.of(other).tangent) >= cosine
}

// Returns how much of its neighbors a probe that moves on screen shares.
//
// The relief of a texture turns the normals of two probes of one wall apart: bound the angle under which each sees the other
// above its plane, not their distance to it.
func sharedSupport(place: *const GatherPlace, otherPosition: F32x3, other: F32x4)->f32
{
    if not isSameChart(place.surface.xyz, other.xyz, 0.5)
    {
        return 0
    }

    // Give a coplanar probe two tiles away half weight. At one tile the old twelve-pixel radius all but discarded the diagonal rays.
    const Radius = 32.0_f32
    let delta  = (otherPosition - place.position) / place.footprint
    let reach  = Swag.vecLength(delta)
    let plane  = Swag.max(Swag.abs(Swag.vecDot(delta, place.surface.xyz)), Swag.abs(Swag.vecDot(delta, other.xyz)))
    let change = Swag.abs(place.surface.w - other.w) / Swag.max(place.surface.w + other.w, 1e-4)
    return smoothstep(0.3, 0.7, Swag.vecDot(place.surface.xyz, other.xyz)) *
           (1 - smoothstep(0.35, 0.7, plane / Swag.max(reach, 4))) *
           Swag.exp2(-reach * reach / (Radius * Radius)) *
           (1 - smoothstep(0.3, 0.8, change))
}

// Returns how much a probe says about another one on the same receiver plane and tangent chart.
func probeSupport(place: *const GatherPlace, otherPosition: F32x3, other: F32x4, radius: f32)->f32
{
    if not isSameChart(place.surface.xyz, other.xyz, 0.95)
    {
        return 0
    }

    let delta  = (otherPosition - place.position) / place.footprint
    let plane  = Swag.max(Swag.abs(Swag.vecDot(delta, place.surface.xyz)), Swag.abs(Swag.vecDot(delta, other.xyz)))
    let change = Swag.abs(place.surface.w - other.w) / Swag.max(place.surface.w + other.w, 1e-4)
    return smoothstep(0.95, 0.999, Swag.vecDot(place.surface.xyz, other.xyz)) *
           (1 - smoothstep(0.25, 1, plane)) *
           Swag.exp2(-Swag.vecDot(delta, delta) / (radius * radius)) *
           (1 - smoothstep(0.05, 0.25, change))
}
