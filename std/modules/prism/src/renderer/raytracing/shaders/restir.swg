#global internal
#global namespace Shading

// Lights each pixel with the emissive triangles, by the resampling of reservoirs over time and space (ReSTIR DI, Bitterli et al.
// 2020).
//
// The first pass takes the surface of a pixel from the G-buffer, or by a ray of the camera where the G-buffer does not tell it all. It
// draws points of the emitters by their power through a reservoir, whose target is their light without a shadow, and keeps the chosen
// one only when the surface sees it. It then merges the reservoir that the previous frame left there, whose count is at most twelve
// times the draws: a longer reuse repeats the same points, which the filter cannot average. The second pass merges the reservoirs of a
// few neighbors on the same plane, and lights the pixel with the point that it chooses, through a shadow ray. The next frame takes the
// reservoirs of the first pass: those of the second one would carry the bias of the neighbors from frame to frame, and share their
// noise between pixels. The third pass averages the light over the past frames and the pixels around, and writes the radiance that the
// forward pass adds.
//
// A sample is a point of a light and its target is per unit of area, so a reservoir moves between pixels and frames without a
// Jacobian. A merge gives each reservoir a weight by its count, which is biased where the neighbors see other lights. The visibility
// of the chosen points keeps that bias on the edges of soft shadows: the paper calls it a biased reuse.

struct EmissivePush
{
    scene:        TraceScene
    tables:       U32x4     // Surfaces, then those of the previous frame and its reservoirs, or in the second pass the light and the reservoirs.
    params:       U32x4     // Width, height, frame, and the reservoirs that the first pass writes.
    extra:        U32x4     // Past light, the one to write, and the light to filter. In the first pass, the images of the G-buffer and their packed size.
    previousSize: U32x2     // Of the buffers of the previous frame.
    materials:    u32
}

private const OpenReach    = 1e30_f32
private const Draws        = 2_u32
private const HistoryLimit = 12.0_f32
private const Neighbors    = 4_u32

// The filter averages the light over this many frames, and over this many pixels of a disk that shrinks while the frames add up. The
// radii are parts of the height of the image, so that the disk covers the same angle at any resolution, with a least one in pixels.
private const PastFrames   = 32.0_f32
private const FilterTaps   = 12_u32
private const FilterWide   = 1.0_f32 / 60
private const FilterNarrow = 1.0_f32 / 240
private const FilterLeast  = 1.5_f32
private const FilterFrames = 16.0_f32

private const FilterDisk: [FilterTaps] F32x2 = #run goldenDisk!{FilterTaps}()

// How many deviations the past luminance of a pixel can be from the present one around it. This only bounds the luminance: the points
// are drawn by it, so that it varies little, while the color changes with each point, and a light that is seldom drawn would be lost.
private const PastSpread = 1.0_f32

// The normal of a pixel without a surface. [[packDirection]] never returns it.
private const NoSurface = 0x80008000_u32

// A reservoir names its light with 22 bits, and counts its samples with the other ten: enough for the merge of five reservoirs that
// each hold twelve frames of draws.
private const LightBits = 22_u32
private const NoLight   = (1_u32 << LightBits) - 1

// A light, by the word of [[packLight]].
private struct PackedLight
{
    word: u32
}

// The position and the normal of the surface of a pixel: enough to compare it with another one.
private struct Receiver
{
    position: F32x3
    normal:   F32x3
    isFound:  bool
}

private struct Reservoir
{
    light:     u32       // `TraceNone` for none.
    weights:   F32x2     // Of the second and third corners.
    weightSum: f32
    count:     f32
    target:    f32     // Of the chosen point, at the pixel.
    share:     f32     // Weight of the chosen point.
}

// What a point of a light sends to a surface.
private struct PointLight
{
    light:     F32x3     // Per unit of area, without a shadow.
    target:    f32       // Its luminance.
    direction: F32x3
    distance:  f32
}

private func luminance(c: F32x3)->f32 => Swag.vecDot(c, Luminance)

impl Reservoir
{
    // Merges a sample and its weight, and tells whether it is the chosen one.
    mtd add(light: u32, weights: F32x2, weight, count, target: f32, random: *TraceRandom)->bool
    {
        .weightSum += weight
        .count     += count
        if weight > 0 and random.next() * .weightSum < weight
        {
            .light   = light
            .weights = weights
            .target  = target
            return true
        }

        return false
    }

    mtd finish()
    {
        .share = .target > 0 and .count > 0 ? .weightSum / (.count * .target) : 0.0_f32
    }

    mtd const packed()->U32x4
    {
        let light = Swag.min(.light, NoLight)
        return [light | (cast(u32, .count) << LightBits), Swag.Shader.packUnorm2x16(.weights), light == NoLight ? 0_u32 : cast #bit (u32, .share), cast #bit (u32, .target)]
    }

    func unpack(record: U32x4)->Reservoir
    {
        let light = record.x & NoLight
        return {light: light == NoLight ? TraceNone : light, weights: Swag.Shader.unpackUnorm2x16(record.y),
                count: cast(f32, record.x >> LightBits), target: cast #bit (f32, record.w), share: cast #bit (f32, record.z)}
    }
}

impl TraceSurface
{
    // Tells whether another surface is close enough to share its reservoir: on the same plane within 1 % of the distance to the eye,
    // and no farther than 10 % of it. A post and the wall behind it do not see the same lights, and a share between them darkens both.
    private mtd const isLike(other: *const Receiver, eye: F32x3)->bool
    {
        let offset = other.position - .position
        let limit  = 0.01 * Swag.vecLength(.position - eye)
        return Swag.vecDot(.normal, other.normal) > 0.9 and
               Swag.abs(Swag.vecDot(offset, .normal)) < limit and
               Swag.vecDot(offset, offset) < 100 * limit * limit
    }

    // Returns what divides the light of a surface while it is filtered, so that its texture stays sharp.
    private mtd const lightReflectance()->F32x3 => Swag.max(.baseColor * (1 - .metallic) + .f0(), 0.01)
}

impl EmissivePush
{
    // Tells whether this frame draws for a pixel: one in two, in a checkerboard that alternates. The filter fills the others.
    private mtd const isDrawn(pixel: S32x2)->bool => ((cast(u32, pixel.x + pixel.y) + .params.z) & 1) == 0

    private mtd const isInside(pixel: S32x2)->bool => Swag.vecAll(pixel >= 0) and Swag.vecAll(pixel < cast(S32x2, .params.xy))

    private mtd const receiver(table, index: u32)->Receiver
    {
        let r = bufferAt!{U32x4}(table)[index]
        return {cast #bit (F32x3, r.xyz), unpackDirection(r.w), r.w != NoSurface}
    }

    // A neutral F0 fits in a positive half. Its sign bit marks a colored F0, whose square-root codes
    // put more of the precision near the low reflectance of ordinary dielectrics.
    func packedDielectric(value: F32x3)->u32
    {
        let reflectance = clamp(value, splat3(0), splat3(1))
        if Swag.vecAll(reflectance == reflectance.x)
        {
            return Swag.Shader.packHalf2x16([reflectance.x, 0])
        }

        let code = cast(U32x3, Swag.Shader.roundEven(Swag.sqrt(reflectance) * 31))
        return 0x8000 | code.x | (code.y << 5) | (code.z << 10)
    }

    func unpackedDielectric(word: u32)->F32x3
    {
        if (word & 0x8000) == 0
        {
            return splat3(Swag.Shader.unpackHalf2x16(word).x)
        }

        let codes: U32x3 = [word & 31, (word >> 5) & 31, (word >> 10) & 31]
        let root = cast(F32x3, codes) / 31
        return root * root
    }

    // Returns the rest of a surface, whose receiver is known.
    private mtd const surface(receiver: *const Receiver, index: u32)->TraceSurface
    {
        let r    = bufferAt!{U32x4}(.materials)[index]
        let blue = Swag.Shader.unpackHalf2x16(r.z)
        let red  = Swag.Shader.unpackHalf2x16(r.y)
        return {
            position: receiver.position,
            normal: receiver.normal,
            geometric: unpackDirection(r.x),
            isFront: true,
            material: TraceNone,
            baseColor: [red.x, red.y, blue.x],
            metallic: cast(f32, (r.w >> 12) & 1023) / 1023,
            roughness: cast(f32, r.w & 4095) / 4095,
            dielectricF0: unpackedDielectric(r.z >> 16),
            specular: cast(f32, r.w >> 22) / 1023}
    }

    private mtd const store(index: u32, s: *const TraceSurface, isFound: bool)
    {
        let place = cast #bit (U32x3, s.position)
        writableAt!{U32x4}(.tables.x)[index] = [place.x, place.y, place.z, isFound ? packDirection(s.normal) : NoSurface]
        if not isFound
        {
            return
        }

        // Two surfaces with the same reflectance at normal incidence can differ at grazing angles. Keep the specular factor apart in the
        // same 16 bytes, with 12, 10 and 10 bits for the three factors.
        const Steps: F32x3 = [4095, 1023, 1023]
        let factors: F32x3 = [s.roughness, s.metallic, s.specular]
        let lobes = cast(U32x3, Swag.Shader.roundEven(clamp(factors, splat3(0), splat3(1)) * Steps))
        let blue = Swag.Shader.packHalf2x16([s.baseColor.z, 0]) | (packedDielectric(s.dielectricF0) << 16)
        writableAt!{U32x4}(.materials)[index] = [packDirection(s.geometric), Swag.Shader.packHalf2x16(s.baseColor.xy),
                                                 blue, lobes.x | (lobes.y << 12) | (lobes.z << 22)]
    }

    // Returns where a point of the previous image is among its receivers, in pixels.
    //
    // The previous matrix already goes to the raster with the jitter that stored them. Only a point at rest goes back to the same
    // sample, so that a view at rest does not blur with each step of the jitter.
    private mtd const previousPlace(clip: F32x4, pixel: U32x2)->F32x2
    {
        let size     = cast(F32x2, .previousSize)
        let previous = (clip.xy / clip.w * 0.5 + 0.5) * size
        let current  = (cast(F32x2, pixel) + 0.5) * size / cast(F32x2, .params.xy)
        let motion   = previous - .scene.frame().jitterStep - current
        return Swag.vecAll(Swag.abs(motion) < 0.01) ? current : previous
    }

    // Returns what a point of a light sends to a surface that is seen from `view`, with the mean of the diffuse part over a near
    // triangle.
    private mtd const pointLight(s: *const TraceSurface, view: F32x3, light: u32, weights: F32x2)->PointLight
    {
        // A reservoir of a previous frame can name a light that the list no longer holds.
        if light >= .scene.frame().counts.x
        {
            return {}
        }

        let emitter = .scene.emitter(light)
        let ab      = emitter.ab.xyz
        let third   = emitter.ac
        let ac      = third.xyz
        let a       = .scene.emitterCorner(light, s.position)
        let toLight = a + ab * weights.x + ac * weights.y
        var result: PointLight
        result.distance  = Swag.vecLength(toLight)
        result.direction = toLight / Swag.max(result.distance, 1e-8)
        var cosine = -Swag.vecDot(normalize(Swag.vecCross(ab, ac)), result.direction)
        if (cast #bit (u32, third.w) & MaterialDoubleSided) != 0
        {
            cosine = Swag.abs(cosine)
        }

        if cosine <= 0
        {
            return result
        }

        let lobes = s.lobes(view, result.direction)
        if lobes.cosine <= 0
        {
            return result
        }

        let spread   = cosine / Swag.max(result.distance * result.distance, 1e-8)
        let diffuse  = .scene.isEmitterNear(emitter, s.geometric, a, ab, ac) ? triangleIrradiance(s.normal, a, a + ab, a + ac, emitter.corner.w) : lobes.cosine * spread / Pi
        let w: F32x3 = [1 - weights.x - weights.y, weights.x, weights.y]
        result.light  = (lobes.albedo * diffuse + lobes.specular * spread) * .scene.emitted(light, w)
        result.target = luminance(result.light)
        return result
    }

    // Returns the surface that the G-buffer has at a pixel. `isSky` tells that there is none.
    //
    // The rays leave from the surface that the image shows even where they meet a simpler one. A far proxy would otherwise ask for a ray
    // of the camera at every pixel, and the two surfaces would differ while the levels of detail change.
    private mtd const drawnSurface(pixel: U32x2, isSky: *bool, s: *TraceSurface)->bool
    {
        let packed = .extra.w
        if packed == 0
        {
            return false
        }

        let extent: U32x2 = [packed & 0xFFFF, packed >> 16]
        var at = cast(S32x2, pixel)
        if Swag.vecAny(extent != .params.xy)
        {
            at = Swag.min(cast(S32x2, (cast(F32x2, pixel) + 0.5) * cast(F32x2, extent) / cast(F32x2, .params.xy)), cast(S32x2, extent) - 1)
        }

        let depth = fetchTexel(.extra.x, at).x
        deref isSky = depth >= 1
        if depth >= 1
        {
            return false
        }

        // The normal, the roughness and the metallicity on two bits, then the diffuse albedo, whose alpha is zero for a surface that is
        // unlit or that emits. A sheet has one more pair of codes there, by which the gather finds its back lobe.
        let shape       = fetchTexel(.extra.y, at)
        let reflectance = fetchTexel(.extra.z, at)
        if shape.w != 0 or (reflectance.w != 1 and Swag.abs(reflectance.w - 253.0 / 255) > 0.5 / 255)
        {
            return false
        }

        // The stored depth is known to one step. Take the point four steps nearer, so that the shadow rays leave from in front of the
        // surface.
        let bits = depth > 0 ? cast #bit (u32, depth) : 0_u32
        let near = cast #bit (f32, Swag.max(bits, 4) - 4)
        s.position  = .scene.frame().unproject(cast(F32x2, at) + 0.5, cast(F32x2, extent), near * 2 - 1)
        s.normal    = unfoldDirection(shape.xy * 2 - 1)
        s.geometric = s.normal
        s.isFront   = true
        s.material  = TraceNone
        s.baseColor = reflectance.xyz / 0.96     // Its diffuse albedo, under the 4 % that a dielectric reflects.
        s.dielectricF0 = splat3(0.04)
        s.specular  = 1
        s.roughness = shape.z
        return true
    }
}

impl Tracer
{
    private mtd seesLight(s: *const TraceSurface, light: *const PointLight)->bool
    {
        // The receiver of the image can lie just behind its simpler geometry: guard the ray as the indirect light does.
        .guard = [s.geometric.x, s.geometric.y, s.geometric.z, 1]
        let isSeen = .sees(s.position, s.geometric, light.direction * light.distance)
        .guard = splat4(0)
        return isSeen
    }
}

// Draws the lights of the pixels.
#[Swag.Shader.Compute(8, 8)]
func drawEmissive!{Mode: TraceMode}(push: EmissivePush)
{
    // The two parities of the checkerboard are in the two halves of a group: only the first one draws. The random numbers still follow
    // the pixel.
    let lane   = Swag.Shader.localInvocationIndex()
    let row    = (lane >> 2) & 7
    let parity = ((row + push.params.z) & 1) ^ (lane >> 5)
    let pixel  = Swag.Shader.workgroupId().xy * 8 + cast(U32x2, [(lane & 3) * 2 + parity, row])
    if Swag.vecAny(pixel >= push.params.xy)
    {
        return
    }

    let index     = pixel.y * push.params.x + pixel.x
    let scene     = push.scene
    let frame     = scene.frame()
    let size      = cast(F32x2, push.params.xy)
    let center    = cast(F32x2, pixel) + 0.5
    let origin    = frame.unproject(center, size, -1)
    let direction = normalize(frame.unproject(center, size, 1) - origin)
    var random    = TraceRandom.of(pixel, push.params.z, 0)
    var tracer    = Tracer!{Mode}{scene: scene}
    var s: TraceSurface
    var isSky     = false
    var isFound   = push.drawnSurface(pixel, ref isSky, ref s)
    if not isFound and not isSky
    {
        let hit = tracer.closest(origin, direction, OpenReach)
        if hit.isFound()
        {
            s = scene.surface!{.None}(hit, direction)
        }

        isFound = hit.isFound() and not s.isUnlit
    }

    if not isFound
    {
        s.position = splat3(0)
    }

    push.store(index, ref s, isFound)
    var reservoir = Reservoir{light: TraceNone}
    if isFound and frame.counts.x > 0
    {
        let view = -direction
        var chosen: PointLight
        for i in push.isDrawn(cast(S32x2, pixel)) ? Draws : 0_u32
        {
            let draw    = scene.drawEmitter(ref random, i, Draws)
            let emitter = scene.emitter(draw.light)
            let light   = push.pointLight(ref s, view, draw.light, draw.weights.yz)
            let area    = emitter.corner.w
            let odds    = light.target > 0 and area > 0 ? emitter.place.w / area : 0.0_f32
            if reservoir.add(draw.light, draw.weights.yz, odds > 0 ? light.target / odds : 0.0_f32, 1, light.target, ref random)
            {
                chosen = light
            }
        }

        // Do not pass on a point that the pixel does not see.
        reservoir.finish()
        if reservoir.share > 0 and not tracer.seesLight(ref s, ref chosen)
        {
            reservoir.share = 0
        }

        let clip = transform(frame.previousViewProjection, [s.position.x, s.position.y, s.position.z, 1])
        if push.params.z > 0 and clip.w > 0
        {
            let at = cast(S32x2, Swag.floor(push.previousPlace(clip, pixel)))
            if Swag.vecAll(at >= 0) and Swag.vecAll(at < cast(S32x2, push.previousSize))
            {
                let prior    = cast(u32, at.y) * push.previousSize.x + cast(u32, at.x)
                let receiver = push.receiver(push.tables.y, prior)
                if receiver.isFound and s.isLike(ref receiver, frame.cameraPosition.xyz)
                {
                    let old    = Reservoir.unpack(bufferAt!{U32x4}(push.tables.z)[prior])
                    let count  = Swag.min(old.count, HistoryLimit * cast(f32, Draws))
                    var merged = Reservoir{light: TraceNone}
                    discard merged.add(reservoir.light, reservoir.weights, reservoir.target * reservoir.share * reservoir.count, reservoir.count, reservoir.target, ref random)
                    let target = old.share > 0 ? push.pointLight(ref s, view, old.light, old.weights).target : 0.0_f32
                    discard merged.add(old.light, old.weights, target * old.share * count, count, target, ref random)
                    merged.finish()
                    reservoir = merged
                }
            }
        }
    }

    writableAt!{U32x4}(push.params.w)[index] = reservoir.packed()
}

// Lights the pixels of the checkerboard with the points that they and their neighbors chose.
#[Swag.Shader.Compute(8, 8)]
func shadeEmissive!{Mode: TraceMode}(push: EmissivePush)
{
    let id = Swag.Shader.globalInvocationId()
    let pixel: U32x2 = [id.x * 2 + ((id.y + push.params.z) & 1), id.y]
    if Swag.vecAny(pixel >= push.params.xy)
    {
        return
    }

    let index  = pixel.y * push.params.x + pixel.x
    let own    = push.receiver(push.tables.x, index)
    var result = 0_u32
    if own.isFound
    {
        let s         = push.surface(ref own, index)
        let frame     = push.scene.frame()
        let view      = frame.towardCamera(s.position)
        var random    = TraceRandom.of(pixel, push.params.z, 1)
        let kept      = Reservoir.unpack(bufferAt!{U32x4}(push.tables.z)[index])
        var reservoir = Reservoir{light: TraceNone}
        discard reservoir.add(kept.light, kept.weights, kept.target * kept.share * kept.count, kept.count, kept.target, ref random)
        for _ in Neighbors
        {
            let angle  = random.next() * 2 * Pi
            let radius = 2 + random.next() * 14
            let step   = cast(F32x2, [Swag.cos(angle), Swag.sin(angle)]) * radius
            let at     = cast(S32x2, pixel) + cast(S32x2, Swag.Shader.roundEven(step))
            if not push.isInside(at)
            {
                continue
            }

            let other    = cast(u32, at.y) * push.params.x + cast(u32, at.x)
            let receiver = push.receiver(push.tables.x, other)
            if not receiver.isFound or not s.isLike(ref receiver, frame.cameraPosition.xyz)
            {
                continue
            }

            let near   = Reservoir.unpack(bufferAt!{U32x4}(push.tables.z)[other])
            let target = near.share > 0 ? push.pointLight(ref s, view, near.light, near.weights).target : 0.0_f32
            discard reservoir.add(near.light, near.weights, target * near.share * near.count, near.count, target, ref random)
        }

        reservoir.finish()
        var light: F32x3
        if reservoir.share > 0
        {
            let point  = push.pointLight(ref s, view, reservoir.light, reservoir.weights)
            var tracer = Tracer!{Mode}{scene: push.scene}
            if tracer.seesLight(ref s, ref point)
            {
                // Neither a number that is not one nor an infinite one passes this comparison.
                let sent = point.light * reservoir.share
                light = Swag.vecReduceAdd(Swag.abs(sent)) <= 1e30 ? sent : splat3(0)
            }
        }

        result = packLight(light / s.lightReflectance(), 0.5)
    }

    writableAt!{PackedLight}(push.tables.y)[index].word = result
}

// The light of a pixel over the past frames: its mean and how many they are.
private struct PastLight
{
    light:  F32x3
    frames: f32
}

impl EmissivePush
{
    // Returns the light of the past frames at a surface, from the four pixels around its place there that are on its plane.
    private mtd const pastLight(s: *const TraceSurface, pixel: U32x2, limit: f32)->PastLight
    {
        let clip = transform(.scene.frame().previousViewProjection, [s.position.x, s.position.y, s.position.z, 1])
        if .params.z == 0 or clip.w <= 0
        {
            return {}
        }

        let place  = .previousPlace(clip, pixel) - 0.5
        let corner = Swag.floor(place)
        let part   = place - corner
        var result: PastLight
        var found  = 0.0_f32
        for i in 4_s32
        {
            let side: S32x2 = [i & 1, i >> 1]
            let at          = cast(S32x2, corner) + side
            let near        = Swag.vecSelect(side == 1, part, 1 - part)
            let weight      = near.x * near.y
            if weight < 0.001 or Swag.vecAny(at < 0) or Swag.vecAny(at >= cast(S32x2, .previousSize))
            {
                continue
            }

            let prior    = cast(u32, at.y) * .previousSize.x + cast(u32, at.x)
            let receiver = .receiver(.tables.y, prior)
            if not receiver.isFound or
               Swag.vecDot(s.normal, receiver.normal) < 0.9 or
               Swag.abs(Swag.vecDot(receiver.position - s.position, s.normal)) > limit
            {
                continue
            }

            let texel = bufferAt!{U32x2}(.extra.x)[prior]
            let last  = Swag.Shader.unpackHalf2x16(texel.y)
            if last.y <= 0
            {
                continue
            }

            let red = Swag.Shader.unpackHalf2x16(texel.x)
            result.light  += cast(F32x3, [red.x, red.y, last.x]) * weight
            result.frames += last.y * weight
            found         += weight
        }

        // Only the light is a mean. A pixel that is missing has the age zero.
        if found > 0
        {
            result.light /= found
        }

        return result
    }
}

// The present light around a pixel.
private struct LightSum
{
    light, squares: F32x3
    levels:         F32x2     // Luminance and its square.
    count:          f32
}

private impl LightSum
{
    mtd add(light: F32x3)
    {
        let level = luminance(light)
        .light   += light
        .squares += light * light
        .levels  += cast(F32x2, [level, level * level])
        .count   += 1
    }
}

// Averages the light of the pixels over the past frames, and over the pixels of the same plane around them while these frames are few.
//
// The luminance around a pixel in this frame bounds what the past can hold, so that a light that moves or goes out leaves no trail.
#[Swag.Shader.Compute(8, 8)]
func filterEmissive(push: EmissivePush)
{
    let pixel = Swag.Shader.globalInvocationId().xy
    if Swag.vecAny(pixel >= push.params.xy)
    {
        return
    }

    let index    = pixel.y * push.params.x + pixel.x
    let history  = writableAt!{U32x2}(push.extra.y)
    let radiance = writableAt!{F32x4}(push.tables.z)
    let own      = push.receiver(push.tables.x, index)
    if not own.isFound
    {
        history[index]  = [0, 0]
        radiance[index] = [0, 0, 0, -1]
        return
    }

    let s      = push.surface(ref own, index)
    let depth  = Swag.vecLength(s.position - push.scene.frame().cameraPosition.xyz)
    let limit  = 0.01 * depth
    let kept   = push.pastLight(ref s, pixel, limit)
    let center = cast(S32x2, pixel)
    let lights = bufferAt!{PackedLight}(push.extra.z)
    var past   = kept.light
    var frames = kept.frames
    var sum: LightSum
    if push.isDrawn(center)
    {
        sum.add(unpackLight(lights[index].word))
    }

    let radius = Swag.max(mix(FilterWide, FilterNarrow, clamp(frames / FilterFrames, 0.0_f32, 1.0_f32)) * cast(f32, push.params.y), FilterLeast)
    var random = TraceRandom.of(pixel, push.params.z, 2)
    let angle  = random.next() * 2 * Pi
    let turn   = cast(F32x2, [Swag.cos(angle), Swag.sin(angle)]) * radius
    var visited: U32x2
    for i in FilterTaps
    {
        let tap  = FilterDisk[i]
        var step = cast(S32x2, Swag.Shader.roundEven(cast(F32x2, [tap.x * turn.x - tap.y * turn.y, tap.x * turn.y + tap.y * turn.x])))
        if not push.isDrawn(center + step)
        {
            step.x += (i & 1) == 0 ? 1 : -1
        }

        if Swag.vecAll(step == 0)
        {
            continue
        }

        // Two taps only meet when their points before the rounding are within (3, 1) for opposite corrections of the parity, and (2, 1)
        // otherwise. For this disk the nearer radius is then at most 4.37, so x is at most 5 and y at most 4. All these places have the
        // same parity.
        if Swag.abs(step.x) <= 5 and Swag.abs(step.y) <= 4
        {
            let bit  = cast(u32, (step.y + 4) * 11 + step.x + 5) >> 1
            let mask = 1_u32 << (bit & 31)
            let word = bit < 32 ? visited.x : visited.y
            if (word & mask) != 0
            {
                continue
            }

            visited = bit < 32 ? cast(U32x2, [word | mask, visited.y]) : cast(U32x2, [visited.x, word | mask])
        }

        // The opposite pixel must be in the image too: pixels on one side only would move the light.
        let at = center + step
        if not push.isInside(at) or not push.isInside(center - step)
        {
            continue
        }

        let neighbor = cast(u32, at.y) * push.params.x + cast(u32, at.x)
        let receiver = push.receiver(push.tables.x, neighbor)
        if receiver.isFound and
           Swag.vecDot(s.normal, receiver.normal) >= 0.9 and
           Swag.abs(Swag.vecDot(receiver.position - s.position, s.normal)) <= limit
        {
            sum.add(unpackLight(lights[neighbor].word))
        }
    }

    // A frame without a sample keeps the past light of a narrow surface.
    let mean  = sum.light / Swag.max(sum.count, 1)
    let level = luminance(past)
    if sum.count > 0
    {
        // A change of color with the same energy passes the bound of the luminance. Compare the colors at the present intensity, within
        // the variance of the channels, which lamps of several colors bring.
        let now = sum.levels.x / sum.count
        if level > 1e-6 and now > 1e-6
        {
            let error    = Swag.abs(past * (now / level) - mean)
            let variance = Swag.max(sum.squares / sum.count - mean * mean, 0)
            let excess   = error - 3 * Swag.sqrt(variance)
            let change   = Swag.max(excess.x, Swag.max(excess.y, excess.z)) / now

            // One color alone can be noise. Shorten the history little by little, until four samples allow a full reset.
            frames *= 1 - Swag.min(0.25 * sum.count, 1) * smoothstep(0.15, 0.6, change)
        }

        if sum.count >= 4
        {
            let spread = PastSpread * Swag.sqrt(Swag.max(sum.levels.y / sum.count - now * now, 0))
            let bound  = clamp(level, now - spread, now + spread)
            past   *= bound / Swag.max(level, 1e-6)
            frames *= Swag.min(bound, level) / Swag.max(Swag.max(bound, level), 1e-6)
        }
    }

    let most  = mix(8.0_f32, PastFrames, clamp(s.roughness * 2, 0.0_f32, 1.0_f32))
    let added = Swag.min(sum.count, 1)
    frames = Swag.min(frames, most - 1)
    let light = mix(past, mean, added / (frames + 1))
    let shown = light * s.lightReflectance()
    history[index]  = [Swag.Shader.packHalf2x16(light.xy), Swag.Shader.packHalf2x16([light.z, frames + added])]
    radiance[index] = [shown.x, shown.y, shown.z, depth]
}
