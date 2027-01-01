#global internal
#global namespace Shading

// The lights of a [[Prism.LightGrid]].
//
// Punctual lights follow the Khronos glTF Sample Viewer (source/shaders/punctual.glsl). The light of a sized one is integrated over its
// shape with linearly transformed cosines.

enum LightShape: u32
{
    Directional
    Point
    Spot
    Tube
    Rect
    Disk
}

// Shadow view of a light without a shadow.
const NoShadowView = 0xFFFFFFFF_u32

// The start of the light data. The lights, the shadow views, the clusters and the list of their lights come after it.
struct LightDataHeader
{
    viewDepth:     F32x4         // Gives the depth of a point in front of the camera.
    clusterScale:  F32x4         // Tiles by pixel, then the scale and the bias of the slice of the logarithm of a depth.
    clusterCounts: U32x4         // Tiles across and down, slices, directional lights.
    sections:      U32x4         // First texel of the lights, of the shadow views, of the clusters and of the lights of the clusters.
    directional:   [4] U32x4     // Light, first shadow view, cascades, virtual shadow record, zero for none.
    splits:        [4] F32x4     // Far depths of the cascades of each directional light.
    cascadeFade:   F32x4         // Start depth of the final fade by directional light, zero for none.
    shadow:        F32x4         // One over the size of the shadow atlas, its size, filter radius and widest soft filter, in texels.
    medium:        F32x4         // Density of the fog at its base height, this height, falloff and reach; a zero density for none.
    textures:      U32x4         // Shadow atlas and table of the cosines, then a sampler that compares and a plain one.
}

#assert(#sizeof(LightDataHeader) == 16 * 16)

// One light.
struct LightRecord
{
    position:  F32x4     // Of its center, then the distance where it ends, zero for none.
    direction: F32x3     // Where the light goes, or what a rectangle or a disk faces.
    kind:      u32       // A [[LightShape]] in the low byte, then a bit for a surface that emits from its two faces.
    intensity: F32x3     // Lux, candela, or nits for a rectangle and a disk.
    shadow:    u32       // First shadow view, or [[NoShadowView]].
    cone:      F32x2     // Scale and offset of the falloff of a spot, or cosine and length of the barn doors of a rectangle.
    shadows:   U32x2     // In X, count in the low byte and the baked light key above it. Y is the cube face mask or the directional light slot.
    axisX:     F32x4     // Axis of a tube or of the width, then its half extent, a radius, or the sine of the angular radius of the sun.
    axisY:     F32x4     // Axis of the height, then its half extent, the radius of a tube, or the cosine of the angular radius of the sun.
}

#assert(#sizeof(LightRecord) == 6 * 16)

// The part of the surface of a sized light that a point sees.
struct LightOpening
{
    center: F32x3     // From the point.
    extent: F32x2     // Half extents along the axes of the light.
    share:  f32       // Of the whole surface.
}

// Returns the part of a rectangle of half extents `extent` that a point sees between the barn doors of the light: its least corner, then
// its greatest one. `receiver` is the point along the axes of the width and of the height, then in front of the rectangle. `doors` holds
// the cosine of their angle and their length. This is the visible rectangle of Unreal.
func barnDoorOpening(receiver: F32x3, extent, doors: F32x2)->F32x4
{
    let depth  = Swag.min(Swag.max(receiver.z, 0), doors.x * doors.y)
    let across = Swag.sqrt(Swag.max(1 - doors.x * doors.x, 0)) * depth / Swag.max(doors.x, 1e-4)
    let corner = extent + across
    let beyond = Swag.max(Swag.abs(receiver.xy) - corner, splat2(0))
    let hidden = beyond * (depth / Swag.max(receiver.z - depth, 1e-5)) - across
    let isHigh: F32x2 = [receiver.x > 0 ? 1 : 0, receiver.y > 0 ? 1 : 0]
    let low    = clamp(-extent + hidden * (1 - isHigh), -extent, extent)
    let high   = clamp(extent - hidden * isHigh, -extent, extent)
    return [low.x, low.y, high.x, high.y]
}

impl LightRecord
{
    // Returns what a point `toLight` away from the light sees of its surface.
    mtd const opening(toLight: F32x3)->LightOpening
    {
        let extent: F32x2 = [.axisX.w, .axisY.w]
        if .shape() != .Rect or .cone.y <= 0
        {
            return {toLight, extent, 1}
        }

        let facing   = -Swag.vecDot(toLight, .direction)
        let receiver: F32x3 = [-Swag.vecDot(toLight, .axisX.xyz), -Swag.vecDot(toLight, .axisY.xyz), .isTwoSided() ? Swag.abs(facing) : facing]
        let range    = barnDoorOpening(receiver, extent, .cone)
        let middle   = 0.5 * (range.xy + range.zw)
        let seen     = 0.5 * (range.zw - range.xy)
        return {toLight + .axisX.xyz * middle.x + .axisY.xyz * middle.y, seen, seen.x * seen.y / (extent.x * extent.y)}
    }

    mtd const shape()->LightShape    => cast #bit (LightShape, .kind & 0xFF)
    mtd const isTwoSided()->bool     => (.kind & 0x100) != 0
    mtd const hasSquaredRange()->bool => (.kind & 0x200) != 0
    mtd const isDirectional()->bool  => .shape() == .Directional
    mtd const isFlat()->bool         => .shape() == .Rect or .shape() == .Disk
    mtd const shadowViewCount()->u32 => .shadows.x & 0xFF
    mtd const bakedShadowKey()->u32  => .shadows.x >> 8

    // Reports whether the light has a size: an angular one for the sun.
    mtd const isSized()->bool => cast(u32, .shape()) >= cast(u32, LightShape.Tube) or .axisX.w > 0

    // Returns the vector from a point to the light, a unit one for a directional light.
    mtd const toward(place: F32x3)->F32x3 => .isDirectional() ? -.direction : .position.xyz - place

    // Returns the smooth window that brings the light to zero at its range: that of KHR_lights_punctual, or its square.
    mtd const window(distance: f32)->f32
    {
        if .position.w <= 0
        {
            return 1
        }

        let ratio  = distance / .position.w
        let square = ratio * ratio
        let fade   = Swag.max(1 - square * square, 0)
        return .hasSquaredRange() ? fade * fade : fade
    }

    // Returns the falloff of a spot toward a point `toLight` away from it, one for another light.
    mtd const falloff(toLight: F32x3)->f32
    {
        // A selection, not a branch: the cone is then read with the rest of the light.
        let cone = clamp(Swag.vecDot(.direction, normalize(-toLight)) * .cone.x + .cone.y, 0.0_f32, 1.0_f32)
        return .shape() == .Spot ? cone * cone : 1.0_f32
    }

    // Returns the illuminance of a punctual light at a point `toLight` away from it, on a surface that faces it.
    mtd const illuminance(toLight: F32x3)->F32x3
    {
        return .isDirectional() ? .intensity : .localIlluminance(toLight)
    }

    // Returns the same for a light that is not directional.
    mtd const localIlluminance(toLight: F32x3)->F32x3
    {
        let square = Swag.vecDot(toLight, toLight)
        return .intensity * (.window(Swag.sqrt(square)) / Swag.max(square, 1e-8) * .falloff(toLight))
    }

    // Returns the luminance of the surface of a sized local light, in nits. A sphere and a tube emit the flux of a point of their
    // intensity, which is four times this intensity over their area.
    mtd const luminance()->F32x3
    {
        if .isFlat()
        {
            return .intensity
        }

        let isTube = .shape() == .Tube
        let radius = isTube ? .axisY.w : .axisX.w
        return .intensity / (Pi * radius * (radius + (isTube ? .axisX.w : 0)))
    }

    // Returns the illuminance that a point at the center of a sized local light would bring from `toLight` away.
    mtd const centerIlluminance(toLight: F32x3)->F32x3
    {
        let square = Swag.max(Swag.vecDot(toLight, toLight), 1e-8)
        if not .isFlat()
        {
            return .intensity / square
        }

        let facing = Swag.vecDot(.direction, -toLight) * (1 / Swag.sqrt(square))
        let area   = .shape() == .Rect ? 4 * .axisX.w * .axisY.w : Pi * .axisX.w * .axisX.w
        return .intensity * (area * (.isTwoSided() ? Swag.abs(facing) : Swag.max(facing, 0)) / square)
    }
}

// The lights that can reach a point: the directional ones, then those of its cluster.
struct LightList
{
    directional:  u32
    first, count: u32     // Words of the light data with the lights of the cluster.
    records:      u32     // First texel of the lights.
    depth:        f32     // Of the point in front of the camera, which chooses the cascades.
}

// The lights of a frame, by the descriptor of their buffer. `onlyPoints` tells that none of them is of another kind.
struct SceneLights
{
    descriptor: u32
    onlyPoints: bool
}

impl SceneLights
{
    mtd const texels()->[*] const U32x4        => bufferAt!{U32x4}(.descriptor)
    mtd const header()->*const LightDataHeader => ref bufferAt!{LightDataHeader}(.descriptor)[0]

    // Returns the lights that can reach a point of the world seen at `pixel`.
    mtd const listAt(place: F32x3, pixel: F32x2)->LightList
    {
        let header = .header()
        let scale  = header.clusterScale
        let counts = header.clusterCounts
        let depth  = Swag.vecDot(withAlpha(place, 1), header.viewDepth)
        let tile   = clamp(Swag.floor(pixel * scale.xy), splat2(0), cast(F32x2, counts.xy) - 1)
        let slice  = clamp(Swag.floor(Swag.log(Swag.max(depth, 1e-6)) * scale.z + scale.w), 0.0_f32, cast(f32, counts.z) - 1)
        let across = cast(U32x2, tile)
        let index  = across.x + across.y * counts.x + cast(u32, slice) * counts.x * counts.y
        let texel  = .texels()[header.sections.z + index / 2]
        let range  = (index & 1) == 0 ? texel.xy : texel.zw
        let places = header.sections
        return {.onlyPoints ? 0_u32 : counts.w, places.w * 4 + range.x, range.y, places.x, depth}
    }

    // Returns a directional light of `list`. They are the same for the whole draw: reading them apart lets a device keep them out of its
    // vectors.
    mtd const directionalLight(list: *const LightList, slot: u32)->LightRecord => deref .recordAt(list, .header().directional[slot].x)

    // Returns a light of the cluster of `list`.
    mtd const localLight(list: *const LightList, position: u32)->LightRecord
    {
        let record = .recordAt(list, bufferAt!{u32}(.descriptor)[list.first + position])
        if .onlyPoints
        {
            return {position: record.position, kind: cast(u32, LightShape.Point), intensity: record.intensity, shadow: record.shadow,
                    shadows: [record.shadows.x, 0]}
        }

        return deref record
    }

    private mtd const recordAt(list: *const LightList, index: u32)->*const LightRecord => cast(*const LightRecord, ref .texels()[list.records + index * 6])

    // Returns the share of a directional light, which comes from the unit direction `toward`, that the fog of the volume lets through to
    // `place`, over the reach of this fog.
    mtd const mediumTransmittance(place, toward: F32x3)->f32
    {
        let medium = .header().medium
        return medium.x <= 0 ? 1.0_f32 : Swag.exp(-heightOpticalDepth(medium.xyz, place.y, toward.y, medium.w))
    }

    // Returns the entry of [[Prism.LtcTable]] for a view of cosine `nv` and a perceptual roughness, between its four nearest texels.
    mtd const cosineEntry(nv, roughness: f32)->F32x4
    {
        let table = .header().textures.y
        let place = cosinePlace(Swag.Shader.extent(textureAt(table), 0), nv, roughness)
        let low   = mix(fetchTexel(table, place.texel), fetchTexel(table, place.texel + cast(S32x2, [1, 0])), place.share.x)
        let high  = mix(fetchTexel(table, place.texel + cast(S32x2, [0, 1])), fetchTexel(table, place.texel + 1), place.share.x)
        return mix(low, high, place.share.y)
    }
}

// Returns where a table of `size` entries holds a view of cosine `nv` and a perceptual roughness: the first of its four nearest texels,
// and the share of the next one on each axis.
func cosinePlace(size: S32x2, nv, roughness: f32)->struct {texel: S32x2, share: F32x2}
{
    let last  = cast(F32x2, size - 1)
    let at    = clamp(cast(F32x2, [roughness, Swag.sqrt(Swag.max(1 - nv, 0))]) * last, splat2(0), last)
    let texel = Swag.min(cast(S32x2, at), size - 2)
    return {texel, at - cast(F32x2, texel)}
}

// Returns the optical depth of a fog whose density is constant below its base height and decays above it, along a ray that leaves
// `height` with a slope. `medium` has the density, the base height and the falloff.
//
// The integral starts from the lower end, so that the exponential never grows, even on a long ray down across the constant layer.
func heightOpticalDepth(medium: F32x3, height, slope, distance: f32)->f32
{
    if medium.z <= 0
    {
        return medium.x * distance
    }

    let low      = height - medium.y + Swag.min(slope, 0) * distance
    let rise     = Swag.abs(slope)
    let below    = low < 0 ? (rise > 0 ? Swag.min(-low / rise, distance) : distance) : 0.0_f32
    let above    = distance - below
    let rate     = medium.z * rise
    let span     = rate * above
    let integral = span < 1e-3 ? above * (1 - 0.5 * span) : (1 - Swag.exp(-span)) / rate
    return medium.x * (below + Swag.exp(-Swag.max(low, 0) * medium.z) * integral)
}

// Returns the point of the disk of the sun nearest to the unit direction `mirrored`, for an angular radius given by its sine and cosine.
func sunDirection(toward, mirrored, normal: F32x3, sine, cosine: f32)->F32x3
{
    let along = Swag.vecDot(toward, mirrored)
    if along >= cosine
    {
        return mirrored
    }

    // From the opposite side every point of the rim is as near. Prefer the lit side.
    var tangent = mirrored - toward * along
    if Swag.vecDot(tangent, tangent) < 1e-12
    {
        tangent = normal - toward * Swag.vecDot(normal, toward)
        if Swag.vecDot(tangent, tangent) < 1e-12
        {
            tangent = Swag.vecCross(toward, Swag.abs(toward.z) < 0.9 ? cast(F32x3, [0, 0, 1]) : cast(F32x3, [0, 1, 0]))
        }
    }

    return normalize(toward * cosine + normalize(tangent) * sine)
}

// A frame where a lobe is a cosine around +Z: its rows turn the directions of the world into it.
struct CosineFrame
{
    x, y, z: F32x3
}

impl CosineFrame
{
    mtd const turned(v: F32x3)->F32x3 => [Swag.vecDot(.x, v), Swag.vecDot(.y, v), Swag.vecDot(.z, v)]

    // Returns the frame of a diffuse lobe.
    func diffuse(normal: F32x3)->CosineFrame
    {
        let axis: F32x3 = Swag.abs(normal.x) < 0.9 ? [1, 0, 0] : [0, 1, 0]
        let x = normalize(axis - normal * Swag.vecDot(axis, normal))
        return {x, Swag.vecCross(normal, x), normal}
    }

    private func viewAxis(normal, view: F32x3)->F32x3
    {
        var axis = view - normal * Swag.vecDot(view, normal)
        if Swag.vecDot(axis, axis) < 1e-10
        {
            axis = Swag.abs(normal.x) < 0.9 ? cast(F32x3, [1, 0, 0]) : cast(F32x3, [0, 1, 0])
        }

        return normalize(axis - normal * Swag.vecDot(axis, normal))
    }

    // Returns the frame of a GGX lobe seen from the unit direction `view`, from its entry of [[Prism.LtcTable]].
    func ggx(entry: F32x4, normal, view: F32x3)->CosineFrame
    {
        let x = viewAxis(normal, view)
        return {x * entry.x + normal * entry.y, Swag.vecCross(normal, x), x * entry.z + normal * entry.w}
    }

    // Stretches the emitter directions around the mirror ray in the plane parallel to the
    // surface. Stretch the tangent axes before forming the cosine rows; the normal is fixed.
    // Fade the stretch at the horizon, where projecting the mirror ray is singular.
    func brushedGgx(entry: F32x4, normal, view, tangent: F32x3, scale: F32x2)->CosineFrame
    {
        let x      = viewAxis(normal, view)
        let y      = Swag.vecCross(normal, x)
        let across = Swag.vecCross(normal, tangent)
        let nv     = Swag.vecDot(normal, view)
        let gain   = (scale - 1) * smoothstep(0.12, 0.30, nv)
        let slope  = normal * (Swag.vecDot(view, x) / Swag.max(nv, 0.12))

        let c = Swag.vecDot(x, tangent)
        let s = Swag.vecDot(x, across)
        let u = (tangent + slope * c) * gain.x
        let v = (across + slope * s) * gain.y
        let brushX = x + u * c + v * s
        let brushY = y - u * s + v * c
        return {brushX * entry.x + normal * entry.y, brushY, brushX * entry.z + normal * entry.w}
    }
}

// Returns the form factor of a cap of the sphere, from the squared sine of its half angle, at a cosine from the normal, cut by the
// horizon (Snyder 1996).
func capFormFactor(squaredSine, cosine: f32)->f32
{
    let sin2 = clamp(squaredSine, 0.0_f32, 1.0_f32)
    let cosW = clamp(cosine, -1.0_f32, 1.0_f32)
    let sine = Swag.sqrt(sin2)

    // Cosines are enough unless the cap straddles the horizon.
    if cosW <= -sine
    {
        return 0
    }

    if cosW >= sine
    {
        return sin2 * cosW
    }

    // The squared cosine of gamma comes first: one less its squared sine would lose the small cap of a distant sun.
    let cos2W = cosW * cosW
    let sin2W = 1 - cos2W
    let cos2G = clamp((sin2 - cos2W) / sin2W, 0.0_f32, sin2)
    let cosG  = Swag.sqrt(cos2G)
    let sinG  = Swag.sqrt((1 - sin2) / sin2W)

    // The circular segment asin(x) - x sqrt(1 - x^2) at the cosine of gamma. Its first term is cubic: the difference of the linear ones
    // can erase a sunrise.
    let segment    = cosG < 0.125 ? cosG * cos2G * (2.0 / 3 + cos2G * (0.2 + cos2G * (3.0 / 28))) : Swag.asin(cosG) - cosG * sinG
    let correction = segment + cos2W * cosG * sinG - Swag.abs(cosW) * sin2 * Swag.asin(Swag.min(cosG / sine, 1))
    return sin2 * Swag.max(cosW, 0) + Swag.max(correction, 0) / Pi
}

// Returns the form factor of a shape cut by the horizon of +Z, as a sphere of the same vector form factor.
private func clippedFormFactor(f: F32x3)->f32
{
    let length = Swag.sqrt(Swag.vecDot(f, f))
    return length > 0 ? capFormFactor(length, f.z / length) : 0
}

// Returns the signed cosine integral along the great arc between two unit directions, before division by 2 Pi.
private func cosineEdge(a, b: F32x3)->f32
{
    let c     = Swag.vecCross(a, b)
    let sine  = Swag.sqrt(Swag.vecDot(c, c))
    let angle = Swag.atan2(sine, Swag.vecDot(a, b))
    return sine > 1e-7 ? c.z * (angle / sine) : c.z
}

// Integrates a convex polygon that crosses the horizon by replacing its hidden chain with a horizon arc.
private func clippedCosineQuad(q0, q1, q2, q3: F32x3)->f32
{
    var previous = q3
    var entering, leaving: F32x3
    var sum: f32
    for corner in [q0, q1, q2, q3]
    {
        let wasVisible = previous.z > 0
        let isVisible  = corner.z > 0
        if wasVisible != isVisible
        {
            let at = mix(previous, corner, previous.z / (previous.z - corner.z))
            let horizon = normalize(cast(F32x3, [at.x, at.y, 0]))
            if wasVisible
            {
                sum += cosineEdge(previous, horizon)
                leaving = horizon
            }
            else
            {
                sum += cosineEdge(horizon, corner)
                entering = horizon
            }
        }
        else if isVisible
        {
            sum += cosineEdge(previous, corner)
        }

        previous = corner
    }

    return sum + cosineEdge(leaving, entering)
}

impl CosineFrame
{
    // Returns the form factor of a parallelogram around `center`, of half axes `a` and `b`, cut by the horizon.
    mtd const parallelogram(center, a, b: F32x3)->f32
    {
        let p0 = .turned(center - a - b)
        let p1 = .turned(center + a - b)
        let p2 = .turned(center + a + b)
        let p3 = .turned(center - a + b)
        if Swag.max(Swag.max(p0.z, p1.z), Swag.max(p2.z, p3.z)) <= 0
        {
            return 0
        }

        let q0 = normalize(p0)
        let q1 = normalize(p1)
        let q2 = normalize(p2)
        let q3 = normalize(p3)
        let sum = Swag.min(Swag.min(p0.z, p1.z), Swag.min(p2.z, p3.z)) >= 0 ?
                  cosineEdge(q0, q1) + cosineEdge(q1, q2) + cosineEdge(q2, q3) + cosineEdge(q3, q0) :
                  clippedCosineQuad(q0, q1, q2, q3)
        return Swag.abs(sum) / (2 * Pi)
    }

    // Returns the form factor of an ellipse around `center`, of conjugate half axes `a` and `b`, cut by the horizon.
    mtd const ellipse(center, a, b: F32x3)->f32
    {
        return clippedFormFactor(ellipseFormFactor(.turned(center), .turned(a), .turned(b)))
    }

    // Returns the form factor of `opening`, what a point sees of the shape of a sized local light: the rectangle, the disk, the outline of the
    // sphere, or a rectangle that faces the point in place of the tube, as wide, and as long with its caps.
    mtd const formFactor(light: *const LightRecord, opening: *const LightOpening)->f32
    {
        let center = opening.center
        let axisX  = light.axisX.xyz
        switch light.shape()
        {
        case .Rect:
            return .parallelogram(center, axisX * opening.extent.x, light.axisY.xyz * opening.extent.y)

        case .Disk:
            return .ellipse(center, axisX * light.axisX.w, light.axisY.xyz * light.axisY.w)

        case .Tube:
            let radius = light.axisY.w
            var across = Swag.vecCross(axisX, center)
            if Swag.vecDot(across, across) < 1e-12
            {
                across = Swag.vecCross(axisX, Swag.abs(axisX.y) < 0.9 ? cast(F32x3, [0, 1, 0]) : cast(F32x3, [1, 0, 0]))
            }

            return .parallelogram(center, axisX * (light.axisX.w + 0.25 * Pi * radius), normalize(across) * radius)

        default:

            // The outline of a sphere is the circle where the cone around it touches it.
            let square = Swag.max(Swag.vecDot(center, center), 1e-8)
            let sine2  = Swag.min(light.axisX.w * light.axisX.w / square, 0.9999)
            let w      = center * (1 / Swag.sqrt(square))
            let t      = normalize(Swag.vecCross(w, Swag.abs(w.y) < 0.9 ? cast(F32x3, [0, 1, 0]) : cast(F32x3, [1, 0, 0])))
            let radius = light.axisX.w * Swag.sqrt(1 - sine2)
            return .ellipse(center * (1 - sine2), t * radius, Swag.vecCross(w, t) * radius)
        }
    }
}

// Returns the vector form factor of the elliptic cone through an ellipse: its axis times the form factor around it, without a horizon.
func ellipseFormFactor(center, a, b: F32x3)->F32x3
{
    var normal = Swag.vecCross(a, b)
    let area   = Swag.sqrt(Swag.vecDot(normal, normal))
    if area < 1e-12
    {
        return splat3(0)
    }

    normal /= area
    var distance = Swag.vecDot(center, normal)
    if distance < 0
    {
        normal   = -normal
        distance = -distance
    }

    // The directions through the ellipse are those where the quadratic form g1 g1' + g2 g2' - n n' is negative.
    let volume   = Swag.vecDot(Swag.vecCross(a, b), normal)
    let dualA    = Swag.vecCross(b, normal) / volume
    let dualB    = Swag.vecCross(normal, a) / volume
    let g1       = dualA * distance - normal * Swag.vecDot(center, dualA)
    let g2       = dualB * distance - normal * Swag.vecDot(center, dualB)
    var diagonal = g1 * g1 + g2 * g2 - normal * normal     // XX, YY, ZZ
    var others   = g1.xxy * g1.yzz + g2.xxy * g2.yzz - normal.xxy * normal.yzz     // XY, XZ, YZ
    let largest  = Swag.max(Swag.abs(diagonal), Swag.abs(others))
    let scale    = Swag.max(Swag.max(largest.x, largest.y), largest.z)
    diagonal /= scale
    others   /= scale

    // The eigenvalues of the symmetric form, from the trigonometric solution of its cubic.
    let mean = (diagonal.x + diagonal.y + diagonal.z) / 3
    let rest = diagonal - mean
    let p    = Swag.sqrt((Swag.vecDot(rest, rest) + 2 * Swag.vecDot(others, others)) / 6)
    if p < 1e-12
    {
        return splat3(0)
    }

    let s           = rest / p
    let o           = others / p
    let determinant = s.x * (s.y * s.z - o.z * o.z) - o.x * (o.x * s.z - o.z * o.y) + o.y * (o.x * o.z - s.y * o.y)
    let phi         = Swag.acos(clamp(determinant * 0.5, -1.0_f32, 1.0_f32)) / 3
    let high        = mean + 2 * p * Swag.cos(phi)
    let low         = mean + 2 * p * Swag.cos(phi + 2 * Pi / 3)
    let middle      = 3 * mean - high - low
    if low >= 0 or middle <= 0
    {
        return splat3(0)
    }

    // The axis is the eigenvector of the negative eigenvalue: the longest cross product of two rows of the shifted form.
    let d         = diagonal - low
    let r0: F32x3 = [d.x, others.x, others.y]
    let r1: F32x3 = [others.x, d.y, others.z]
    let r2: F32x3 = [others.y, others.z, d.z]
    let c01       = Swag.vecCross(r0, r1)
    let c02       = Swag.vecCross(r0, r2)
    let c12       = Swag.vecCross(r1, r2)
    var axis      = Swag.vecDot(c01, c01) > Swag.vecDot(c02, c02) ? c01 : c02
    axis = normalize(Swag.vecDot(c12, c12) > Swag.vecDot(axis, axis) ? c12 : axis)
    let t1   = -low / middle
    let t2   = -low / high
    let size = Swag.sqrt(t1 * t2 / ((1 + t1) * (1 + t2)))
    return axis * (Swag.vecDot(axis, center) < 0 ? -size : size)
}
