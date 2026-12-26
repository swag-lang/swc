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
    let floats: [*] const f32 = ref bufferAt!{f32}(draw.vertices)[vertex * VisibilityDraw.VertexFloats]
    var result: #returntype
    result.position = [floats[0], floats[1], floats[2]]
    result.normal   = [floats[3], floats[4], floats[5]]
    result.texCoord = [floats[6], floats[7]]
    result.tangent  = [floats[8], floats[9], floats[10], floats[11]]
    #static if SurfaceKey{Key}.extraSets() != 0 or SurfaceKey{Key}.has(SurfaceKey.VertexColor)
    {
        let extras: [*] const f32 = ref bufferAt!{f32}(draw.extras)[vertex * draw.extraStride]
        const Sets = cast(u32, SurfaceKey{Key}.extraSets())
        #static if SurfaceKey{Key}.extraSets() != 0
        {
            for set in Sets
            {
                result.texCoords[set] = [extras[set * 2], extras[set * 2 + 1]]
            }
        }

        #static if SurfaceKey{Key}.has(SurfaceKey.VertexColor)
        {
            result.color = [extras[Sets * 2], extras[Sets * 2 + 1], extras[Sets * 2 + 2], extras[Sets * 2 + 3]]
        }
    }

    return result
}

// Shades the pixels of the permutation `Key`. The pixels of the others in the same tiles stay as they are.
#[Swag.Shader(.Fragment)]
func resolveSurface!{Key: u64, Options: u64}(given: VisibilityResolvePush)->F32x4
{
    // The bucket or the draw, the instance, the first index of the triangle, then the permutation above the bit of the face seen.
    let push  = ref given
    let key   = SurfaceKey{Key}
    let at    = Swag.Gpu.fragmentPosition()
    let pixel = cast(U32x2, at.xy)
    if Swag.vecAny(pixel >= push.size.xy)
    {
        Swag.Gpu.discardFragment()
    }

    let seen = bufferAt!{U32x4}(push.visibility.x)[pixel.y * push.size.x + pixel.x]
    if (seen.w >> 1) != push.visibility.z
    {
        Swag.Gpu.discardFragment()
    }

    // A cluster names the corner address of its first corner in the packed page.
    let isFront = (seen.w & 1) != 0
    let draw    = deref ref bufferAt!{VisibilityDraw}(push.visibility.y)[seen.x]
    var inputs: [3] SurfaceInput!{Key, Options}
    if draw.commands != 0
    {
        let page = ClusterPageView{draw.vertices, seen.z >> ClusterPageCornerBits}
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
        Swag.Gpu.discardFragment()
    }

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
        for i in SurfaceKey{Key}.extraSets()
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
    return opaqueLight(frame, at, input.place, shadeRead!{Key, Options}(ref input, input.normal, ref reader, ref forward, frame, at).xyz)
}
