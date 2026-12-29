#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

// How large a placed box and the units of its space are, for the levels of detail.

// Returns a bound of how much a transform stretches a vector, from the rows of its linear part.
//
// The largest sum of a row of the Gram matrix bounds the square of the stretch, shear included. It is exact when the axes are
// orthogonal.
func lodStretch(x, y, z: F32x3)->f32
{
    let peak  = Swag.max(Swag.abs(x), Swag.max(Swag.abs(y), Swag.abs(z)))
    let scale = Swag.max(peak.x, Swag.max(peak.y, peak.z))
    if scale == 0
    {
        return 0
    }

    let a  = x / scale
    let b  = y / scale
    let c  = z / scale
    let ab = Swag.abs(Swag.vecDot(a, b))
    let bc = Swag.abs(Swag.vecDot(b, c))
    let ca = Swag.abs(Swag.vecDot(c, a))
    return scale * Swag.sqrt(Swag.max(Swag.vecDot(a, a) + ab + ca, Swag.max(Swag.vecDot(b, b) + ab + bc, Swag.vecDot(c, c) + bc + ca)))
}

// Returns the distance that bounds how much a perspective enlarges what is in a placed box, one for an orthographic projection.
//
// The enlargement is at most the focal length times the range over the square of the depth. Both are bounded over the box, with
// the offsets of a displacement of the depth in `depth.w`.
func lodDistance(offset, extent: F32x3, depth: F32x4)->f32
{
    let forward = depth.xyz
    if Swag.vecDot(forward, forward) == 0
    {
        return 1
    }

    let closest = Swag.vecLength(Swag.max(Swag.abs(offset) - extent, 0))
    let z       = Swag.max(Swag.vecDot(forward, offset) - Swag.vecDot(Swag.abs(forward), extent), closest * depth.w)
    let range   = Swag.vecLength(Swag.abs(offset) + extent)
    return z * Swag.max(depth.w, z / Swag.max(range, 0.0001))
}

// A box by its center and its half extents.
struct LodBox
{
    center, extent: F32x3
}

// Returns the box that holds a box placed by a transform.
//
// Each row only rises or falls with each coordinate. The largest products are added in the order of the raster, with their
// rounding, before the translation.
#[Swag.StrictFloat]
func placeBox(box: LodBox, model: Columns4x4)->LodBox
{
    let lo     = box.center - box.extent
    let hi     = box.center + box.extent
    let x      = model[0].xyz
    let y      = model[1].xyz
    let z      = model[2].xyz
    let low    = Swag.min(x * lo.x, x * hi.x) + Swag.min(y * lo.y, y * hi.y) + Swag.min(z * lo.z, z * hi.z) + model[3].xyz
    let high   = Swag.max(x * lo.x, x * hi.x) + Swag.max(y * lo.y, y * hi.y) + Swag.max(z * lo.z, z * hi.z) + model[3].xyz
    let middle = low * 0.5 + high * 0.5
    return {middle, Swag.max(middle - low, high - middle)}
}
