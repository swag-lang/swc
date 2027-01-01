#global internal
#global namespace Shading

// Classification of the pixels of the visibility buffer by resolve permutation, for [[Prism.VisibilityTiles]].

// The push constants of the three passes.
struct VisibilityTilePush
{
    target:      u32     // Visibility texture.
    texels:      ConstElements!{U32x2}     // Descriptors of the 64-bit visibility buffer, zero without software rasterization,
    chunks:      u32     // and of the draw position of each of its chunks.
    width:       u32
    height:      u32
    bucketChunk: u32                     // First chunk of the buckets.
    draws:       u32                     // Descriptor of the draws of the visibility pass.
    cpuDraws:    u32                     // CPU draws, after which the bucket records follow.
    culled:      ConstElements!{u32}     // Descriptors of the culled buffer,
    blocks:      ConstElements!{u32}     // and of the bucket of each block of identifiers.
    entries:     u32                     // Entries of the first lists.
    buckets:     u32
    decoded:     u32                  // Descriptor of the decoded pixels,
    masks:       u32                  // of the permutation masks of the tiles,
    lists:       Elements!{u32}       // of the tiles of each permutation,
    arguments:   u32                  // and of the indirect draw of each permutation.
    tilesPerRow: u32
    tiles:       u32
    maskWords:   u32     // Words of the mask of a tile.
    groups:      u32     // Resolve permutations.
    counters:    Elements!{u32}     // Descriptor of the counters of the classification, zero for none.
    packedBits:  u32                 // Width of the permutation and face bits, zero for wide records.
    lightingGroup: u32               // One-based list shared by recorded surfaces, zero for none.
}

private impl VisibilityTilePush
{
    mtd const draw(position: u32)->*const VisibilityDraw => ref bufferAt!{VisibilityDraw}(.draws)[position]

    mtd const isInView(pixel: U32x2)->bool => pixel.x < .width and pixel.y < .height

    // Adds a pixel to a counter, when the frame counts.
    mtd const count(counter: u32)
    {
        if .counters.exists()
        {
            discard Swag.Shader.atomicAdd(ref .counters[counter], 1)
        }
    }
}

const VisibilityTileInvocations = 64_u32

// Identifiers of one block of the lookup of their bucket.
const VisibilityLookupBlock = 64_u32

// Words of the counters.
private const CountResolved = 0_u32
private const CountForward  = 1_u32
private const CountRejected = 2_u32
private const CountWords    = 3_u32

// Empties the permutation masks of the tiles, and sets the indirect draw of each permutation: six vertices, no tile yet.
//
// When the frame counts, it also empties the counters.
#[Swag.Shader.Compute(VisibilityTileInvocations)]
func clearVisibilityTiles(push: VisibilityTilePush)
{
    let word = Swag.Shader.globalInvocationId().x
    if word < push.tiles * push.maskWords
    {
        writableAt!{u32}(push.masks)[word] = 0
    }

    if word < CountWords and push.counters.exists()
    {
        push.counters[word] = 0
    }

    if word < push.groups
    {
        writableAt!{U32x4}(push.arguments)[word] = [6, 0, 0, 0]
    }
}

// Returns the bucket that holds an identifier of the first lists, or `VisibilityEmpty`.
//
// The table of blocks gives the bucket of the first identifier of each block, from which the search walks the few buckets that
// start in the block.
private func bucketOfEntry(push: *const VisibilityTilePush, listed: u32)->u32
{
    if listed >= push.entries or push.buckets == 0
    {
        return VisibilityEmpty
    }

    var bucket = push.blocks[listed / VisibilityLookupBlock]
    if bucket >= push.buckets
    {
        return VisibilityEmpty
    }

    while bucket + 1 < push.buckets and push.draw(push.cpuDraws + bucket + 1).firstEntry <= listed
    {
        bucket += 1
    }

    return bucket
}

// One workgroup owns a whole tile. Combine common permutations in shared memory. Unusually large material sets retain the direct
// path beyond the first 2048 groups.
private groupshared var TileMask: [VisibilityTileInvocations] u32

// Marks a permutation in the workgroup mask, or directly in the global mask beyond it.
private func markVisibilityGroup(push: *const VisibilityTilePush, group: u32)
{
    let word = (group - 1) / 32
    let bit = 1_u32 << ((group - 1) % 32)
    if word < VisibilityTileInvocations
    {
        discard Swag.Shader.atomicOr(ref TileMask[word], bit)
    }
    else
    {
        let corner = Swag.Shader.workgroupId()
        let tile = corner.y * push.tilesPerRow + corner.x
        discard Swag.Shader.atomicOr(ref writableAt!{u32}(push.masks)[tile * push.maskWords + word], bit)
    }
}

// Returns what the resolves read of a pixel, and marks its permutation in the mask of its tile.
private func classifyPixel(push: *const VisibilityTilePush, pixel: U32x2, place: u32)->U32x4
{
    var texel: VisibilityTexel
    var isStored = false
    if push.texels.exists()
    {
        let stored = push.texels[place]

        // A chunk past those of the CPU draws without a bucket names nothing.
        if stored.y == VisibilityEmpty or
           stored.x != VisibilityCulled and
           push.buckets == 0 and
           (stored.x >> 7) >= push.bucketChunk
        {
            return [0, 0, 0, 0]
        }

        if stored.x != VisibilityCulled
        {
            let chunks = VisibilityChunks{push.chunks, push.draws, push.cpuDraws, push.bucketChunk, push.buckets, push.entries}
            texel    = chunks.texel(stored.x)
            isStored = true
        }
    }

    if not isStored
    {
        let stored = Swag.Shader.fetch(Swag.Shader.texture2DInteger(TableSet, TextureTable, push.target), cast(S32x2, pixel)).xy
        if stored.x == 0
        {
            return [0, 0, 0, 0]
        }

        texel = {(stored.x >> 1) - 1, stored.y, stored.x & 1}
    }

    // The identifiers past the CPU draws name the entries of the buckets. The second lists of occlusion repeat the identifiers of
    // the first ones, past their entries.
    let isCulled = texel.position >= push.cpuDraws
    var record   = texel.position
    var listed   = texel.position - #wrap push.cpuDraws
    let isSecond = isCulled and listed >= push.entries
    if isCulled
    {
        listed = isSecond ? listed - push.entries : listed
        let bucket = bucketOfEntry(push, listed)
        if bucket == VisibilityEmpty
        {
            push.count(CountRejected)
            return [0, 0, 0, 0]
        }

        record = push.cpuDraws + bucket
    }

    // Read at once, not field by field after each condition. A record whose permutation passes the resolve groups would set a bit
    // past the mask of the tile.
    let draw  = deref push.draw(record)
    let index = listed - #wrap draw.firstEntry
    let group = draw.group
    if isCulled and (index >= draw.capacity or isSecond and (draw.commands != 0 or draw.secondList == 0)) or group > push.groups
    {
        push.count(CountRejected)
        return [0, 0, 0, 0]
    }

    push.count(group != 0 ? CountResolved : CountForward)
    if group == 0
    {
        return [0, 0, 0, 0]
    }

    markVisibilityGroup(push, group)
    if draw.flags & VisibilityDraw.StoredSurface and push.lightingGroup != 0
    {
        markVisibilityGroup(push, push.lightingGroup)
    }

    var instance   = draw.instance
    var firstIndex = draw.firstIndex
    if isCulled
    {
        let culled = push.culled.items()
        instance   = culled[(isSecond ? draw.secondList : draw.instance) + index]
        firstIndex = draw.commands != 0 ? culled[draw.commands + index * 5 + 3] : draw.firstIndex
    }

    return [record, instance, firstIndex + texel.triangle * 3, (group << 1) | texel.face]
}

// Decodes the surface of each pixel of a tile once, and marks the permutations of the tile.
//
// The surface comes from the 64-bit buffer of a software-rasterized frame unless that buffer names the visibility texture, and
// from the visibility texture otherwise. The identifiers past the CPU draws name the instances and clusters of the buckets.
#[Swag.Shader.Compute(8, 8)]
func classifyVisibilityTile(push: VisibilityTilePush)
{
    let word = Swag.Shader.localInvocationIndex()
    TileMask[word] = 0
    Swag.Shader.workgroupBarrier()
    let pixel = Swag.Shader.globalInvocationId().xy
    if push.isInView(pixel)
    {
        let index = pixel.y * push.width + pixel.x
        let seen  = classifyPixel(ref push, pixel, index)
        if push.packedBits != 0
        {
            let key = (seen.x << push.packedBits) | seen.w
            writableAt!{PackedVisibilityPixel}(push.decoded)[index] = {key, seen.y, seen.z}
        }
        else
        {
            writableAt!{U32x4}(push.decoded)[index] = seen
        }
    }

    Swag.Shader.workgroupBarrier()
    if word < push.maskWords
    {
        let place = Swag.Shader.workgroupId()
        writableAt!{u32}(push.masks)[(place.y * push.tilesPerRow + place.x) * push.maskWords + word] = TileMask[word]
    }
}

// Appends each tile to the list of each permutation of its mask, as one more instance of the draw of that permutation.
#[Swag.Shader.Compute(VisibilityTileInvocations)]
func listVisibilityTiles(push: VisibilityTilePush)
{
    let tile = Swag.Shader.globalInvocationId().x
    if tile >= push.tiles
    {
        return
    }

    for word in push.maskWords
    {
        var bits = bufferAt!{u32}(push.masks)[tile * push.maskWords + word]
        while bits != 0
        {
            let group = word * 32 + Swag.trailingZeros(bits)
            bits &= bits - 1
            let place = Swag.Shader.atomicAdd(ref writableAt!{u32}(push.arguments)[group * 4 + 1], 1)
            push.lists[group * push.tiles + place] = tile
        }
    }
}
