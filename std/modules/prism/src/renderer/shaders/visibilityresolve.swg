#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

// The fragment stage that shades the pixels of the visibility buffer, from the triangle that covers each of them.
//
// The visibility pass stores, at each pixel, the nearest draw and its triangle, and the classification decodes them once. Each resolve
// draws the tiles of its permutation alone, and shades with the code of the opaque surfaces.

// The place of a pixel in its triangle.
private struct Barycentrics
{
    weights: F32x3
    dx, dy:  F32x3     // From the even pixel of the quad to the odd one.
    isValid: bool
}

// Returns the perspective-correct weights at `at`, in clip space, of a triangle of corners `a`, `b` and `c`, and their change toward
// the other pixels of the quad of a view of `size` pixels.
//
// The weights cancel both rows of (clip.xy - at * clip.w). Their cross product stays finite even for a vertex on the plane of the eye:
// the rasterizer clipped the triangle before the shading. The other pixels are divided apart, as they are in a forward pass.
private func barycentrics(a, b, c: F32x4, at, size, side: F32x2)->Barycentrics
{
    let w: F32x3 = [a.w, b.w, c.w]
    let x        = cast(F32x3, [a.x, b.x, c.x]) - at.x * w
    let y        = cast(F32x3, [a.y, b.y, c.y]) - at.y * w
    let area     = Swag.vecCross(x, y)
    let sum      = Swag.vecReduceAdd(area)
    let dx       = area + Swag.vecCross(y, w) * (2 * side.x / size.x)
    let dy       = area + Swag.vecCross(w, x) * (2 * side.y / size.y)
    let sumX     = Swag.vecReduceAdd(dx)
    let sumY     = Swag.vecReduceAdd(dy)
    var result   = Barycentrics{isValid: sum != 0 and isFinite(sum)}
    result.weights = result.isValid ? area / sum : cast(F32x3, [1, 0, 0])

    // A neighbor on the horizon has no difference.
    result.dx = sumX != 0 ? (dx / sumX - result.weights) * side.x : splat3(0)
    result.dy = sumY != 0 ? (dy / sumY - result.weights) * side.y : splat3(0)
    return result
}

private func isFinite(value: f32)->bool => Swag.abs(value) <= Swag.F32.Max

// Returns the sum of the values of three corners with the weights of each.
private func mixed!{T}(a, b, c: T, weights: F32x3)->T => a * weights.x + b * weights.y + c * weights.z

// Returns a corner of the triangle of a pixel as the vertex buffers of its mesh give it.
private func resolvedInput!{Key: u64, Options: u64}(draw: *const VisibilityDraw, vertex: u32)->SurfaceInput!{Key, Options}
{
    let main = ref bufferAt!{StreamVertex}(draw.vertices)[vertex]
    var result: #returntype
    result.position = main.position()
    result.normal   = main.normal()
    result.texCoord = main.texCoord()
    result.tangent  = main.tangent
    #static if SurfaceKey{Key}.extraSets() != 0 or SurfaceKey{Key}.has(SurfaceKey.VertexColor)
    {
        // Pairs: the coordinates of each set, then the color.
        let extras: [*] const F32x2 = ref bufferAt!{F32x2}(draw.extras)[vertex * (draw.extraStride / 2)]
        const Sets = cast(u32, SurfaceKey{Key}.extraSets())
        #static if SurfaceKey{Key}.extraSets() != 0
        {
            for set in Sets
            {
                result.texCoords[set] = extras[set]
            }
        }

        #static if SurfaceKey{Key}.has(SurfaceKey.VertexColor)
        {
            let first  = extras[Sets]
            let second = extras[Sets + 1]
            result.color = [first.x, first.y, second.x, second.y]
        }
    }

    return result
}

// The triangle and material reader of a classified visibility pixel.
private struct ResolvedFragment!{Key: u64, Options: u64}
{
    input:   SurfaceVertex!{Key, Options}
    forward: ForwardPush
    reader:  MaterialReader
    triangle: F32x3
}

// Rebuilds the fragment of the permutation `Key`; pixels of other permutations are discarded.
private func resolvedFragment!{Key: u64, Options: u64}(given: VisibilityResolvePush)->ResolvedFragment!{Key, Options}
{
    // The bucket or the draw, the instance, the first index of the triangle, then the permutation above the bit of the face seen.
    let push  = ref given
    let key   = SurfaceKey{Key}
    let at    = Swag.Shader.fragmentPosition()
    let pixel = cast(U32x2, at.xy)
    if Swag.vecAny(pixel >= push.size.xy)
    {
        Swag.Shader.discardFragment()
    }

    let index = pixel.y * push.size.x + pixel.x
    let bits  = push.tiles.w
    var seen: U32x4
    if bits != 0
    {
        let packed = bufferAt!{PackedVisibilityPixel}(push.visibility.x)[index]
        seen = [packed.key >> bits, packed.instance, packed.firstIndex, packed.key & ((1_u32 << bits) - 1)]
    }
    else
    {
        seen = bufferAt!{U32x4}(push.visibility.x)[index]
    }

    if (seen.w >> 1) != push.visibility.z
    {
        Swag.Shader.discardFragment()
    }

    // A cluster names the corner address of its first corner in the packed page.
    let isFront = (seen.w & 1) != 0
    let draw    = deref ref bufferAt!{VisibilityDraw}(push.visibility.y)[seen.x]
    var inputs: [3] SurfaceInput!{Key, Options}
    if draw.commands != 0
    {
        let page = pageOf(draw.vertices, seen.z)
        for ref input, i in inputs
        {
            deref input = pagedInput!{Key, Options}(ref page, page.vertexOf((seen.z & ClusterPageCornerMask) + cast(u32, i)))
        }
    }
    else
    {
        for ref input, i in inputs
        {
            deref input = resolvedInput!{Key, Options}(ref draw, bufferAt!{u32}(draw.indices)[seen.z + cast(u32, i)])
        }
    }

    var forward = push.forward
    forward.material = draw.material
    let which = SurfaceDraw{instance: seen.y}
    let a     = surfaceVertex!{Key, Options}(ref inputs[0], inputs[0].position, ref forward, which)
    let b     = surfaceVertex!{Key, Options}(ref inputs[1], inputs[1].position, ref forward, which)
    let c     = surfaceVertex!{Key, Options}(ref inputs[2], inputs[2].position, ref forward, which)
    var face  = Swag.vecCross(b.place - a.place, c.place - a.place)

    // A triangle with no finite normal gives no surface.
    let frame   = frameAt(forward.frame)
    let largest = Swag.vecReduceMax(Swag.abs(face))
    let side    = 1 - 2 * cast(F32x2, pixel & 1)
    let inside  = barycentrics(a.position, b.position, c.position, at.xy / frame.viewport.xy * 2 - 1, frame.viewport.xy, side)
    if largest == 0 or not isFinite(Swag.vecReduceAdd(Swag.abs(face))) or not inside.isValid
    {
        Swag.Shader.discardFragment()
    }

    let triangle = normalize(face / largest)
    var input: SurfaceVertex!{Key, Options}
    var quad:  SurfaceQuad
    input.place    = mixed(a.place, b.place, c.place, inside.weights)
    input.normal   = mixed(a.normal, b.normal, c.normal, inside.weights)
    input.tangent  = mixed(a.tangent, b.tangent, c.tangent, inside.weights)
    input.texCoord = mixed(a.texCoord, b.texCoord, c.texCoord, inside.weights)
    input.instance = seen.y
    quad.side      = side
    quad.placeDx   = mixed(a.place, b.place, c.place, inside.dx)
    quad.placeDy   = mixed(a.place, b.place, c.place, inside.dy)
    for i in 4
    {
        quad.texDx[i] = mixed(a.texCoord, b.texCoord, c.texCoord, inside.dx)
        quad.texDy[i] = mixed(a.texCoord, b.texCoord, c.texCoord, inside.dy)
    }

    #static if SurfaceKey{Key}.extraSets() != 0
    {
        for i in (SurfaceKey{Key}).extraSets()
        {
            input.texCoords[i] = mixed(a.texCoords[i], b.texCoords[i], c.texCoords[i], inside.weights)
            quad.texDx[i + 1]  = mixed(a.texCoords[i], b.texCoords[i], c.texCoords[i], inside.dx)
            quad.texDy[i + 1]  = mixed(a.texCoords[i], b.texCoords[i], c.texCoords[i], inside.dy)
        }
    }

    #static if SurfaceKey{Key}.has(SurfaceKey.VertexColor)
    {
        input.color = mixed(a.color, b.color, c.color, inside.weights)
    }

    // The frame of the triangle at the other pixels of the quad, even where they show another one.
    var normalX = input.normal
    var normalY = input.normal
    if key.has(SurfaceKey.FlatNormals)
    {
        // The scale keeps the length of a very small or very large triangle finite.
        face         = normalize(face / largest)
        input.normal = (Swag.vecDot(face, frame.towardCamera(input.place)) < 0) == isFront ? -face : face
        normalX      = input.normal
        normalY      = input.normal
    }
    else
    {
        let acrossNormal = normalX + side.x * mixed(a.normal, b.normal, c.normal, inside.dx)
        let downNormal   = normalY + side.y * mixed(a.normal, b.normal, c.normal, inside.dy)
        normalX = Swag.vecDot(acrossNormal, acrossNormal) > 1e-12 ? acrossNormal : normalX
        normalY = Swag.vecDot(downNormal, downNormal) > 1e-12 ? downNormal : normalY
    }

    quad.across = surfaceFrame(normalX, input.tangent + side.x * mixed(a.tangent, b.tangent, c.tangent, inside.dx), isFront)
    quad.down   = surfaceFrame(normalY, input.tangent + side.y * mixed(a.tangent, b.tangent, c.tangent, inside.dy), isFront)
    if key.has(SurfaceKey.RecordedNormal)
    {
        let stored = fetchTexel(push.visibility.w, cast(S32x2, pixel))
        let packed = cast(U32x2, Swag.round(stored.xy * 1023))
        quad.recorded = withAlpha(unfoldDirection(packed.x, packed.y, 10), stored.z)
    }

    var reader = materialReader!{Key, Options}(ref input, ref forward, frame)
    reader.isFront = isFront
    reader.quad    = quad
    return {input, forward, reader, triangle}
}

// Shades the pixels of the permutation `Key`. The pixels of the others in the same tiles stay as they are.
#[Swag.Shader.Fragment]
func resolveSurface!{Key: u64, Options: u64}(given: VisibilityResolvePush)->F32x4
{
    var fragment = resolvedFragment!{Key, Options}(given)
    let at = Swag.Shader.fragmentPosition()
    let frame = frameAt(fragment.forward.frame)
    return opaqueLight(frame, at, fragment.input.place, shadeRead!{Key, Options}(ref fragment.input, fragment.input.normal, ref fragment.reader, ref fragment.forward, frame, at).xyz)
}

// Surface values and the triangle plane at a visibility pixel. Emission stays full precision
// until it is combined with the light and exposed; the other material values use half floats.
struct StoredVisibilitySurface
{
    emission: F32x4     // Emission and the world-position Z.
    material: U32x4     // Half-float base/occlusion pairs, octahedral shading normal, and world-position X bits.
    shape:    U32x4     // Half-float roughness/metallic and f0/specular, octahedral triangle normal, then half-float f0 YZ.
    face:     F32x4     // Full-precision unmapped normal for the shadow bias, and world-position Y.
}

#assert(#sizeof(StoredVisibilitySurface) == 64)

// Evaluates the material of a visibility pixel, and stores what the shared lighting reads of it. Returns what the screen-space passes
// read.
private func capturedSurface!{Key: u64, Options: u64}(given: VisibilityResolvePush)->SurfaceGuides
{
    var fragment = resolvedFragment!{Key, Options}(given)
    let input    = ref fragment.input
    let reader   = ref fragment.reader
    let forward  = ref fragment.forward
    let frame    = frameAt(forward.frame)
    let toCamera = frame.towardCamera(input.place)
    reader.applyParallax(input.normal, input.tangent, toCamera)
    let color = reader.baseColor!{SurfaceOptions{Options}.has(SurfaceOptions.VirtualTextureFeedback)}(frame.virtualTextureFeedback)
    let shape = surfaceFrame(input.normal, input.tangent, reader.isFront)
    let core  = reader.core(ref shape, color.xyz, input.place, frame, forward.drawTable, input.instance)

    // No buffer exists in a view where every material lights itself.
    if (SurfaceOptions{Options}).has(SurfaceOptions.StoresLight) and given.size.w != 0
    {
        let light = reader.emission(ref core)
        let pixel = cast(U32x2, Swag.Shader.fragmentPosition().xy)
        let index = pixel.y * given.size.x + pixel.x
        writableAt!{StoredVisibilitySurface}(given.size.w)[index] = {
            withAlpha(light, input.place.z),
            [Swag.Shader.packHalf2x16(core.baseColor.xy), Swag.Shader.packHalf2x16([core.baseColor.z, core.occlusion]),
             Swag.Shader.packUnorm2x16(encodeOctahedral(core.normal)), cast #bit (u32, input.place.x)],
            [Swag.Shader.packHalf2x16([core.roughness, core.metallic]), Swag.Shader.packHalf2x16([core.f0.x, core.specular]),
             Swag.Shader.packUnorm2x16(encodeOctahedral(fragment.triangle)), Swag.Shader.packHalf2x16(core.f0.yz)],
            withAlpha(shape.normal, input.place.y)}
    }

    return surfaceGuides(reader, ref core)
}

// Evaluates the material without compiling its lighting into the permutation.
#[Swag.Shader.Fragment]
func captureVisibilitySurface!{Key: u64, Options: u64}(given: VisibilityResolvePush)->F32x4
{
    discard capturedSurface!{Key, Options}(given)
    return splat4(0)
}

// Evaluates the material for the lighting and for the screen-space passes, whose images the rasterization left without it.
#[Swag.Shader.Fragment]
func recordVisibilitySurface!{Key: u64, Options: u64}(given: VisibilityResolvePush)->SurfaceGuides => capturedSurface!{Key, Options}(given)

// Reconstructs a point on the triangle plane for one pixel center. Its neighbor remains on the
// same triangle even when the visibility buffer at that neighbor names a different surface.
private func pointOnVisibilityPlane(frame: *const FrameConstants, pixel: F32x2, place, plane: F32x3)->F32x3
{
    let ndc = pixel / frame.viewport.xy * 2 - 1
    let near = transform(frame.inverseViewProjection, [ndc.x, ndc.y, -1, 1])
    let far = transform(frame.inverseViewProjection, [ndc.x, ndc.y, 0, 1])
    if near.w == 0 or far.w == 0
    {
        return place
    }

    let origin = near.xyz / near.w
    let ray = far.xyz / far.w - origin
    let denominator = Swag.vecDot(plane, ray)
    return denominator == 0 ? place : origin + ray * (Swag.vecDot(plane, place - origin) / denominator)
}

// Lights a recorded standard surface. Other pixels in the shared tiles stay untouched.
#[Swag.Shader.Fragment]
func lightVisibilitySurface!{Key: u64, Options: u64}(given: VisibilityResolvePush)->F32x4
{
    discard Key
    let at    = Swag.Shader.fragmentPosition()
    let pixel = cast(U32x2, at.xy)
    if Swag.vecAny(pixel >= given.size.xy)
    {
        Swag.Shader.discardFragment()
    }

    let index = pixel.y * given.size.x + pixel.x
    let bits  = given.tiles.w
    var seen: U32x4
    if bits != 0
    {
        let packed = bufferAt!{PackedVisibilityPixel}(given.visibility.x)[index]
        seen = [packed.key >> bits, packed.instance, packed.firstIndex, packed.key & ((1_u32 << bits) - 1)]
    }
    else
    {
        seen = bufferAt!{U32x4}(given.visibility.x)[index]
    }

    if (seen.w >> 1) == 0
    {
        Swag.Shader.discardFragment()
    }

    let draw   = bufferAt!{VisibilityDraw}(given.visibility.y)[seen.x]
    if not (draw.flags & VisibilityDraw.StoredSurface)
    {
        Swag.Shader.discardFragment()
    }
    let stored = bufferAt!{StoredVisibilitySurface}(given.size.w)[index]
    var forward = given.forward
    forward.material = draw.material
    let frame = frameAt(forward.frame)
    let place: F32x3 = [cast #bit (f32, stored.material.w), stored.face.w, stored.emission.w]
    let face = stored.face.xyz
    let plane = decodeOctahedral(Swag.Shader.unpackUnorm2x16(stored.shape.z))
    let side = 1 - 2 * cast(F32x2, pixel & 1)
    var input: SurfaceVertex!{0, Options}
    input.place = place
    input.normal = face
    input.instance = seen.y
    var core: SurfaceCore
    let baseRG = Swag.Shader.unpackHalf2x16(stored.material.x)
    let baseBO = Swag.Shader.unpackHalf2x16(stored.material.y)
    let material = Swag.Shader.unpackHalf2x16(stored.shape.x)
    let dielectric = Swag.Shader.unpackHalf2x16(stored.shape.y)
    let dielectricYZ = Swag.Shader.unpackHalf2x16(stored.shape.w)
    core.baseColor = [baseRG.x, baseRG.y, baseBO.x]
    core.occlusion = baseBO.y
    core.normal = decodeOctahedral(Swag.Shader.unpackUnorm2x16(stored.material.z))
    core.roughness = material.x
    core.metallic = material.y
    core.f0 = [dielectric.x, dielectricYZ.x, dielectricYZ.y]
    core.specular = dielectric.y
    if frame.showsDirectLight()
    {
        core.baseColor = splat3(0.5)
        core.normal = face
        core.metallic = 0
        core.specular = 0
    }

    var shape: SurfaceFrame
    shape.normal = face
    var reader = materialReader!{0, Options}(ref input, ref forward, frame)
    reader.key.bits = draw.flags & VisibilityDraw.NormalMap ? 1_u64 << cast(u64, SurfaceMap.Normal) : 0
    reader.quad.placeDx = (pointOnVisibilityPlane(frame, at.xy + [side.x, 0], place, plane) - place) * side.x
    reader.quad.placeDy = (pointOnVisibilityPlane(frame, at.xy + [0, side.y], place, plane) - place) * side.y
    return opaqueLight(frame, at, input.place, shadePrepared!{0, Options, true}(ref input, ref shape, ref core, 1, ref reader, ref forward, frame, at, stored.emission.xyz).xyz)
}
