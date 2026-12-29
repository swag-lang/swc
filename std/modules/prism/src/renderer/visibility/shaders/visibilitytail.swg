#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

// The hardware tail of a software-rasterized visibility buffer: the triangles that [[rasterizeChunk]] left to the hardware.

// The push constants of the tail.
struct VisibilityTailPush
{
    frame:         ConstElements!{FrameConstants}     // Buffer table entry of the frame record,
    drawTable:     ConstElements!{DrawConstants}      // of the draw records,
    draws:         u32                                // of the draws of the visibility pass,
    chunks:        u32                                // of the draw position of each chunk
    tail:          ConstElements!{u32}                // and of the tail.
    culledIds:     u32                                // CPU draws, after which come the bucket records.
    culled:        u32                                // Buffer table entry of the culled buffer.
    buckets:       u32                                // Bucket records.
    bucketChunk:   u32                                // First chunk of the buckets.
    entries:       u32                                // Entries of the first lists.
    materialTable: u32                                // Buffer table entry of the material records, whose alpha the masked triangles test.
    capacity:      u32                                // Triangles that the tail holds, the masked ones from the last entry down.
}

#assert(#sizeof(VisibilityTailPush) == 48)

struct VisibilityTailVertex!{IsMasked: bool}
{
    #[Swag.Shader.StrictPosition]
    position: F32x4

    #[Swag.Shader.Flat(0)]
    draw:     u32     // Its position in the visibility pass, or the identifier of an instance or a cluster of a bucket.
    triangle: u32     // In the draw, the instance or the cluster.
    flags:    u32     // Of the draw.

    #static if IsMasked
    {
        material: u32

        #[Swag.Shader.Smooth(4)]
        texCoord: F32x2
    }
}

// Places a corner of a triangle of the tail where the visibility pass places it.
#[Swag.Shader.Vertex]
func placeTail!{IsMasked: bool}(given: VisibilityTailPush)->VisibilityTailVertex!{IsMasked}
{
    let push   = ref given
    let vertex = Swag.Shader.vertexIndex()
    let place  = vertex / 3
    let slot   = IsMasked ? push.capacity - 1 - place : place
    let tailed = push.tail[VisibilityTailHeader + slot]
    let chunk  = tailed / VisibilityChunkTriangles
    let local  = tailed % VisibilityChunkTriangles
    let chunks = VisibilityChunks{push.chunks, push.draws, push.culledIds, push.bucketChunk, push.buckets, push.entries}
    var result: #returntype
    var draw:   VisibilityDraw
    var entry:  VisibilityEntry
    if chunk >= push.bucketChunk
    {
        draw = deref chunks.draw(push.culledIds + chunks.bucketOf(chunk))
        let per      = draw.entryChunks()
        let relative = chunk - draw.firstChunk
        let index    = relative / per
        entry           = draw.entry(index, push.culled)
        result.draw     = push.culledIds + draw.identifier(index, push.entries)
        result.triangle = (relative % per) * VisibilityChunkTriangles + local
    }
    else
    {
        result.draw     = bufferAt!{u32}(push.chunks)[chunk]
        draw            = deref chunks.draw(result.draw)
        entry           = {draw.instance, draw.firstIndex, draw.triangles}
        result.triangle = (chunk - draw.firstChunk) * VisibilityChunkTriangles + local
    }

    let corner = draw.cornerOf(entry.firstIndex, result.triangle * 3 + vertex % 3)
    result.flags = draw.flags
    #static if IsMasked
    {
        result.material = draw.material
        result.texCoord = corner.texCoord
    }

    let record = deref drawRecordAt(push.drawTable.descriptor, entry.instance)
    let frame  = ref push.frame[0]
    let wind   = frame.wind
    #[Swag.StrictFloat]
    {
        let bend  = windBend(wind, record.wind, record.model, corner.position)
        let world = strictPlace(record.model, corner.position + bend.offset)
        result.position = strictTransform(frame.viewProjection, world)
    }

    return result
}

// Stores the draw and the triangle as the visibility pass does.
//
// The tail draws both faces of its triangles: those that their draws would cull go, and so do the pixels that the mask of a material
// cuts, which it reads as the visibility pass does. These draws have one set of coordinates and no color of vertices.
#[Swag.Shader.Fragment]
func identifyTail!{IsMasked: bool}(input: VisibilityTailVertex!{IsMasked}, given: VisibilityTailPush)->U32x2
{
    let push    = ref given
    let isFront = Swag.Shader.isFrontFacing() != (input.flags & VisibilityDraw.Mirrored != 0)
    if not isFront and input.flags & VisibilityDraw.DoubleSided == 0
    {
        Swag.Shader.discardFragment()
    }

    #static if IsMasked
    {
        let material = ref bufferAt!{MaterialConstants}(push.materialTable)[input.material]
        let at       = input.texCoord
        let reader   = MaterialReader{{0}, {SurfaceOptions.Fallback}, material, push.materialTable, push.frame[0].viewport.w, [at, at, at, at], splat4(1)}
        if reader.baseColor().w < reader.alphaCutoff()
        {
            Swag.Shader.discardFragment()
        }
    }

    return [((input.draw + 1) << 1) | (isFront ? 1_u32 : 0), input.triangle]
}
