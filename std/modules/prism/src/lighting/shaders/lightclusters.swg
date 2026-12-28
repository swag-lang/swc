#global internal
#global namespace Shading

// Builds the lists of the clusters of a `LightGrid`, as its build on the CPU does.
//
// The CPU bounds each local light by a sphere and a plane in the space of the view, puts it into the slices of depth that it
// crosses, and clips it to a rectangle of tiles in each of them. These inputs follow the list of the indices in the light data.
// Three passes then fill the table of the clusters and the list:
//
// - `countClusterLights`: one invocation by cluster tests the lights of its slice whose rectangle holds its tile, and stores
//   how many of them reach its box.
// - `placeClusterLists`: one group turns the counts into the first entry of each cluster, in the order of the clusters.
// - `listClusterLights`: the invocations of the first pass make the same tests again, and write the indices.
//
// The lights of a cluster keep the order of the slice, which is that of their indices, as on the CPU, which tests the
// boxes with [[LightReach.holds]] too. Every product and every sum of it is rounded once, so both make the same lists.

struct LightClusterPush
{
    lightData:  u32     // Entry of the light data in the buffer table.
    inputWord:  u32     // Word of the light data where the build inputs start.
    boundCount: u32     // Local lights with a bound.
    shared:     u32     // Bit per slice with one list for all its tiles.
}

// The input of the build, from `inputWord`:
//
// - for each slice: its near and far depth, its first pair and its number of pairs;
// - for each slice: the bounds along X of each column of tiles, then those along Y of each row;
// - for each local light: the center and the radius of its sphere, its plane, zero for none, and its index;
// - for each pair: a local light and its rectangle of tiles, the first and last column and row by bytes.
const BoundWords         = 9_u32
private const EdgeWords  = 2_u32
private const PairWords  = 2_u32
private const SliceWords = 4_u32
private const SharedTile = 0x80000000_u32

private func floatAt(words: [*] const u32, index: u32)->f32 => cast #bit (f32, words[index])

// Tests the lights that can reach the cluster of this invocation, then counts them or lists them.
private func testCluster!{IsList: bool}(push: *const LightClusterPush)
{
    // The header has the tiles across and down and the slices in its third texel, and the first texels of the clusters and of the
    // indices in the fourth one.
    let words   = writableAt!{u32}(push.lightData)
    let tilesX  = words[8]
    let tilesY  = words[9]
    let slices  = words[10]
    let tiles   = tilesX * tilesY
    let cluster = Swag.Gpu.globalInvocationId().x
    if cluster >= tiles * slices
    {
        return
    }

    let slice = cluster / tiles
    let tile  = cluster - slice * tiles
    let x     = tile % tilesX
    let y     = tile / tilesX

    let sliceWord = push.inputWord + slice * SliceWords
    let near      = floatAt(words, sliceWord)
    let far       = floatAt(words, sliceWord + 1)
    var firstPair = words[sliceWord + 2]
    var pairCount = words[sliceWord + 3]

    let edges    = push.inputWord + slices * SliceWords
    let edgeWord = edges + slice * (tilesX + tilesY) * EdgeWords
    let minX     = floatAt(words, edgeWord + x * EdgeWords)
    let maxX     = floatAt(words, edgeWord + x * EdgeWords + 1)
    let minY     = floatAt(words, edgeWord + (tilesX + y) * EdgeWords)
    let maxY     = floatAt(words, edgeWord + (tilesX + y) * EdgeWords + 1)

    let boundsWord  = edges + slices * (tilesX + tilesY) * EdgeWords
    let pairsWord   = boundsWord + push.boundCount * BoundWords
    let clusterWord = words[14] * 4 + cluster * 2
    let entry       = IsList ? words[15] * 4 + words[clusterWord] : 0_u32
    if (push.shared & (1_u32 << slice)) != 0
    {
        if IsList
        {
            // All invocations of the slice write disjoint parts of its one list.
            var i = tile
            while i < pairCount
            {
                let bound = boundsWord + words[pairsWord + (firstPair + i) * PairWords] * BoundWords
                words[entry + i] = words[bound + 8]
                i += tiles
            }
        }
        else
        {
            words[clusterWord + 1] = pairCount | (tile == 0 ? 0_u32 : SharedTile)
        }

        return
    }

    // A sparse slice gives a first pair and a count for each bin of 8 by 8 tiles.
    if pairCount == 0xFFFFFFFF
    {
        let bin   = (y >> 3) * ((tilesX + 7) >> 3) + (x >> 3)
        let entry = pairsWord + (firstPair + bin) * PairWords
        firstPair = words[entry]
        pairCount = words[entry + 1]
    }

    var hits        = 0_u32
    for pair in firstPair until firstPair + pairCount
    {
        let rect = words[pairsWord + pair * PairWords + 1]
        if x < (rect & 0xFF) or
           x > ((rect >> 8) & 0xFF) or
           y < ((rect >> 16) & 0xFF) or
           y > (rect >> 24)
        {
            continue
        }

        let bound = boundsWord + words[pairsWord + pair * PairWords] * BoundWords
        if not LightReach.at(words, bound).holds([minX, minY, near], [maxX, maxY, far])
        {
            continue
        }

        if IsList
        {
            words[entry + hits] = words[bound + 8]
        }

        hits += 1
    }

    if not IsList
    {
        words[clusterWord + 1] = hits
    }
}

// What a local light can reach, in the space of the view.
struct LightReach
{
    center: F32x3     // Of its sphere.
    radius: f32
    plane:  F32x4     // Cuts the sphere of a light of one side; zero for none.
}

impl LightReach
{
    // Reads the reach at a word of the inputs.
    func at(words: [*] const u32, bound: u32)->LightReach
    {
        // The plane is read with the sphere, which costs less than to wait a second time.
        return {[floatAt(words, bound), floatAt(words, bound + 1), floatAt(words, bound + 2)], floatAt(words, bound + 3),
                [floatAt(words, bound + 4), floatAt(words, bound + 5), floatAt(words, bound + 6), floatAt(words, bound + 7)]}
    }

    // Reports whether the light reaches a box.
    #[Swag.StrictFloat]
    mtd const holds(low, high: F32x3)->bool
    {
        // The distance from the center of the sphere to the box.
        let away = Swag.max(Swag.max(low - .center, .center - high), 0.0_f32)
        if away.x * away.x + away.y * away.y + away.z * away.z > .radius * .radius
        {
            return false
        }

        // The corner of the box farthest along the normal of the plane is behind it.
        if Swag.vecAll(.plane == 0.0_f32)
        {
            return true
        }

        let corner = Swag.vecSelect(.plane.xyz > 0.0_f32, high, low) * .plane.xyz
        return corner.x + corner.y + corner.z + .plane.w >= 0
    }
}

// Counts the lights of each cluster.
#[Swag.Shader(.Compute), Swag.Workgroup(64)]
func countClusterLights(push: LightClusterPush)
{
    testCluster!{false}(ref push)
}

// Writes the indices of the lights of each cluster.
#[Swag.Shader(.Compute), Swag.Workgroup(64)]
func listClusterLights(push: LightClusterPush)
{
    testCluster!{true}(ref push)
}

private const PlaceGroup = 256_u32
private groupshared var ClusterRuns: [PlaceGroup] u32

// Gives each cluster its first entry in the list.
#[Swag.Shader(.Compute), Swag.Workgroup(PlaceGroup)]
func placeClusterLists(push: LightClusterPush)
{
    let words    = writableAt!{u32}(push.lightData)
    let total    = words[8] * words[9] * words[10]
    let clusters = words[14] * 4
    let lane     = Swag.Gpu.localInvocationId().x
    let share    = (total + PlaceGroup - 1) / PlaceGroup
    let first    = Swag.min(lane * share, total)
    let end      = Swag.min(first + share, total)
    var sum      = 0_u32
    for cluster in first until end
    {
        let count = words[clusters + cluster * 2 + 1]
        sum += (count & SharedTile) == 0 ? count : 0_u32
    }

    ClusterRuns[lane] = sum
    Swag.Gpu.workgroupBarrier()
    if lane == 0
    {
        var start = 0_u32
        for i in PlaceGroup
        {
            let count = ClusterRuns[i]
            ClusterRuns[i] = start
            start += count
        }
    }

    Swag.Gpu.workgroupBarrier()
    var start = ClusterRuns[lane]
    for cluster in first until end
    {
        let at     = clusters + cluster * 2
        let marked = words[at + 1]
        let count  = marked & ~SharedTile
        if marked != count
        {
            // Only the first tile contributed to the scan. Its list ends at this prefix.
            words[at]     = start - count
            words[at + 1] = count
        }
        else
        {
            words[at] = start
            start += count
        }
    }
}
