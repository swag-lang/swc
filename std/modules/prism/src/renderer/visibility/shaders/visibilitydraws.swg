#global internal
#global namespace Shading

// What the passes of the visibility buffer read of one draw of the visibility pass, by its position in the frame's opaque
// draws, then of each bucket of the instances culled on the GPU.
struct VisibilityDraw
{
    instance:    u32     // Draw record of its instance; for a bucket, the word of the culled buffer where the slots of its instances or clusters start.
    material:    u32     // Material record.
    vertices:    u32     // Descriptor of the first vertex stream; for a bucket of clusters, of the words of its chunk of the page pool.
    indices:     u32     // Descriptor of the indices.
    extras:      u32     // Descriptor of the second vertex stream, zero for none.
    extraStride: u32     // Floats per vertex of the second stream.
    group:       u32     // Resolve permutation that shades it, from one; zero when the forward pass does.
    firstChunk:  u32     // First chunk of its triangles in a software-rasterized frame; for a bucket, of the triangles of its first instance or cluster.
    triangles:   u32     // Triangles of its primitive, for a draw the resolve shades; for a bucket of clusters, the most of a cluster.
    flags:       u32     // `Mirrored`, `DoubleSided`, `Software`, `Second` and `Masked`.
    firstEntry:  u32     // Of a bucket, the first identifier of its instances or clusters past the CPU draws.
    commands:    u32     // Of a bucket of clusters, the word of the culled buffer where the indirect arguments of its draws start; zero otherwise.
    live:        u32     // Of a bucket, the word of the culled buffer that counts the instances or clusters of its first list.
    capacity:    u32     // Of a bucket, the most instances or clusters a list of it holds.
    secondLive:  u32     // Of a bucket whose second list is rasterized in software, the word that counts that list,
    secondList:  u32     // and the word where the slots of its instances, or the arguments of its clusters' draws, start.
    firstIndex:  u32     // First index of its triangles in `indices`: that of the level of detail it draws, zero for the buffers of its primitive.
    meshTail:    u32     // Of a bucket of clusters rasterized in software whose large clusters the mesh stages draw, the word of the mesh tail where its list starts, past the first; zero for none.
    unused:      [2] u32
}

// Triangles of one chunk. The payload of a texel of the 64-bit visibility buffer is the chunk, the triangle in the chunk, then
// the face seen, in 25, 6 and 1 bits.
const VisibilityChunkTriangles = 64_u32

// Depth and payload of a texel without a surface. The payload of the last chunk's last triangle seen from the back, which no
// chunk takes, names the surface that the visibility texture holds at the pixel: an instance culled on the GPU, which keeps the
// hardware.
const VisibilityEmpty  = 0xFFFFFFFF_u32
const VisibilityCulled = 0xFFFFFFFE_u32

impl VisibilityDraw
{
    const Mirrored    = 1_u32      // Front faces wind clockwise on screen.
    const DoubleSided = 2_u32      // Back faces are drawn.
    const Software    = 4_u32      // A bucket whose first list the software rasterization draws,
    const Second      = 8_u32      // and whose second list of occlusion it draws too.
    const Masked      = 16_u32     // Its material tests its alpha against a cutoff.
    const StoredSurface = 32_u32   // Its material is recorded for the shared lighting pass.
    const NormalMap     = 64_u32   // The resolve's shading key uses a normal map.

    // Returns the chunks of each instance or cluster of a bucket.
    mtd const entryChunks()->u32 => (.triangles + VisibilityChunkTriangles - 1) / VisibilityChunkTriangles

    // Returns the identifier past the CPU draws of entry `index` of the chunks of a bucket, when the first lists hold `entries`
    // entries.
    mtd const identifier(index, entries: u32)->u32
    {
        return .commands == 0 and index >= .capacity ? entries + .firstEntry + index - .capacity : .firstEntry + index
    }
}

// A vertex of the first stream of a mesh, by rows: a driver reads each one at once, and where the descriptor differs between the
// invocations, it looks for the descriptor again at each read.
struct StreamVertex
{
    first:   F32x4     // Position, then the first axis of the normal.
    second:  F32x4     // The other axes of the normal, then the first texture coordinates.
    tangent: F32x4
}

impl StreamVertex
{
    mtd const position()->F32x3 => .first.xyz
    mtd const normal()->F32x3   => [.first.w, .second.x, .second.y]
    mtd const texCoord()->F32x2 => .second.zw
}

// A decoded pixel when the wide array would exceed the storage binding limit.
struct PackedVisibilityPixel
{
    key:        u32     // Draw record above the permutation and face bits.
    instance:   u32
    firstIndex: u32
}

// What a texel of the visibility buffer names.
struct VisibilityTexel
{
    position: u32     // The draw, as its position in the visibility pass, or the identifier of an instance or cluster of a bucket.
    triangle: u32     // The triangle in the draw, or in the instance or cluster.
    face:     u32     // One when it shows its front.
}

// Where the passes find the draws, and how the chunks name them.
struct VisibilityChunks
{
    chunks:      u32     // Descriptors of the draw of each chunk
    draws:       u32     // and of the draws, then the buckets.
    cpuDraws:    u32     // Draws before the buckets.
    bucketChunk: u32     // First chunk of the buckets.
    buckets:     u32
    entries:     u32     // Entries of the first lists.
}

impl VisibilityChunks
{
    mtd const draw(position: u32)->*const VisibilityDraw => ref bufferAt!{VisibilityDraw}(.draws)[position]

    // Returns the bucket of chunk `chunk`, past the chunks of the CPU draws.
    //
    // The chunks of the buckets follow each other, in the order of the buckets, those of each entry together.
    mtd const bucketOf(chunk: u32)->u32
    {
        var low  = 0_u32
        var high = .buckets - 1
        while low < high
        {
            let middle = (low + high + 1) / 2
            if .draw(.cpuDraws + middle).firstChunk <= chunk
            {
                low = middle
            }
            else
            {
                high = middle - 1
            }
        }

        return low
    }

    // Decodes a payload.
    mtd const texel(payload: u32)->VisibilityTexel
    {
        let chunk = payload >> 7
        let local = (payload >> 1) & (VisibilityChunkTriangles - 1)
        var result: VisibilityTexel
        result.face = payload & 1
        if chunk >= .bucketChunk
        {
            let bucket   = deref .draw(.cpuDraws + .bucketOf(chunk))
            let per      = bucket.entryChunks()
            let relative = chunk - bucket.firstChunk
            result.position = .cpuDraws + bucket.identifier(relative / per, .entries)
            result.triangle = (relative % per) * VisibilityChunkTriangles + local
            return result
        }

        result.position = bufferAt!{u32}(.chunks)[chunk]
        result.triangle = (chunk - .draw(result.position).firstChunk) * VisibilityChunkTriangles + local
        return result
    }
}
