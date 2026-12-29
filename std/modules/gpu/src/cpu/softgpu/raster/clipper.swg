#global #[Swag.StrictSafety]
#global internal
#global namespace SoftGpu

using Core

// Number of clip planes: `w`, near, far, then the four guard band sides.
const ClipPlaneCount = 7

// Most vertices a triangle has after it is clipped against every plane.
const ClipVertexCapacity = 16

// Distance below which a vertex counts as behind the eye, in units of `w`.
const MinimumW = 1.0 / 1048576.0

// Half extent in pixels of the guard band beyond the viewport: primitives are clipped
// geometrically only where they leave it, so window coordinates stay within 2^15 pixels
// and every edge function fits comfortably in 64 bits.
const GuardBandPixels = 16384.0

// Vertices of one polygon during clipping.
struct ClipPolygon
{
    vertices: [ClipVertexCapacity] VertexOutput
    count:    u32
}

// Clips primitives against the clip space planes and the guard band.
//
// Plane `d >= 0` is inside. The planes are `w >= MinimumW`, the near plane (`z >= -w` or `z >= 0`),
// the far plane (`z <= w`), and the four sides of the guard band, which is wider than the viewport
// unless the viewport is larger than the guard band. Near and far planes are skipped with depth
// clamping. A new vertex is always computed from the inside end of the edge toward the outside
// end, so two primitives sharing an edge cut it at the same point.
struct Clipper
{
    negativeOneToOne: bool
    clampDepth:       bool
    guardX:           f32 = 1
    guardY:           f32 = 1
    varyingCount:     u32
}

impl Clipper
{
    // Returns the signed distance of a clip space position to `plane`; negative is outside.
    mtd const distance(plane: u32, p: Math.Vector4)->f32
    {
        switch plane
        {
        case 0:
            return p.w - MinimumW

        case 1:
            if .clampDepth
            {
                return 1
            }

            return .negativeOneToOne ? p.z + p.w : p.z

        case 2:
            return .clampDepth ? 1 : p.w - p.z

        case 3:
            return Math.mulAdd(.guardX, p.w, p.x)

        case 4:
            return Math.mulAdd(.guardX, p.w, -p.x)

        case 5:
            return Math.mulAdd(.guardY, p.w, p.y)

        default:
            return Math.mulAdd(.guardY, p.w, -p.y)
        }
    }

    // Returns a bit per plane that `p` is outside of.
    mtd const outcode(p: Math.Vector4)->u32
    {
        var code = 0_u32
        for plane in ClipPlaneCount
        {
            // A NaN distance compares false, which counts as outside.
            if not (.distance(cast(u32, plane), p) >= 0)
            {
                code |= 1_u32 << plane
            }
        }

        return code
    }

    // Writes `a + t * (b - a)` (a multiply that rounds before the add) into `result`, for the position, the point size and the varyings.
    mtd const interpolate(a, b: *const VertexOutput, t: f32, result: *VertexOutput)
    {
        result.position.x = Math.mulAdd(t, b.position.x - a.position.x, a.position.x)
        result.position.y = Math.mulAdd(t, b.position.y - a.position.y, a.position.y)
        result.position.z = Math.mulAdd(t, b.position.z - a.position.z, a.position.z)
        result.position.w = Math.mulAdd(t, b.position.w - a.position.w, a.position.w)
        result.pointSize  = Math.mulAdd(t, b.pointSize - a.pointSize, a.pointSize)
        for i in .varyingCount
        {
            result.varyings[i].x = Math.mulAdd(t, b.varyings[i].x - a.varyings[i].x, a.varyings[i].x)
            result.varyings[i].y = Math.mulAdd(t, b.varyings[i].y - a.varyings[i].y, a.varyings[i].y)
            result.varyings[i].z = Math.mulAdd(t, b.varyings[i].z - a.varyings[i].z, a.varyings[i].z)
            result.varyings[i].w = Math.mulAdd(t, b.varyings[i].w - a.varyings[i].w, a.varyings[i].w)
        }
    }

    // Clips `polygon` against every plane of `planes` (a bit mask), leaving the result in `polygon`.
    //
    // `scratch` is working storage of the same capacity.
    mtd const clipPolygon(polygon, scratch: *ClipPolygon, planes: u32)
    {
        for plane in ClipPlaneCount
        {
            if not (planes & (1_u32 << plane)) or polygon.count == 0
            {
                continue
            }

            scratch.count = 0
            let count = polygon.count
            for i in count
            {
                let current = ref polygon.vertices[i]
                let next    = ref polygon.vertices[(i + 1) % count]
                let dc      = .distance(cast(u32, plane), current.position)
                let dn      = .distance(cast(u32, plane), next.position)
                let inC     = dc >= 0
                let inN     = dn >= 0
                if inC
                {
                    scratch.vertices[scratch.count] = current
                    scratch.count += 1
                }

                if inC != inN
                {
                    let t = inC ? dc / (dc - dn) : dn / (dn - dc)
                    if inC
                    {
                        .interpolate(current, next, t, ref scratch.vertices[scratch.count])
                    }
                    else
                    {
                        .interpolate(next, current, t, ref scratch.vertices[scratch.count])
                    }

                    scratch.count += 1
                }
            }

            polygon.vertices = scratch.vertices
            polygon.count    = scratch.count
        }
    }
}
