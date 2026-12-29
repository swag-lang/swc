#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

// A blended layer without lighting in front of what a glass reflects.
struct TraceFilm
{
    hit:     TraceHit
    opacity: f32
}

// What the rays of a glass that reflects the scene remember, beside its panes.
struct TraceFilms
{
    isReceiver: bool     // The ray of the camera looks for the glass itself, whose image already has the blended layers in front.
    visibility: f32      // What the blended surfaces between a point and a light let through.
    nextPane:   f32      // Distance of the first pane left out.
    first:      TraceFilm
    second:     TraceFilm
    tail:       TraceHit     // A deeper layer, kept or not by a sample of its coverage.
}

// Tells whether a ray keeps the layers of a material as films.
func isFilmMaterial(flags: u32)->bool
{
    return (flags & (MaterialAlpha | MaterialUnlit | MaterialSpecularTransmission)) == (MaterialBlended | MaterialUnlit)
}

// Tells whether a crossing on the edge of a triangle belongs to the other one, so that a shared edge counts once.
//
// Project the edges along the ray, then keep one side of each.
func isEdgeOfOther(direction, e1, e2: F32x3, u, v, det: f32)->bool
{
    if u != 0 and v != 0 and u + v != 1
    {
        return false
    }

    const Up:   F32x3 = [0, 0, 1]
    const Side: F32x3 = [0, 1, 0]
    let right            = Swag.vecCross(direction, Swag.abs(direction.z) < 0.9 * Swag.vecLength(direction) ? Up : Side)
    let up               = Swag.vecCross(right, direction)
    let side             = det < 0 ? -1.0_f32 : 1.0_f32
    let edges: [3] F32x3 = [-e2, e1, e2 - e1]
    let isOn:  [3] bool  = [u == 0, v == 0, u + v == 1]
    var isOwned          = true
    for k in 3
    {
        let edge = edges[k] * side
        let y    = Swag.vecDot(edge, up)
        isOwned = isOwned and (not isOn[k] or y > 0 or y == 0 and Swag.vecDot(edge, right) > 0)
    }

    return not isOwned
}

impl TraceFilms
{
    // Tells whether the ray that looks for a glass goes through a material, as a layer of the image. One with a mask, or that lets
    // light through, can still hide the glass or be it.
    mtd const isLayer(flags: u32)->bool
    {
        return .isReceiver and (flags & (MaterialBlended | MaterialSpecularTransmission)) == MaterialBlended
    }
}

impl TraceScene
{
    // Tells whether a layer comes before another one.
    private mtd const isFilmBefore(hit, other: *const TraceHit)->bool
    {
        if hit.distance != other.distance
        {
            return hit.distance < other.distance
        }

        if not other.isFound()
        {
            return false
        }

        let name = .placementName(hit.instance, false)
        let twin = .placementName(other.instance, false)
        return name < twin or name == twin and other.isAfter(hit.instance, hit.triangle)
    }

    // Puts the nearer of two layers first.
    private mtd const sortFilms(nearest, candidate: *TraceFilm)
    {
        if candidate.hit.isFound() and .isFilmBefore(ref candidate.hit, ref nearest.hit)
        {
            let previous = deref nearest
            deref nearest   = deref candidate
            deref candidate = previous
        }
    }
}

impl Tracer
{
    // Starts to remember the layers of a ray.
    mtd beginFilms(reach: f32)
    {
        .films.tail   = TraceHit.none(reach)
        .films.first  = {.films.tail, 0}
        .films.second = {.films.tail, 0}
    }

    // Remembers a layer, and tells whether the ray goes through it.
    mtd rememberFilm(ray: *const TraceRay, hit: TraceHit, primitive: U32x4, flags: u32)->bool
    {
        let opacity = .scene.coverage(primitive.z, primitive.w, flags, .scene.triangle(hit.triangle).xyz, hit.weights).x
        if opacity >= 1
        {
            return false
        }

        if opacity <= 0 or
           hit.instance == .films.first.hit.instance and
           hit.distance == .films.first.hit.distance or
           hit.instance == .films.second.hit.instance and
           hit.distance == .films.second.hit.distance
        {
            return true
        }

        var candidate = TraceFilm{hit, opacity}
        .scene.sortFilms(ref .films.first, ref candidate)
        .scene.sortFilms(ref .films.second, ref candidate)
        if not candidate.hit.isFound() or not .scene.isFilmBefore(ref candidate.hit, ref .films.tail)
        {
            return true
        }

        // A layer that leaves the first two never comes back. Sample the coverage of these deeper ones, without another ray.
        let info = .scene.instance(candidate.hit.instance).info
        if not .isBlendMissed(ray, info, candidate.opacity, .scene.triangle(candidate.hit.triangle).w)
        {
            .films.tail = candidate.hit
        }

        return true
    }
}
