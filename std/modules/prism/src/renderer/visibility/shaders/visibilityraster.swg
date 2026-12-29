#global internal
#global namespace Shading

// Software rasterization of the small triangles of the visibility buffer, for [[Prism.VisibilityRaster]].
//
// It follows the rules of a rasterizer of Vulkan: the positions go through the steps of the vertex stage, then to the viewport, where
// they snap to `SubpixelBits` bits after the pixel. It samples the centers of the pixels, and the top and left edges own the samples on
// them. The depth of the window goes linearly from corner to corner on the screen, as a float of 32 bits.
//
// A masked pixel reads its maps at the coordinates of its center, with their changes across its quad as gradients. The coordinates can
// differ from the ones of the hardware in their last bits, and so does the coverage, only where a filtered alpha crosses the cutoff
// between them.

struct VisibilityRasterPush
{
    frameRecord:     ConstElements!{FrameConstants}     // Descriptors of the frame record,
    drawTable:       ConstElements!{DrawConstants}      // of the draw records,
    draws:           u32                                // of the draws of the visibility pass,
    chunks:          ConstElements!{u32}                // of the draw position of each chunk,
    work:            ConstElements!{u32}                // of the chunks that the software rasterization classifies,
    texels:          u32                                // of the 64-bit visibility buffer,
    tail:            Elements!{u32}                     // and of the hardware tail.
    target:          u32                                // Visibility texture of the visibility pass, for the merge.
    depth:           Sampled                            // Its depth.
    width:           u32
    height:          u32
    workCount:       u32     // Chunks in `work`.
    rowGroups:       u32     // Groups of one row of the dispatch.
    smallPixels:     u32     // Pixel centers that the box of a rasterized triangle can hold.
    culledIds:       u32     // First identifier of the instances culled on the GPU, the CPU draws, after which come the bucket records.
    culled:          u32     // Descriptors of the culled buffer,
    dispatch:        u32     // and of the arguments of the dispatches of the buckets.
    buckets:         u32     // Bucket records.
    tailCapacity:    u32     // Triangles that the hardware tail holds, after which the first group of each bucket follows.
    bucketDispatch:  u32     // Whether the dispatch rasterizes the first lists of the buckets (1) or their second ones (2).
    materialTable:   ConstElements!{MaterialConstants}     // Descriptors of the material records, whose alpha the masked draws test,
    counters:        u32     // and of the counters of the rasterization, zero for none.
    countedMaterial: u32 = 0xFFFFFFFF     // Material to count, or all materials when set to the maximum.
}

const RasterInvocations = 64_u32
const RasterRowGroups   = 32768_u32     // Groups of one row of a dispatch of the buckets.

// What a frame counts, for the opaque chunks then for the masked ones, in the order of [[Prism.VisibilityRasterBin]].
private const CountComputeClusters  = 0_u32
private const CountHardwareClusters = 1_u32
private const CountComputeTriangles = 2_u32
private const CountComputePixels    = 3_u32
private const CountClippedTriangles = 4_u32
private const CountClusterTriangles = 5_u32
private const CountWideTriangles    = 6_u32
private const CountMeshClusters     = 7_u32
private const CountsOfKind          = 8_u32

private impl VisibilityRasterPush
{
    mtd const draw(position: u32)->*const VisibilityDraw => ref bufferAt!{VisibilityDraw}(.draws)[position]
    mtd const bucket(index: u32)->*const VisibilityDraw  => .draw(.culledIds + index)

    // Returns the word of the hardware tail where the first group of each bucket starts, opaque or masked.
    mtd const startsOf(kind: u32)->u32 => VisibilityTailHeader + .tailCapacity + kind * (.buckets + 1)
}

// Adds to a counter of the chunks of a kind, when the frame counts this draw.
private func countRaster(entry, kind, counter, value: u32)
{
    if entry != 0 and value != 0
    {
        discard Swag.Shader.atomicAdd(ref writableAt!{u32}(entry)[kind * CountsOfKind + counter], value)
    }
}

// Lays out what the rasterization of the buckets needs: the groups of each one in the dispatch of its kind, and their mesh tails.
//
// A list also counts the entries that it had no room for, so it has at most its capacity.
private func startBuckets(push: *const VisibilityRasterPush)
{
    let isSecond = push.bucketDispatch == 2
    let tail     = push.tail.items()
    let opaque   = push.startsOf(0)
    let masked   = push.startsOf(1)
    let flag     = isSecond ? VisibilityDraw.Second : VisibilityDraw.Software
    var total: [2] u32
    for i in push.buckets
    {
        tail[opaque + i] = total[0]
        tail[masked + i] = total[1]
        let bucket = deref push.bucket(i)
        if bucket.flags & flag != 0
        {
            let live   = bufferAt!{u32}(push.culled)[isSecond ? bucket.secondLive : bucket.live]
            let groups = Swag.min(live, bucket.capacity) * bucket.entryGroups()
            if bucket.flags & VisibilityDraw.Masked != 0
            {
                total[1] += groups
            }
            else
            {
                total[0] += groups
            }
        }

        if bucket.meshTail != 0
        {
            let list = bucket.meshTailList(push.tailCapacity, push.buckets)
            tail[list]     = 0
            tail[list + 1] = 1
            tail[list + 2] = 1
            tail[list + VisibilityDraw.MeshTailCount] = 0
        }
    }

    tail[opaque + push.buckets] = total[0]
    tail[masked + push.buckets] = total[1]
    let arguments = writableAt!{u32}(push.dispatch)
    for kind in 2_u32
    {
        let row = Swag.min(total[kind], RasterRowGroups)
        arguments[kind * 4]     = row
        arguments[kind * 4 + 1] = row == 0 ? 0_u32 : (total[kind] + row - 1) / row
        arguments[kind * 4 + 2] = 1
    }
}

// Empties the 64-bit visibility buffer, the two draws of the hardware tail and the counters, and starts the buckets.
//
// For the second phase of occlusion, it only does the last and the tail.
#[Swag.Shader.Compute(RasterInvocations)]
func clearRaster(push: VisibilityRasterPush)
{
    let id       = Swag.Shader.globalInvocationId()
    let pixel    = id.x + id.y * push.rowGroups * RasterInvocations
    let isSecond = push.bucketDispatch == 2
    if pixel == 0
    {
        let tail = push.tail.items()
        for word in VisibilityTailHeader
        {
            tail[word] = word % 4 == 1 ? 1_u32 : 0
        }

        if not isSecond and push.counters != 0
        {
            for word in CountsOfKind * 2
            {
                writableAt!{u32}(push.counters)[word] = 0
            }
        }

        startBuckets(ref push)
    }

    if not isSecond and pixel < push.width * push.height
    {
        writableAt!{U32x2}(push.texels)[pixel] = [VisibilityEmpty, VisibilityEmpty]
    }
}

// Brings the surfaces that the visibility pass drew into the 64-bit buffer where they are nearer than the rasterized ones.
#[Swag.Shader.Compute(RasterInvocations)]
func mergeRaster(push: VisibilityRasterPush)
{
    let pixel = Swag.Shader.globalInvocationId().xy
    if pixel.x >= push.width or pixel.y >= push.height
    {
        return
    }

    let at    = cast(S32x2, pixel)
    let drawn = Swag.Shader.fetch(Swag.Shader.texture2DInteger(TableSet, TextureTable, push.target), at).xy
    if drawn.x == 0
    {
        return
    }

    // An instance culled on the GPU has no chunk: the classification reads it from the visibility texture.
    var position = (drawn.x >> 1) - 1
    var payload  = VisibilityCulled
    if position < push.culledIds
    {
        var draw     = deref push.draw(position)
        var triangle = 0_u32

        // A draw that no resolve shades takes its first chunk: a run of clusters drawn as one range counts its triangles past its end.
        // A run of levels that a resolve shades does so too, and its draws follow each other: find the one of the triangle.
        if draw.group != 0
        {
            triangle = drawn.y
            while triangle >= draw.triangles and draw.triangles != 0 and position + 1 < push.culledIds
            {
                triangle -= draw.triangles
                position += 1
                draw     = deref push.draw(position)
            }
        }

        let chunk = draw.firstChunk + triangle / VisibilityChunkTriangles
        triangle %= VisibilityChunkTriangles
        payload  = visibilityPayload(chunk, triangle, drawn.x & 1 != 0)
    }

    let depth  = cast #bit (u32, push.depth.fetch(at).x)
    let texel  = ref writableAt!{U32x2}(push.texels)[pixel.y * push.width + pixel.x]
    let stored = deref texel
    if depth < stored.y or (depth == stored.y and payload < stored.x)
    {
        deref texel = [payload, depth]
    }
}

// Bits after the pixel of the snapped positions, the ones that lavapipe reports.
private const SubpixelBits = 8_u32
private const SubpixelOne  = 1_s32 << SubpixelBits

// Largest side of the box of a rasterized triangle, in pixels. Its edge functions hold in 32 bits: the products of two spans of 64
// pixels with 8 bits after them are below 2^29.
private const SmallSpan = 64_s32

// Pixel centers that a triangle counts at most in the choice of a raster.
private const MostPixels = 1_s32 << 20

private enum RasterKind: u32
{
    Dropped     // It covers no pixel that the visibility pass would draw.
    Clipped     // It crosses a plane of the view: the hardware clips it.
    Inside      // The raster of its chunk draws it.
}

private struct RasterTriangle
{
    kind:    RasterKind
    clips:   [3] F32x4     // Clip positions of the corners.
    snapped: [3] S32x2     // Their places in the window, with the pixel centers on whole pixels,
    depths:  [3] f32       // and their depths there.
    first:   S32x2         // Pixels that it can cover.
    last:    S32x2
    area:    s32     // Twice its signed area, or only its sign when it is wide.
    isFront: bool
    isWide:  bool
    pixels:  u32     // Pixel centers of its box.
}

// The chunk or the cluster that a group rasterizes.
private struct RasterWork
{
    draw:   VisibilityDraw
    entry:  VisibilityEntry
    chunk:  u32     // Its first chunk,
    first:  u32     // the first triangle of it,
    chunks: u32     // and its chunks.
    index:  u32     // Entry of its bucket.
}

// Triangles in the view of the chunk or the cluster of a group, and the pixel centers of their boxes.
private groupshared var ViewTriangles: u32
private groupshared var ViewPixels:    u32

// The first chunk stays in registers. Two more cover a full streamed cluster. The bounds are cheaper to find again than to store, and
// only masked triangles need their clip positions.
private const SavedTriangles = 128_u32
private groupshared var SavedFlags:   [SavedTriangles] u32
private groupshared var SavedAreas:   [SavedTriangles] s32
private groupshared var SavedCorners: [SavedTriangles * 3] S32x2
private groupshared var SavedDepths:  [SavedTriangles * 3] f32
private groupshared var SavedClips:   [SavedTriangles * 3] F32x4

private impl RasterTriangle
{
    const FrontFlag = 4_u32
    const WideFlag  = 8_u32

    mtd const save!{Kind: u64}(index: u32)
    {
        SavedFlags[index] = cast(u32, .kind) | (.isFront ? FrontFlag : 0) | (.isWide ? WideFlag : 0)
        if .kind != .Inside or .isWide
        {
            return
        }

        SavedAreas[index] = .area
        for i in 3_u32
        {
            let at = index + i * SavedTriangles
            SavedCorners[at] = .snapped[i]
            SavedDepths[at]  = .depths[i]
            if Kind != 0
            {
                SavedClips[at] = .clips[i]
            }
        }
    }

    // Returns a saved triangle, with its corners only when this pass draws it.
    func load!{Kind: u64}(index: u32, isHardware: bool, push: *const VisibilityRasterPush)->RasterTriangle
    {
        var result: RasterTriangle
        let flags = SavedFlags[index]
        result.kind    = cast #bit (RasterKind, flags & 3)
        result.isFront = flags & FrontFlag != 0
        result.isWide  = flags & WideFlag != 0
        if isHardware or result.kind != .Inside or result.isWide
        {
            return result
        }

        result.area = SavedAreas[index]
        for i in 3_u32
        {
            let at = index + i * SavedTriangles
            result.snapped[i] = SavedCorners[at]
            result.depths[i]  = SavedDepths[at]
            if Kind != 0
            {
                result.clips[i] = SavedClips[at]
            }
        }

        discard result.findPixels(push)
        return result
    }

    // Finds the pixels whose centers its box holds in the view. Returns the size of the box.
    mtd findPixels(push: *const VisibilityRasterPush)->S32x2
    {
        let low  = Swag.min(.snapped[0], Swag.min(.snapped[1], .snapped[2]))
        let high = Swag.max(.snapped[0], Swag.max(.snapped[1], .snapped[2]))
        .first = Swag.max((low + (SubpixelOne - 1)) >> SubpixelBits, cast(S32x2, [0, 0]))
        .last  = Swag.min(high >> SubpixelBits, cast(S32x2, cast(U32x2, [push.width, push.height])) - 1)
        return high - low
    }
}

// Returns the planes of the view that a clip position is outside of, a bit for each. The depth of the clip space also goes from -W to W.
private func planesPast(clip: F32x4)->u32
{
    return (clip.x < -clip.w ? 1_u32 : 0) |
           (clip.x > clip.w ? 2_u32 : 0) |
           (clip.y < -clip.w ? 4_u32 : 0) |
           (clip.y > clip.w ? 8_u32 : 0) |
           (clip.z < -clip.w ? 16_u32 : 0) |
           (clip.z > clip.w ? 32_u32 : 0)
}

// Returns the edge function of `p` for the edge from `a` to `b`, positive inside.
private func edgeAt(a, b, p: S32x2)->s32 => (b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x)

// Places a triangle in the window, and tells what draws it.
private func classify(push: *const VisibilityRasterPush, work: *const RasterWork, triangle: u32)->RasterTriangle
{
    var result: RasterTriangle
    if triangle >= work.entry.triangles
    {
        return result
    }

    let draw  = ref work.draw
    let place = deref drawRecordAt(push.drawTable.descriptor, work.entry.instance)
    let frame = ref push.frameRecord[0]
    let wind  = frame.wind
    let local = draw.cornersOf(work.entry.firstIndex, triangle)
    var places: [3] F32x3
    for i in 3_u32
    {
        // As the vertex stage, whose depth must be the same.
        #[Swag.StrictFloat]
        {
            let bend  = windBend(wind, place.wind, place.model, local[i])
            let world = strictPlace(place.model, local[i] + bend.offset)
            places[i]       = world.xyz
            result.clips[i] = strictTransform(frame.viewProjection, world)
        }
    }

    let a = planesPast(result.clips[0])
    let b = planesPast(result.clips[1])
    let c = planesPast(result.clips[2])
    if (a & b & c) != 0
    {
        return result
    }

    if (a | b | c) != 0
    {
        result.kind = .Clipped
        return result
    }

    let half = cast(F32x2, cast(U32x2, [push.width, push.height])) * 0.5
    var projected: [3] F32x2
    for i in 3_u32
    {
        #[Swag.StrictFloat]
        {
            let clip    = result.clips[i]
            let inverse = 1 / clip.w
            let ndc     = clip.xy * inverse
            let window  = ndc * half + half
            projected[i]      = ndc
            result.snapped[i] = cast(S32x2, Swag.Shader.roundEven((window - 0.5) * cast(f32, SubpixelOne)))
            result.depths[i]  = clip.z * inverse * 0.5 + 0.5
        }
    }

    // The area is positive for the winding that the front face of Vulkan keeps. A mirrored draw winds the other way.
    let box = result.findPixels(push)
    let ab  = result.snapped[1] - result.snapped[0]
    let ac  = result.snapped[2] - result.snapped[0]
    result.isWide = Swag.max(box.x, box.y) > SmallSpan * SubpixelOne
    if result.isWide
    {
        // The hardware only needs the winding, which 32 bits cannot hold.
        let area = cast(s64, ab.x) * cast(s64, ac.y) - cast(s64, ab.y) * cast(s64, ac.x)
        result.area = area > 0 ? 1_s32 : area < 0 ? -1_s32 : 0
    }
    else
    {
        result.area = ab.x * ac.y - ab.y * ac.x
    }

    let flags = draw.flags
    result.isFront = flags & VisibilityDraw.Mirrored != 0 ? result.area < 0 : result.area > 0
    if result.area == 0 or
       result.first.x > result.last.x or
       result.first.y > result.last.y or
       (not result.isFront and flags & VisibilityDraw.DoubleSided == 0)
    {
        return result
    }

    if not result.isWide
    {
        // Snapping can give a line coverage although the triangle has no area.
        const Largest = 3.402823466e38_f32
        var area: f32
        #[Swag.StrictFloat]
        {
            let right = projected[1] - projected[0]
            let below = projected[2] - projected[0]
            area = right.x * below.y - right.y * below.x
        }

        let normal = Swag.vecCross(places[1] - places[0], places[2] - places[0])
        if area == 0 or not (Swag.abs(area) <= Largest) or not hasFiniteArea(normal)
        {
            return result
        }
    }

    let span = result.last - result.first + 1
    result.kind   = .Inside
    result.pixels = cast(u32, Swag.min(span.x * span.y, MostPixels))
    return result
}

// The coordinates of a map across a triangle, right for its perspective: both times one weight, then the weight, which change linearly
// on the screen.
private struct MaskPlane
{
    start, right, below: F32x3     // At the first pixel of the triangle, then the change to the next pixels.
}

private impl MaskPlane
{
    // Returns the first coordinates of the vertices across a triangle.
    func of(push: *const VisibilityRasterPush, work: *const RasterWork, triangle: *const RasterTriangle, index: u32)->MaskPlane
    {
        let size = cast(F32x2, cast(U32x2, [push.width, push.height]))
        let a    = triangle.clips[0]
        let b    = triangle.clips[1]
        let c    = triangle.clips[2]

        // The weights of the corners are zero on both rows of the clip positions seen from the pixel. Seen from a pixel of the triangle
        // the rows are small, so that their products keep their precision.
        let ndc      = (cast(F32x2, triangle.first) + 0.5) / size * 2 - 1
        let w: F32x3 = [a.w, b.w, c.w]
        let x        = cast(F32x3, [a.x, b.x, c.x]) - w * ndc.x
        let y        = cast(F32x3, [a.y, b.y, c.y]) - w * ndc.y
        let step     = 2 / size
        let uv       = work.draw.texCoordsOf(work.entry.firstIndex, index)
        return {weigh(uv, Swag.vecCross(x, y)), weigh(uv, Swag.vecCross(y, w) * step.x), weigh(uv, Swag.vecCross(w, x) * step.y)}
    }

    func weigh(uv: [3] F32x2, weights: F32x3)->F32x3
    {
        let sum = uv[0] * weights.x + uv[1] * weights.y + uv[2] * weights.z
        return [sum.x, sum.y, weights.x + weights.y + weights.z]
    }

    // Returns the coordinates that the transform of a map makes of these.
    mtd const mapped(row, next: F32x4)->MaskPlane
    {
        let sides: [3] F32x3 = [.start, .right, .below]
        var moved: [3] F32x3
        for i in 3
        {
            moved[i] = [Swag.vecDot(row.xyz, sides[i]), Swag.vecDot(next.xyz, sides[i]), sides[i].z]
        }

        return {moved[0], moved[1], moved[2]}
    }

    // Returns the coordinates at a pixel, counted from the first one of the triangle.
    mtd const at(pixel: S32x2)->F32x2
    {
        let place = cast(F32x2, pixel)
        let sum   = .start + .right * place.x + .below * place.y
        return sum.z != 0 ? sum.xy * (1 / sum.z) : splat2(0)
    }
}

// A map that the alpha test of a triangle reads.
private struct MaskMap
{
    maps:   U32x2     // Descriptors of its texture, zero for none, and of its sampler.
    plane:  MaskPlane
    dx, dy: F32x2     // Change of the coordinates across the current quad, for the level of the frame.
}

private impl MaskMap
{
    func of(material: *const MaterialConstants, map: SurfaceMap, plane: *const MaskPlane)->MaskMap
    {
        let slot = cast(u32, map)
        var result: MaskMap
        result.maps = material.maps[slot]
        if result.maps.x != 0
        {
            result.plane = plane.mapped(material.mappings[slot * 2], material.mappings[slot * 2 + 1])
        }

        return result
    }

    mtd enterQuad(quad: S32x2, finer: f32)
    {
        if .maps.x != 0
        {
            let corner = .plane.at(quad)
            .dx = (.plane.at(quad + cast(S32x2, [1, 0])) - corner) * finer
            .dy = (.plane.at(quad + cast(S32x2, [0, 1])) - corner) * finer
        }
    }

    mtd const texel(pixel: S32x2)->F32x4
    {
        return .maps.x != 0 ? Swag.Shader.sampleGradient(textureAt(.maps.x), samplerAt(.maps.y), .plane.at(pixel), .dx, .dy) : splat4(1)
    }
}

// The edges of a triangle, wound so that its inside is positive, and the depth across it.
private struct RasterEdges
{
    start, right, below: S32x3     // Edge functions at the first pixel, less one for an edge that does not own its samples, then their steps.
    bias:   S32x3
    depth:  f32       // At the first corner,
    slopes: F32x2     // and what it gains with the two other edge functions.
}

private impl RasterEdges
{
    // Returns zero for a top or a left edge, else -1.
    func biasOf(edge: S32x2)->s32 => edge.y < 0 or (edge.y == 0 and edge.x > 0) ? 0_s32 : -1

    func of(triangle: *const RasterTriangle)->RasterEdges
    {
        let isTurned = triangle.area < 0
        let a        = triangle.snapped[0]
        let b        = isTurned ? triangle.snapped[2] : triangle.snapped[1]
        let c        = isTurned ? triangle.snapped[1] : triangle.snapped[2]
        let zb       = isTurned ? triangle.depths[2] : triangle.depths[1]
        let zc       = isTurned ? triangle.depths[1] : triangle.depths[2]
        let origin   = triangle.first << SubpixelBits
        let ab       = b - a
        let bc       = c - b
        let ca       = a - c
        let inverse  = 1 / cast(f32, isTurned ? -triangle.area : triangle.area)
        var result: RasterEdges
        result.bias   = [biasOf(bc), biasOf(ca), biasOf(ab)]
        result.start  = cast(S32x3, [edgeAt(b, c, origin), edgeAt(c, a, origin), edgeAt(a, b, origin)]) + result.bias
        result.right  = -cast(S32x3, [bc.y, ca.y, ab.y]) << SubpixelBits
        result.below  = cast(S32x3, [bc.x, ca.x, ab.x]) << SubpixelBits
        result.depth  = triangle.depths[0]
        result.slopes = cast(F32x2, [zb - triangle.depths[0], zc - triangle.depths[0]]) * inverse
        return result
    }

    // Returns the depth of a pixel from its edge functions.
    mtd const depthAt(edges: S32x3)->f32
    {
        let sides = cast(F32x2, edges.yz - .bias.yz)
        return clamp(.depth + sides.x * .slopes.x + sides.y * .slopes.y, 0.0_f32, 1.0_f32)
    }
}

// Reports whether a pixel with these edge functions is inside.
private func covers(edges: S32x3)->bool => (edges.x | edges.y | edges.z) >= 0

// Keeps a surface at a pixel when it is the nearest one. Returns one when the depth test of the hardware would take it.
private func keepNearest(push: *const VisibilityRasterPush, x, y: s32, depth: f32, payload: u32)->u32
{
    // The far plane is the empty one.
    if not (depth < 1)
    {
        return 0
    }

    let texel = ref writableAt!{u64}(push.texels)[cast(u32, y) * push.width + cast(u32, x)]
    discard Swag.Shader.atomicMin(texel, (cast(u64, cast #bit (u32, depth)) << 32) | cast(u64, payload))
    return 1
}

// Draws an opaque triangle.
private func fillOpaque(push: *const VisibilityRasterPush, triangle: *const RasterTriangle, payload: u32)->u32
{
    let edges = RasterEdges.of(triangle)
    var row   = edges.start
    var drawn = 0_u32
    for y in triangle.first.y until triangle.last.y + 1
    {
        var pixel = row
        for x in triangle.first.x until triangle.last.x + 1
        {
            if covers(pixel)
            {
                drawn += keepNearest(push, x, y, edges.depthAt(pixel), payload)
            }

            pixel += edges.right
        }

        row += edges.below
    }

    return drawn
}

// Draws a triangle that a mask cuts, a quad at a time, for the gradients of its coordinates.
//
// The alpha is the one that the visibility pass tests: these draws have one set of coordinates and no color of vertices.
private func fillMasked(push: *const VisibilityRasterPush, work: *const RasterWork, triangle: *const RasterTriangle, index, payload: u32)->u32
{
    let material = ref push.materialTable[work.draw.material]
    let edges    = RasterEdges.of(triangle)
    let plane    = MaskPlane.of(push, work, triangle, index)
    let finer    = Swag.exp2(push.frameRecord[0].viewport.w)
    let alpha    = material.baseColor.w
    let cutoff   = material.dielectric.z
    let first    = triangle.first
    let size     = triangle.last - first
    var color    = MaskMap.of(material, .BaseColor, ref plane)
    var opacity  = MaskMap.of(material, .Opacity, ref plane)
    var drawn    = 0_u32

    // The quads start on even pixels.
    let odd   = first & 1
    let quads = (size + odd) / 2 + 1
    for row in quads.y
    {
        for column in quads.x
        {
            let quad    = cast(S32x2, [column, row]) * 2 - odd
            var isReady = false
            for lane in 4_s32
            {
                let x = quad.x + (lane & 1)
                let y = quad.y + (lane >> 1)
                if x < 0 or x > size.x or y < 0 or y > size.y
                {
                    continue
                }

                let pixel = edges.start + edges.right * x + edges.below * y
                if not covers(pixel)
                {
                    continue
                }

                // The first pixel that the triangle covers pays for the gradients.
                if not isReady
                {
                    color.enterQuad(quad, finer)
                    opacity.enterQuad(quad, finer)
                    isReady = true
                }

                if not (alpha * color.texel([x, y]).w * opacity.texel([x, y]).x < cutoff)
                {
                    drawn += keepNearest(push, first.x + x, first.y + y, edges.depthAt(pixel), payload)
                }
            }
        }
    }

    return drawn
}

// Appends a triangle of a chunk to the draw of its kind in the hardware tail.
private func appendTail(push: *const VisibilityRasterPush, kind, chunk, triangle: u32)
{
    let tail  = push.tail.items()
    let place = Swag.Shader.atomicAdd(ref tail[kind * 4], 3) / 3
    let entry = kind == 0 ? place : push.tailCapacity - 1 - place
    tail[VisibilityTailHeader + entry] = chunk * VisibilityChunkTriangles + triangle
}

// Appends a cluster to the list of its bucket in the mesh tail: its indexed arguments and its instance slot, from its place in the
// first list, where a cluster of the second one is too. A new task workgroup starts with each run of clusters that it can take.
private func appendMeshTail(push: *const VisibilityRasterPush, work: *const RasterWork)
{
    let bucket   = ref work.draw
    let tail     = push.tail.items()
    let culled   = bufferAt!{u32}(push.culled)
    let list     = bucket.meshTailList(push.tailCapacity, push.buckets)
    let place    = Swag.Shader.atomicAdd(ref tail[list + VisibilityDraw.MeshTailCount], 1)
    let capacity = bucket.capacity
    if place >= capacity
    {
        return
    }

    if place % VisibilityDraw.MeshTaskClusters == 0
    {
        discard Swag.Shader.atomicAdd(ref tail[list], 1)
    }

    let clusters = list + VisibilityDraw.MeshTailHeader
    let source   = bucket.commands + work.index * 5
    for word in 5_u32
    {
        tail[clusters + place * 5 + word] = culled[source + word]
    }

    tail[clusters + capacity * 5 + place] = culled[bucket.instance + work.index]
}

// Returns the place of the group in the dispatch, whose rows have `rowGroups` groups.
private func groupIndex(rowGroups: u32)->u32
{
    let id = Swag.Shader.workgroupId()
    return id.x + id.y * rowGroups
}

// Returns the place of the group among the chunks of the CPU draws, or among the ones of the buckets of a kind, and their count.
private func placeGroup(push: *const VisibilityRasterPush, kind: u32)->struct {group, count: u32}
{
    if push.bucketDispatch == 0
    {
        return {groupIndex(push.rowGroups), push.workCount}
    }

    return {groupIndex(bufferAt!{u32}(push.dispatch)[kind * 4]), push.tail[push.startsOf(kind) + push.buckets]}
}

// Finds the chunk of a CPU draw, or the instance or the cluster of a bucket, that a group rasterizes.
private func findWork(push: *const VisibilityRasterPush, kind, group: u32)->RasterWork
{
    if push.bucketDispatch == 0
    {
        let chunk = push.work[group]
        let draw  = deref push.draw(push.chunks[chunk])
        return {draw, {draw.instance, draw.firstIndex, draw.triangles}, chunk, (chunk - draw.firstChunk) * VisibilityChunkTriangles, 1, 0}
    }

    // The buckets share the groups of the dispatch, in their order.
    let starts = push.startsOf(kind)
    let tail   = push.tail.items()
    var low    = 0_u32
    var high   = push.buckets - 1
    while low < high
    {
        let middle = (low + high + 1) / 2
        if tail[starts + middle] <= group
        {
            low = middle
        }
        else
        {
            high = middle - 1
        }
    }

    // The entries of the instances of a second list follow the capacity of the first one. A cluster of a second list has its place in
    // the first one.
    let draw      = deref push.bucket(low)
    let isCluster = draw.commands != 0
    let groups    = draw.entryGroups()
    let relative  = group - tail[starts + low]
    let part      = relative % groups
    var index     = relative / groups
    if push.bucketDispatch == 2
    {
        index = isCluster ? bufferAt!{u32}(push.culled)[draw.secondList + index * 5 + 4] : draw.capacity + index
    }

    let chunks = draw.entryChunks()
    return {draw, draw.entry(index, push.culled), draw.firstChunk + index * chunks + part, part * VisibilityChunkTriangles, isCluster ? chunks : 1, index}
}

// Draws a chunk of 64 triangles, an invocation for each, or a streamed cluster, chunk by chunk.
//
// `Kind` is zero for the opaque chunks. It is one for the masked ones, which have the second draw of the hardware tail, the second
// dispatch of the buckets and the second half of the counters.
//
// One raster draws all the triangles in the view: the hardware when their boxes hold more than `smallPixels` pixel centers on average,
// because their edges then cross more pixels than this pass draws well. A cluster that the hardware takes goes to the mesh stages when
// its bucket has them, with its clipped triangles. Without them, its triangles join the tail of the vertex stage, as do the ones that
// cross a plane of the view, whatever the raster.
#[Swag.Shader.Compute(RasterInvocations)]
func rasterizeChunk!{Kind: u64}(push: VisibilityRasterPush)
{
    const Bin = cast(u32, Kind)
    let lane = Swag.Shader.localInvocationIndex()
    if lane == 0
    {
        ViewTriangles = 0
        ViewPixels    = 0
    }

    Swag.Shader.workgroupBarrier()
    let place = placeGroup(ref push, Bin)
    if place.group >= place.count
    {
        return
    }

    let work   = findWork(ref push, Bin, place.group)
    let counts = push.countedMaterial == 0xFFFFFFFF or work.draw.material == push.countedMaterial ? push.counters : 0
    let head   = classify(ref push, ref work, work.first + lane)
    var inView = head.kind == .Inside ? 1_u32 : 0
    var pixels = head.kind == .Inside ? head.pixels : 0
    for part in 1 until work.chunks
    {
        let other = classify(ref push, ref work, work.first + part * VisibilityChunkTriangles + lane)
        if part <= 2
        {
            other.save!{Kind}((part - 1) * VisibilityChunkTriangles + lane)
        }

        if other.kind == .Inside
        {
            inView += 1
            pixels += other.pixels
        }
    }

    if inView != 0
    {
        discard Swag.Shader.atomicAdd(ref ViewTriangles, inView)
        discard Swag.Shader.atomicAdd(ref ViewPixels, pixels)
    }

    Swag.Shader.workgroupBarrier()
    let isHardware = cast(u64, ViewPixels) > cast(u64, ViewTriangles) * cast(u64, push.smallPixels)
    let isMeshed   = isHardware and work.draw.meshTail != 0 and push.bucketDispatch != 0
    if lane == 0 and ViewTriangles != 0
    {
        countRaster(counts, Bin, isHardware ? CountHardwareClusters : CountComputeClusters, 1)
        if isMeshed
        {
            countRaster(counts, Bin, CountMeshClusters, 1)
            appendMeshTail(ref push, ref work)
        }
    }

    if isMeshed and ViewTriangles != 0
    {
        return
    }

    for part in work.chunks
    {
        let index    = work.first + part * VisibilityChunkTriangles + lane
        let chunk    = work.chunk + part
        let triangle = part == 0 ? head :
                       part <= 2 ? RasterTriangle.load!{Kind}((part - 1) * VisibilityChunkTriangles + lane, isHardware, ref push) :
                       classify(ref push, ref work, index)
        if triangle.kind == .Dropped
        {
            continue
        }

        if triangle.kind == .Clipped or isHardware or triangle.isWide
        {
            let reason = triangle.kind == .Clipped ? CountClippedTriangles : isHardware ? CountClusterTriangles : CountWideTriangles
            appendTail(ref push, Bin, chunk, lane)
            countRaster(counts, Bin, reason, 1)
            continue
        }

        let payload = visibilityPayload(chunk, lane, triangle.isFront)
        var drawn: u32
        if Kind != 0
        {
            drawn = fillMasked(ref push, ref work, ref triangle, index, payload)
        }
        else
        {
            drawn = fillOpaque(ref push, ref triangle, payload)
        }

        countRaster(counts, Bin, CountComputeTriangles, 1)
        countRaster(counts, Bin, CountComputePixels, drawn)
    }
}
