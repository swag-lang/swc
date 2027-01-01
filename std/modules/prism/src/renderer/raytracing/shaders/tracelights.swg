#global internal
#global namespace Shading

// The lights of the traced scene, and the light that a surface sends back to where a ray comes from.

// A triangle that emits light. Its corners come without the translation of its placement, so that a point subtracts its own
// position before it adds the local detail.
struct TraceEmitter
{
    corner:   F32x4     // Its area in W.
    ab:       F32x4     // Bits of its material in W.
    ac:       F32x4     // Bits of the flags of its material in W, with [[EmitterDeforming]].
    vertices: U32x4     // Then how far their optional attributes are.
    place:    F32x4     // Translation, then its share of the power of the scene.
}

const EmitterDeforming = 0x80000000_u32

// A punctual light.
struct TraceLamp
{
    position:  F32x4     // Its range in W, zero for none.
    direction: F32x4     // Kind and range fade in the low byte of W, then its baked shadow key.
    radiance:  F32x4     // Area of its emitter in W, zero for a point.
    cone:      F32x4     // Scale and offset of a spot or barn doors of a rectangle, what a bounce adds, and one for an emitter with two sides.
    across:    F32x4     // Axis of the width of a rectangle, then half this width.
}

const LampDirectional = 0_u32
const LampSpot        = 2_u32
const LampRect        = 4_u32
const LampKindBits   = 8_u32
const LampSquaredRange = 0x80_u32     // Whether the fade toward the range is squared.
const LampKindMask   = LampSquaredRange - 1
const MinUnboundedLampSet = 64_u32

// A query yields the directional prefix, unbounded lights, remaining finite lights outside
// the hierarchy and its leaves covering the hit. A small exhaustive query uses table order.
struct TraceLampCursor
{
    descriptor: u32
    direct:     u32
    directEnd:  u32
    item:       u32
    itemEnd:    u32
    firstWord:  u32
    node:       u32
    nodes:      u32
    sampleEnd:  u32     // End of the unbounded lights when drawing a subset, otherwise zero.
    width:      u32     // Size of each group of lamps, with one extra in the first groups.
    widerEnd:   u32     // First group that has no extra lamp, as an index in the list.
}

struct TraceLampDraw
{
    index:  u32
    inverseProbability: f32
}

impl TraceLampCursor
{
    // Draws one lamp from each group of unbounded lights. Other candidates are exact.
    mtd draw(position: F32x3, random: *TraceRandom)->TraceLampDraw
    {
        if .direct < .directEnd or .item >= .sampleEnd
        {
            return {.next(position), 1}
        }

        let size = .width + (.item < .widerEnd ? 1_u32 : 0_u32)
        let at   = .item + Swag.min(cast(u32, random.next() * cast(f32, size)), size - 1)
        let lamp = bufferAt!{u32}(.descriptor)[.firstWord + at]
        .item += size
        return {lamp, cast(f32, size)}
    }

    mtd next(position: F32x3)->u32
    {
        if .direct < .directEnd
        {
            let index = .direct
            .direct += 1
            return index
        }

        while .item == .itemEnd
        {
            if .node >= .nodes
            {
                return TraceNone
            }

            let table = bufferAt!{F32x4}(.descriptor)
            let lo    = table[1 + .node * 2]
            let hi    = table[2 + .node * 2]
            let first = cast #bit (u32, lo.w)
            let count = cast #bit (u32, hi.w)
            let inside = Swag.vecAll(position >= lo.xyz) and Swag.vecAll(position <= hi.xyz)
            .node = count == 0 and not inside ? first : .node + 1
            if count != 0 and inside
            {
                .item    = first
                .itemEnd = first + count
            }
        }

        let index = bufferAt!{u32}(.descriptor)[.firstWord + .item]
        .item += 1
        return index
    }
}

impl TraceScene
{
    mtd const lampsAt(unboundedSamples = 0_u32)->TraceLampCursor
    {
        let frame = .frame()
        let descriptor = frame.punctualBounds
        if descriptor == 0
        {
            return {directEnd: frame.counts.y}
        }

        let header  = bufferAt!{U32x4}(descriptor)[0]
        let samples = header.y >= MinUnboundedLampSet and unboundedSamples > 0 and unboundedSamples < header.y
        if header.z == 0 and not samples
        {
            return {directEnd: frame.counts.y}
        }

        var cursor = TraceLampCursor{descriptor: descriptor, directEnd: frame.counts.z, firstWord: header.x, itemEnd: header.w, nodes: header.z}
        if samples
        {
            cursor.sampleEnd = header.y
            cursor.width    = header.y / unboundedSamples
            cursor.widerEnd = (cursor.width + 1) * (header.y % unboundedSamples)
        }

        return cursor
    }
}

// What a light sends to a point.
struct LightSample
{
    direction:      F32x3     // Unit direction to the light.
    distance:       f32       // Without end for a directional light.
    radiance:       F32x3
    bakedShadowKey: u32
}

// Reuses visibility for consecutive contributing lamps casting the same ray from one hit.
// Color, attenuation and the baked shadow key still belong to each lamp.
struct LampVisibility
{
    direction: F32x3
    distance:  f32
    share:     F32x3
}

impl LampVisibility
{
    mtd const matches(direction: F32x3, distance: f32)->bool
        => .distance == distance and Swag.vecAll(cast #bit (U32x3, .direction) == cast #bit (U32x3, direction))
}

private const Endless = 1e30_f32

// A point drawn on a triangle that emits light.
struct EmitterDraw
{
    light:   u32     // `TraceNone` when the scene has no such triangle.
    weights: F32x3
}

// The two lobes of a surface between two directions.
struct SurfaceLobes
{
    cosine:   f32       // Of the light, zero when the surface sends nothing back.
    albedo:   F32x3     // The diffuse part times Pi, without the cosine.
    specular: F32x3     // With the cosine.
}

impl TraceSurface
{
    // Returns the reflectance at normal incidence.
    mtd const f0()->F32x3 => mix(.dielectricF0 * .specular, .baseColor, .metallic)

    mtd const lobes(view, light: F32x3)->SurfaceLobes
    {
        let nl = Swag.vecDot(.normal, light)
        let nv = Swag.vecDot(.normal, view)
        if nl <= 0 or nv <= 0 or Swag.vecDot(.geometric, light) <= 0
        {
            return {}
        }

        // The specular factor scales both ends of the Fresnel curve of a dielectric, which alone has a diffuse lobe.
        let half       = normalize(view + light)
        let alpha      = traceAlpha(.roughness)
        let grazing    = grazingOf(Swag.vecDot(view, half))
        let dielectric = .specular * mix(.dielectricF0, splat3(1), grazing)
        let metal      = mix(.baseColor, splat3(1), grazing)
        let fresnel    = mix(dielectric, metal, .metallic)
        let height     = distributionGgx(alpha, Swag.max(Swag.vecDot(.normal, half), 0)) * visibilitySmith(alpha, nl, nv) * nl
        return {nl, .baseColor * ((1 - dielectric) * (1 - .metallic)), fresnel * height}
    }

    // Returns the share of a light that the surface sends back toward `view`, with its cosine.
    mtd const reflected(view, light: F32x3)->F32x3
    {
        let lobes = .lobes(view, light)
        return lobes.albedo * (lobes.cosine / Pi) + lobes.specular
    }
}

// Returns the edge of the closed form of the irradiance of a polygon, over 2 Pi, between two unit directions.
//
// The arc over its sine is the fit of Heitz et al., "Real-Time Polygonal-Light Shading with Linearly Transformed Cosines" (2016).
private func arcOf(from, end: F32x3)->F32x3
{
    let x = Swag.vecDot(from, end)
    let y = Swag.abs(x)
    let v = (0.8543985 + (0.4965155 + 0.0145206 * y) * y) / (3.4175940 + (4.1616724 + y) * y)
    return Swag.vecCross(from, end) * (x > 0 ? v : 0.5 * (1 / Swag.sqrt(Swag.max(1 - x * x, 1e-7))) - v)
}

// A clipped vertex can be the receiver itself. Its zero direction gives no arc.
private func arcDirection(v: F32x3)->F32x3 => v * (1 / Swag.sqrt(Swag.max(Swag.vecDot(v, v), 1e-20)))

// Returns the irradiance over Pi that a triangle of unit radiance and of area `area` sends to a point of normal `normal`, per unit
// of its area above the horizon of the point. Its corners are relative to that point.
//
// This is the mean over these points of cos cos' / (Pi d^2). A shadow ray to one of them is then the only random part left: Heitz
// et al., "Combining Analytic Direct Illumination and Stochastic Shadows" (2018).
func triangleIrradiance(normal, a, b, c: F32x3, area: f32)->f32
{
    let corners: [3] F32x3 = [a, b, c]
    let heights: F32x3     = [Swag.vecDot(a, normal), Swag.vecDot(b, normal), Swag.vecDot(c, normal)]
    if Swag.max(heights.x, Swag.max(heights.y, heights.z)) <= 0 or area <= 0
    {
        return 0
    }

    var sum:   F32x3
    var enter: F32x3
    var leave: F32x3
    for i in 3_u32
    {
        let j    = i == 2 ? 0_u32 : i + 1
        let from = heights[i]
        let next = heights[j]
        if from <= 0 and next <= 0
        {
            continue
        }

        let crossing = mix(corners[i], corners[j], from / (from - next))
        var first    = corners[i]
        var last     = corners[j]
        if from <= 0
        {
            enter = crossing
            first = crossing
        }

        if next <= 0
        {
            leave = crossing
            last  = crossing
        }

        sum += arcOf(arcDirection(first), arcDirection(last))
    }

    // Close the outline along the horizon, and leave out the corner that it cuts.
    var above = 1.0_f32
    if Swag.min(heights.x, Swag.min(heights.y, heights.z)) <= 0
    {
        sum += arcOf(arcDirection(leave), arcDirection(enter))
        let up      = Swag.max(heights, 0)
        let under   = Swag.max(-heights, 0)
        let count   = (heights.x > 0 ? 1_u32 : 0) + (heights.y > 0 ? 1_u32 : 0) + (heights.z > 0 ? 1_u32 : 0)
        let isAlone = count == 1
        let apex    = isAlone ? up.x + up.y + up.z : under.x + under.y + under.z
        let part    = apex / (apex + (isAlone ? under : up))
        let own     = Swag.vecSelect(heights > 0, splat3(isAlone ? 1 : 0), splat3(isAlone ? 0 : 1)) > 0
        let sides   = Swag.vecSelect(own, splat3(1), part)
        let cut     = sides.x * sides.y * sides.z
        above = isAlone ? cut : 1 - cut
    }

    return Swag.abs(Swag.vecDot(sum, normal)) / Swag.max(area * above, 1e-12)
}

// Returns the length of a ray that stops short of an emitter `distance` away.
//
// The distance of a hit on the emitter rounds with the coordinates of the segment as well as with its length: a ray that stops a
// few units in the last place before it often meets it, and loses its light.
func emitterReach(origin: F32x3, distance: f32)->f32
{
    let span  = Swag.abs(origin)
    let error = Swag.max(distance * 1e-5, Swag.max(span.x, Swag.max(span.y, span.z)) * 9.53674316e-7)
    return Swag.max(distance - error, 0)
}

impl LightSample
{
    // Aims the light from the start of a shadow ray, moved off the surface at `position`, and returns the length of that ray, which
    // stops just short of the light.
    mtd aim(position, origin: F32x3)->f32
    {
        if .distance >= Endless
        {
            return .distance
        }

        let delta    = .direction * .distance - (origin - position)
        let distance = Swag.max(Swag.sqrt(Swag.vecDot(delta, delta)), 1e-6)
        .direction = delta / distance
        return cast #bit (f32, cast #bit (u32, distance) - 16)
    }
}

impl TraceScene
{
    mtd const emitter(index: u32)->*const TraceEmitter => ref bufferAt!{TraceEmitter}(.lights.x)[index]

    // Returns the first corner of an emitter, relative to `receiver`.
    #[Swag.StrictFloat]
    mtd const emitterCorner(index: u32, receiver: F32x3)->F32x3
    {
        let emitter  = .emitter(index)
        let relative = emitter.place.xyz - receiver
        return relative + emitter.corner.xyz
    }

    // Tells whether the emissive pass lights the surfaces of the image, and the probes leave that light out.
    //
    // A hit has no such pass: it draws points of the emitters.
    mtd const hasLitEmitters()->bool
    {
        let counts = .frame().counts
        return counts.x != 0 and (counts.w & FrameEmittersLit) != 0
    }

    // Returns the radiance that an emitter sends from the point of these weights.
    mtd const emitted(light: u32, w: F32x3)->F32x3
    {
        let emitter  = .emitter(light)
        let index    = cast #bit (u32, emitter.ab.w)
        let material = .material(index)
        let emission = material.emission
        let flags    = cast #bit (u32, emission.w)
        let map      = material.textures.w
        var radiance = emission.xyz
        let isCut    = (flags & MaterialAlpha) != 0
        let viewMaps = .viewColorMask(index)
        let hasView  = (viewMaps & (1_u32 << cast(u32, SurfaceMap.Emissive))) != 0
        if map == 0 and not isCut and not hasView
        {
            return radiance
        }

        let vertices = emitter.vertices
        if isCut
        {
            let coverage = .coverage(index, vertices.w, flags, vertices.xyz, w.yz)
            if (flags & MaterialMasked) != 0
            {
                if coverage.x < coverage.y
                {
                    return splat3(0)
                }
            }
            else
            {
                radiance *= clamp(coverage.x, 0.0_f32, 1.0_f32)
            }
        }

        if map != 0 or hasView
        {
            let uv = .firstUv(vertices.x) * w.x + .firstUv(vertices.y) * w.y + .firstUv(vertices.z) * w.z
            let at = TraceCoordinates{vertices: vertices.xyz, extra: vertices.w, weights: w, uv: uv}
            radiance *= .hitColor(index, flags, ref at, .Emissive, MapEmissive, map, material.samplers.w, viewMaps).xyz
        }

        return radiance
    }

    // Draws a point of an emitter by its power, then evenly over its area.
    //
    // `index` of `draws` spreads the draws of a receiver over the table. Together they keep the distribution of the power.
    mtd const drawEmitter(random: *TraceRandom, index, draws: u32)->EmitterDraw
    {
        let count = .frame().counts.x
        let u0    = random.next()
        let u1    = random.next()
        let u2    = random.next()
        let u3    = random.next()
        if count == 0
        {
            return {TraceNone, splat3(0)}
        }

        // Each entry of the table has a threshold, then the bits of the other choice.
        let r     = Swag.sqrt(u2)
        let place = (cast(f32, index) + u0) / cast(f32, draws)
        let slot  = Swag.min(cast(u32, place * cast(f32, count)), count - 1)
        let entry = bufferAt!{F32x4}(.lights.y)[slot]
        return {u1 < entry.x ? slot : cast #bit (u32, entry.y), [1 - r, r * (1 - u3), r * u3]}
    }

    // Tells whether the mean light of an emitter must replace that of its drawn point.
    //
    // The mean asks for an even emission and for the same visible part as the points. Keep the point when the surface clips the
    // emitter, or when the emission and the coverage vary over it.
    mtd const isEmitterNear(emitter: *const TraceEmitter, geometric, a, ab, ac: F32x3)->bool
    {
        let center  = a + (ab + ac) / 3
        let bc      = ab - ac
        let longest = Swag.max(Swag.vecDot(ab, ab), Swag.max(Swag.vecDot(ac, ac), Swag.vecDot(bc, bc)))
        if Swag.vecDot(center, center) >= longest
        {
            return false
        }

        let height = Swag.vecDot(a, geometric)
        if height + Swag.min(0, Swag.min(Swag.vecDot(ab, geometric), Swag.vecDot(ac, geometric))) < 0
        {
            return false
        }

        let flags = cast #bit (u32, emitter.ac.w)
        return (flags & MaterialAlpha) == 0 and .material(cast #bit (u32, emitter.ab.w)).textures.w == 0
    }

    // Returns the light of the surroundings from a direction.
    mtd const surroundings(direction: F32x3)->F32x3
    {
        let frame       = .frame()
        let environment = frame.environment
        let cube        = cast #bit (u32, environment.y)
        if cube == 0 or environment.x == 0
        {
            return splat3(0)
        }

        let d = turn(frame.environmentRotation, direction)
        return sampleCube(cube, cast #bit (u32, environment.z), d).xyz * environment.x
    }

    // Returns what a punctual light sends to a point, after KHR_lights_punctual, or what a bounce of its light takes from it.
    mtd const lamp!{IsBounce: bool}(index: u32, position: F32x3)->LightSample
    {
        let lamp  = ref bufferAt!{TraceLamp}(.lights.z)[index]
        let p0    = lamp.position
        let p1    = lamp.direction
        let p2    = lamp.radiance
        let p3    = lamp.cone
        let flags = cast #bit (u32, p1.w)
        let kind  = flags & LampKindMask
        let key   = flags >> LampKindBits
        let sent  = IsBounce ? p2.xyz * (1 + p3.z) : p2.xyz
        if kind == LampDirectional
        {
            return {-p1.xyz, Endless, sent, key}
        }

        let toLight     = p0.xyz - position
        let distance    = Swag.max(Swag.sqrt(Swag.vecDot(toLight, toLight)), 1e-6)
        let direction   = toLight / distance
        let facing      = -Swag.vecDot(p1.xyz, direction)
        let square      = distance * distance
        var attenuation = 1 / square
        if p2.w > 0
        {
            // Take a disk of the same area for the emitter. Its projected solid angle goes to Pi at the contact, not to infinity.
            let seen = p3.w > 0 ? Swag.abs(facing) : Swag.max(facing, 0)
            attenuation = seen / (square + p2.w / Pi)
            if kind == LampRect and p3.y > 0
            {
                let p4                = lamp.across
                let along             = Swag.vecCross(-p1.xyz, p4.xyz)
                let extent:   F32x2   = [p4.w, p2.w / (4 * p4.w)]
                let receiver: F32x3   = [-Swag.vecDot(toLight, p4.xyz), -Swag.vecDot(toLight, along), seen * distance]
                let range             = barnDoorOpening(receiver, extent, p3.xy)
                attenuation *= (range.z - range.x) * (range.w - range.y) / p2.w
            }
        }

        if p0.w > 0
        {
            let far = square / (p0.w * p0.w)
            let fade = clamp(1 - far * far, 0.0_f32, 1.0_f32)
            attenuation *= (flags & LampSquaredRange) != 0 ? fade * fade : fade
        }

        if kind == LampSpot
        {
            let cone = clamp(facing * p3.x + p3.y, 0.0_f32, 1.0_f32)
            attenuation *= cone * cone
        }

        return {direction, distance, sent * attenuation, key}
    }
}

impl Tracer
{
    // Tells whether a point sees another one, `delta` away from it, even once the start of the ray is off the surface.
    mtd sees(position, geometric, delta: F32x3)->bool
    {
        let origin   = traceOffset(position, geometric, delta)
        let ray      = delta - (origin - position)
        let distance = Swag.sqrt(Swag.vecDot(ray, ray))
        return distance <= 1e-6 or not .isBlocked(origin, ray / distance, emitterReach(origin, distance))
    }

    // Returns the irradiance that the emitters send to a point of a surface, through one shadow ray.
    //
    // Draw points by their power, and keep one in proportion to the light that it would send without a shadow. A draw costs no ray:
    // a hit whose light is averaged with many others needs few, one that the image shows alone needs more, or the strips nearest to
    // it are seldom among them. `receiverArea` is that of the patch that keeps the light, zero for a point.
    mtd emitterIrradiance(position, geometric, normal: F32x3, draws: u32, random: *TraceRandom, receiverArea: f32 = 0)->F32x3
    {
        var chosen: F32x3
        var point:  F32x3
        var target = 0.0_f32
        var sum    = 0.0_f32
        for i in draws
        {
            let draw = .scene.drawEmitter(random, i, draws)
            if draw.light == TraceNone
            {
                return splat3(0)
            }

            let u       = random.next()
            let emitter = .scene.emitter(draw.light)
            let third   = emitter.ac
            let flags   = cast #bit (u32, third.w)
            if (flags & MaterialUnlit) != 0
            {
                continue
            }

            let a        = .scene.emitterCorner(draw.light, position)
            let ab       = emitter.ab.xyz
            let ac       = third.xyz
            let toLight  = a + ab * draw.weights.y + ac * draw.weights.z
            let square   = Swag.max(Swag.vecDot(toLight, toLight), 1e-12)
            let l        = toLight * (1 / Swag.sqrt(square))
            let receiver = Swag.vecDot(normal, l)
            var source   = -Swag.vecDot(normalize(Swag.vecCross(ab, ac)), l)
            if (flags & MaterialDoubleSided) != 0
            {
                source = Swag.abs(source)
            }

            if receiver <= 0 or source <= 0 or Swag.vecDot(geometric, l) <= 0
            {
                continue
            }

            let area     = emitter.corner.w
            var geometry = receiver * source / square
            if .scene.isEmitterNear(emitter, geometric, a, ab, ac)
            {
                geometry = Pi * triangleIrradiance(normal, a, a + ab, a + ac, area)
            }

            // A patch that keeps its light stands for an area, even for an emitter like a point. Reciprocity bounds its mean form
            // factor by the ratio of the areas.
            if receiverArea > 0
            {
                geometry = Swag.min(geometry, Pi / receiverArea)
            }

            let value  = .scene.emitted(draw.light, draw.weights) * (geometry * area / emitter.place.w)
            let weight = Swag.vecDot(value, Luminance)
            if not (weight > 0) or weight > Swag.F32.Max
            {
                continue
            }

            sum += weight
            if u * sum < weight
            {
                chosen = value
                target = weight
                point  = toLight
            }
        }

        if target <= 0 or not .sees(position, geometric, point)
        {
            return splat3(0)
        }

        return chosen * (sum / (target * cast(f32, draws)))
    }
}
