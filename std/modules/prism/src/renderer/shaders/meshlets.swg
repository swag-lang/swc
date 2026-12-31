#global internal
#global namespace Shading

// The task and mesh stages of the clusters, which take the place of the vertex stage in every pass that draws them: the depth prepass,
// the visibility pass, the G-buffer pass, the opaque pass and the shadows. So all find the same depths.
//
// A run of clusters is one draw, of a task workgroup for each `TaskClusters` of them. Each invocation of a task tests one cluster, then
// gives its meshlets to the meshes. A run is either a part of the table of the clusters of the frame, or a bucket of the GPU cut, which
// has tested its clusters already.

const TaskClusters     = 32_u32
const MeshletTriangles = 64_u32
const MeshletVertices  = 192_u32
const ClusterMeshlets  = 3_u32

// The push constants of a run.
struct MeshletPush
{
    forward: ForwardPush

    // Buffer table entry of the clusters of the frame, first record of the run, its length, then the entry of the counters. For a
    // bucket of the GPU cut: entry of the cut buffer, word of its indexed arguments, its capacity, then the word of its count.
    clusters: U32x4

    // For a bucket of the GPU cut, the entries of the vertices, of the indices and of the second stream of its chunk, then the floats of
    // each vertex of the second stream. Zero otherwise.
    cut: U32x4

    // Descriptors of the depth pyramid that hides clusters of the frame, its levels, then the width and the height of the depth that it
    // reduces, 16 bits each. For a shadow bucket of the GPU cut: entry of the lists of the virtual pages, then the word of the one of the
    // run; or one and zero, to test the box of each packed page.
    occlusion: U32x4
}

#assert(#sizeof(MeshletPush) == 96)

// A cluster of a run.
struct MeshCluster
{
    instance:    u32     // Draw record.
    vertices:    u32     // Buffer table entries of the first vertex stream,
    indices:     u32     // of the indices
    extras:      u32     // and of the second vertex stream. For a packed page, the first one is that of the words of its chunk.
    firstIndex:  u32     // Or the corner address of a packed page.
    triangles:   u32
    extraFloats: u32     // Of each vertex of the second stream.
    unused:      u32
    center:      F32x4     // Center of its box in the mesh.
    extent:      F32x4     // Half edges of the box, negative when it has none: never culled.
    cone:        F32x4     // Axis of the normals of its triangles, then the sine of their widest angle from it. A zero axis for none.
}

#assert(#sizeof(MeshCluster) == 80)

// The meshlets that a task workgroup starts: the record of the cluster over two bits, then the meshlet in the cluster.
struct MeshletTasks
{
    meshlets: [TaskClusters * ClusterMeshlets] u32
}

// What a test finds about a cluster, as the counters of the frame count them.
private const ClusterLaunched  = 0_u32
private const ClusterOutside   = 1_u32
private const ClusterBackFaces = 2_u32
private const ClusterHidden    = 3_u32

private groupshared var TaskMeshlets: [TaskClusters] u32
private groupshared var TaskTotal:    u32
private groupshared var TaskCounts:   [4] u32

// Smallest and largest vertices that the triangles of a meshlet name.
private groupshared var LowestVertex, HighestVertex: u32

impl MeshletPush
{
    mtd const isCut()->bool         => .cut.x != 0
    mtd const cutWord(at: u32)->u32 => bufferAt!{u32}(.clusters.x)[at]
    mtd const drawOf(instance: u32)->*const DrawConstants => drawRecordAt(.forward.drawTable, instance)

    // Returns the clusters that the run draws.
    mtd const length()->u32 => .isCut() ? Swag.min(.cutWord(.clusters.w), .clusters.z) : .clusters.z

    // Returns a cluster: a record of the table of the frame, or a draw of a bucket of the GPU cut, from its indexed arguments.
    mtd const cluster(record: u32)->MeshCluster
    {
        if not .isCut()
        {
            return bufferAt!{MeshCluster}(.clusters.x)[record]
        }

        let arguments = .clusters.y + record * 5
        var result: #returntype
        result.instance    = .cutWord(.forward.draw + record)
        result.vertices    = .cut.x
        result.indices     = .cut.y
        result.extras      = .cut.z
        result.firstIndex  = .cutWord(arguments + 3)
        result.triangles   = .cutWord(arguments) / 3
        result.extraFloats = .cut.w
        result.extent      = splat4(-1)
        return result
    }

    // Returns what the mesh stage draws a cluster with. An indexed draw of the cut names it by its place in the first list.
    private mtd const drawFor!{Key: u64, Options: u64}(cluster: *const MeshCluster, record: u32)->SurfaceDraw
    {
        let options = SurfaceOptions{Options}
        var result: #returntype
        result.instance = cluster.instance
        if options.hasIdentity({Key})
        {
            result.visibility = .isCut() ? .forward.visibilityDraw + .cutWord(.clusters.y + record * 5 + 4) : record
        }

        if options.isShadow()
        {
            result.casterOffset = .forward.casterOffset
            if .forward.casterOffset < 0 and .isCut()
            {
                result.casterOffset = cast #bit (f32, .cutWord(.forward.draw + cast(u32, -.forward.casterOffset) + record))
            }
        }

        return result
    }

    // Reports whether the box of a cluster can reach the view.
    private mtd const isVisible(cluster: *const MeshCluster)->bool
    {
        let draw   = .drawOf(cluster.instance)
        let model  = draw.model
        let frame  = frameAt(.forward.frame)
        let center = transform(frame.viewProjection, transform(model, withAlpha(cluster.center.xyz, 1)))
        var sides: [3] F32x4
        for i in 3
        {
            sides[i] = transform(frame.viewProjection, withAlpha(model[i].xyz, 0))
        }

        // Half the size of the box along W plus and less each other axis of clip space.
        let extent = cluster.extent.xyz + deformationReach(draw.wind, draw.normals[0])
        for axis in 3
        {
            let along: F32x3 = [sides[0][axis], sides[1][axis], sides[2][axis]]
            let far:   F32x3 = [sides[0].w, sides[1].w, sides[2].w]
            if center.w + center[axis] + Swag.vecDot(Swag.abs(far + along), extent) < 0 or
               center.w - center[axis] + Swag.vecDot(Swag.abs(far - along), extent) < 0
            {
                return false
            }
        }

        return true
    }

    // Reports whether every triangle of a cluster faces away from the camera, so that a pass that culls the back faces draws none of it.
    //
    // It is the test of the normal cone of Meshoptimizer on the sphere around the box, in the space of the mesh, where an affine
    // transform, even a mirror, keeps the side of a plane that each point lies on. An orthographic view has one direction.
    private mtd const isBackFacing(cluster: *const MeshCluster)->bool
    {
        if Swag.vecDot(cluster.cone.xyz, cluster.cone.xyz) < 0.5
        {
            return false
        }

        // The rows of the inverse of the model are the cross products of its columns, by its determinant.
        let draw = .drawOf(cluster.instance)
        if draw.normals[0].w == 0 or deformationReach(draw.wind, draw.normals[0]) > 0
        {
            return false
        }

        let frame       = frameAt(.forward.frame)
        let a           = draw.model[0].xyz
        let b           = draw.model[1].xyz
        let c           = draw.model[2].xyz
        let u           = Swag.vecCross(b, c)
        let v           = Swag.vecCross(c, a)
        let w           = Swag.vecCross(a, b)
        let determinant = Swag.vecDot(a, u)
        let isOrtho     = frame.viewProjection[0].w == 0 and
                          frame.viewProjection[1].w == 0 and
                          frame.viewProjection[2].w == 0
        let ray       = isOrtho ? frame.inverseViewProjection[2].xyz : frame.cameraPosition.xyz - draw.model[3].xyz
        let local     = cast(F32x3, [Swag.vecDot(u, ray), Swag.vecDot(v, ray), Swag.vecDot(w, ray)]) / determinant
        let toCluster = isOrtho ? local : cluster.center.xyz - local
        let radius    = isOrtho ? 0_f32 : Swag.sqrt(Swag.vecDot(cluster.extent.xyz, cluster.extent.xyz))

        // A margin for the rounding of the transforms.
        let distance = Swag.sqrt(Swag.vecDot(toCluster, toCluster))
        return Swag.vecDot(toCluster, cluster.cone.xyz) >= cluster.cone.w * distance + radius + 1e-4 * distance
    }

    // Reports whether the box of a cluster is wholly behind the depth pyramid, as the second phase of the GPU cut decides.
    private mtd const isHidden(cluster: *const MeshCluster)->bool
    {
        if .occlusion.z == 0
        {
            return false
        }

        let draw   = .drawOf(cluster.instance)
        let model  = draw.model
        let frame  = frameAt(.forward.frame)
        let center = transform(frame.viewProjection, transform(model, withAlpha(cluster.center.xyz, 1)))
        var sides: [3] F32x4
        for i in 3
        {
            sides[i] = transform(frame.viewProjection, withAlpha(model[i].xyz * (cluster.extent[i] + deformationReach(draw.wind, draw.normals[0])), 0))
        }

        var box = ProjectedBox{low: splat2(1), high: splat2(-1), nearest: 1}
        for corner in 8_u32
        {
            var place = center
            for i in 3_u32
            {
                place += (corner >> i) & 1 != 0 ? sides[i] : -sides[i]
            }

            if not box.add(place)
            {
                return false
            }
        }

        let view    = cast(S32x2, cast(U32x2, [.occlusion.w & 0xFFFF, .occlusion.w >> 16]))
        let size    = cast(S32x2, cast(U32x2, [.occlusion.y & 0xFFFF, .occlusion.y >> 16]))
        let pyramid = DepthPyramid{texture: .occlusion.x, levels: cast(s32, .occlusion.z), view: view, size: size}
        return pyramid.hides(ref box)
    }

    // Reports whether the box of a packed page can reach a shadow view. The cut does not give the bounds of the clusters, but the grid of
    // the positions holds every vertex. An offset moves a caster along the light: only X and Y count.
    private mtd const isPageVisible(cluster: *const MeshCluster)->bool
    {
        let page     = pageOf(cluster.vertices, cluster.firstIndex)
        let box      = page.box()
        let draw     = .drawOf(cluster.instance)
        let model    = draw.model
        let wind     = deformationReach(draw.wind, draw.normals[0])
        let view     = frameAt(.forward.frame).viewProjection
        let center   = (box.low + box.high) * 0.5
        let extent   = (box.high - box.low) * 0.5 + wind
        let far      = Swag.max(Swag.abs(box.low), Swag.abs(box.high)) + wind
        let place    = transform(view, transform(model, withAlpha(center, 1))).xy
        var radius   = splat2(0)
        var reach    = Swag.abs(model[3].xyz)
        var roundoff = Swag.abs(view[3].xy)
        for i in 3
        {
            radius += Swag.abs(transform(view, withAlpha(model[i].xyz, 0)).xy) * extent[i]
            reach  += Swag.abs(model[i].xyz) * far[i]
        }

        for i in 3
        {
            roundoff += Swag.abs(view[i].xy) * reach[i]
        }

        return Swag.vecAll(Swag.abs(place) <= 1 + radius + roundoff * 1e-5)
    }

    // Tests a cluster, for the counter of what it finds.
    private mtd const test!{Options: u64}(cluster: *const MeshCluster)->u32
    {
        let options = SurfaceOptions{Options}
        if cluster.extent.x < 0
        {
            let isTested = options.pass() == .Shadow and
                           options.has(SurfaceOptions.Paged) and
                           .occlusion.x != 0 and
                           .occlusion.y == 0 and
                           .isCut()
            return isTested and not .isPageVisible(cluster) ? ClusterOutside : ClusterLaunched
        }

        if not .isVisible(cluster)
        {
            return ClusterOutside
        }

        if not options.has(SurfaceOptions.DoubleSided) and
           not options.isShadow() and
           options.pass() != .TransmissionDepth and
           .isBackFacing(cluster)
        {
            return ClusterBackFaces
        }

        return options.pass() == .Opaque and .isHidden(cluster) ? ClusterHidden : ClusterLaunched
    }
}

// Tests the clusters of a run, and starts a mesh workgroup for each meshlet of the ones that can draw a pixel.
//
// The others would draw none: their triangles are culled as back faces, or fail the equality test against a depth at least as near as the
// one of the pyramid. The meshlets are in the order of their clusters, so that a frame draws its triangles in the same order every time.
#[Swag.Shader.Task(TaskClusters)]
func launchMeshlets!{Options: u64}(given: MeshletPush, payload: *MeshletTasks)
{
    let push     = ref given
    let options  = SurfaceOptions{Options}
    let lane     = Swag.Shader.localInvocationIndex()
    let position = Swag.Shader.workgroupId().x * TaskClusters + lane

    // A bucket of the GPU cut has its count where the table of the frame has the entry of the counters.
    let isCounted = not push.isCut() and push.clusters.w != 0
    if isCounted
    {
        if lane < 4
        {
            TaskCounts[lane] = 0
        }

        Swag.Shader.workgroupBarrier()
    }

    // A virtual page has a list of the clusters of its bucket.
    var length = push.length()
    var record = push.isCut() ? position : push.clusters.y + position
    if options.pass() == .Shadow and
       options.has(SurfaceOptions.Paged) and
       push.isCut() and
       push.occlusion.y != 0
    {
        let list = bufferAt!{u32}(push.occlusion.x)
        length = list[push.occlusion.y + 3]
        if position < length
        {
            record = list[push.occlusion.y + 4 + position]
        }
    }

    var meshlets = 0_u32
    if position < length
    {
        let cluster = push.cluster(record)
        let outcome = push.test!{Options}(ref cluster)
        if outcome == ClusterLaunched
        {
            meshlets = (cluster.triangles + MeshletTriangles - 1) / MeshletTriangles
        }

        if isCounted
        {
            discard Swag.Shader.atomicAdd(ref TaskCounts[outcome], 1)
        }
    }

    TaskMeshlets[lane] = meshlets
    Swag.Shader.workgroupBarrier()
    if isCounted and lane < 4 and TaskCounts[lane] != 0
    {
        discard Swag.Shader.atomicAdd(ref writableAt!{u32}(push.clusters.w)[lane], TaskCounts[lane])
    }

    // Each lane gets the place of its first meshlet.
    if lane == 0
    {
        var total = 0_u32
        for i in TaskClusters
        {
            let own = TaskMeshlets[i]
            TaskMeshlets[i] = total
            total += own
        }

        TaskTotal = total
    }

    Swag.Shader.workgroupBarrier()
    let first = TaskMeshlets[lane]
    for meshlet in meshlets
    {
        payload.meshlets[first + meshlet] = record << 2 | meshlet
    }

    Swag.Shader.emitMeshTasks([TaskTotal, 1, 1])
}

// The triangles of a workgroup.
struct Meshlet
{
    cluster: MeshCluster
    draw:    SurfaceDraw
    first:   u32       // Its first triangle in the cluster,
    count:   u32       // and how many it has.
    lowest:  u32       // First vertex that they name, when they name a run of them.
    isRun:   bool      // Otherwise each triangle has its own three vertices.
    total:   u32       // Vertices to give.
    corners: U32x3     // Places of the vertices of the triangle of this invocation.
}

impl Meshlet
{
    // Returns the vertex of a corner of the cluster.
    mtd const vertexOf!{Options: u64}(corner: u32)->u32
    {
        #static if SurfaceOptions{Options}.has(SurfaceOptions.Paged)
        {
            let page = pageOf(.cluster.vertices, .cluster.firstIndex)
            return page.vertexOf(corner)
        }
        else
        {
            return bufferAt!{u32}(.cluster.indices)[.cluster.firstIndex + corner]
        }
    }

    // Returns the three vertices of a triangle of the cluster.
    mtd const cornersOf!{Options: u64}(triangle: u32)->U32x3
    {
        let corner = triangle * 3
        return [.vertexOf!{Options}(corner), .vertexOf!{Options}(corner + 1), .vertexOf!{Options}(corner + 2)]
    }

    // Reads the meshlet of the workgroup. Its triangles share their vertices when these span no more than what a workgroup gives, as in the
    // compact runs of vertices of a cluster.
    func read!{Key: u64, Options: u64}(push: *const MeshletPush, task: u32)->Meshlet
    {
        let record = task >> 2
        let lane   = Swag.Shader.localInvocationIndex()
        var result: Meshlet
        result.cluster = push.cluster(record)
        result.draw    = push.drawFor!{Key, Options}(ref result.cluster, record)
        result.first   = (task & 3) * MeshletTriangles
        result.count   = Swag.min(result.cluster.triangles - result.first, MeshletTriangles)
        if lane == 0
        {
            LowestVertex  = Swag.U32.Max
            HighestVertex = 0
        }

        Swag.Shader.workgroupBarrier()
        if lane < result.count
        {
            result.corners = result.cornersOf!{Options}(result.first + lane)
            discard Swag.Shader.atomicMin(ref LowestVertex, Swag.min(result.corners.x, Swag.min(result.corners.y, result.corners.z)))
            discard Swag.Shader.atomicMax(ref HighestVertex, Swag.max(result.corners.x, Swag.max(result.corners.y, result.corners.z)))
        }

        Swag.Shader.workgroupBarrier()
        let span = HighestVertex - LowestVertex
        result.lowest  = LowestVertex
        result.isRun   = result.count != 0 and span < Swag.min(MeshletVertices, result.count * 3)
        result.total   = result.isRun ? span + 1 : result.count * 3
        result.corners = result.isRun ? result.corners - result.lowest : cast(U32x3, [lane * 3, lane * 3 + 1, lane * 3 + 2])
        return result
    }

    // Returns the vertex of place `slot`, as a vertex stage gives it.
    mtd const vertex!{Key: u64, Options: u64}(push: *const MeshletPush, slot: u32)->SurfaceVertex!{Key, Options}
    {
        let index = .isRun ? .lowest + slot : .vertexOf!{Options}(.first * 3 + slot)
        #static if SurfaceOptions{Options}.has(SurfaceOptions.Paged)
        {
            let page  = pageOf(.cluster.vertices, .cluster.firstIndex)
            let input = pagedInput!{Key, Options}(ref page, index)
            var result = surfaceVertex!{Key, Options}(ref input, input.position, ref push.forward, .draw)
            #static if SurfaceOptions{Options}.hasMotion()
            {
                result.clusterTag = clusterSignature(ref page)
            }

            return result
        }
        else
        {
            let input = streamInput!{Key, Options}(ref .cluster, index)
            return surfaceVertex!{Key, Options}(ref input, input.position, ref push.forward, .draw)
        }
    }
}

// Returns vertex `vertex` of the streams of a cluster, as the vertex buffers of a mesh give it.
private func streamInput!{Key: u64, Options: u64}(cluster: *const MeshCluster, vertex: u32)->SurfaceInput!{Key, Options}
{
    const Floats = 12_u32     // Position, normal, first coordinates, tangent.
    let words = bufferAt!{f32}(cluster.vertices)
    let first = vertex * Floats
    var result: #returntype
    result.position = [words[first], words[first + 1], words[first + 2]]
    #static if not SurfaceOptions{Options}.isBare({Key})
    {
        result.normal   = [words[first + 3], words[first + 4], words[first + 5]]
        result.texCoord = [words[first + 6], words[first + 7]]
        result.tangent  = [words[first + 8], words[first + 9], words[first + 10], words[first + 11]]

        #static if SurfaceKey{Key}.extraSets() != 0 or SurfaceKey{Key}.has(SurfaceKey.VertexColor)
        {
            let extra = bufferAt!{f32}(cluster.extras)
            let place = vertex * cluster.extraFloats
            let sets  = cast(u32, SurfaceKey{Key}.extraSets())
            #static if SurfaceKey{Key}.extraSets() != 0
            {
                for set in sets
                {
                    result.texCoords[set] = [extra[place + set * 2], extra[place + set * 2 + 1]]
                }
            }

            #static if SurfaceKey{Key}.has(SurfaceKey.VertexColor)
            {
                result.color = [extra[place + sets * 2], extra[place + sets * 2 + 1], extra[place + sets * 2 + 2], extra[place + sets * 2 + 3]]
            }
        }
    }

    return result
}

// Gives the vertices and the triangles of a meshlet, with the outputs of the vertex stage.
#[Swag.Shader.Mesh(MeshletTriangles)]
func buildMeshlet!{Key: u64, Options: u64}(given: MeshletPush, payload: *const MeshletTasks, vertices: *[MeshletVertices] SurfaceVertex!{Key, Options}, triangles: *[MeshletTriangles] U32x3)
{
    let push    = ref given
    let lane    = Swag.Shader.localInvocationIndex()
    let meshlet = Meshlet.read!{Key, Options}(push, payload.meshlets[Swag.Shader.workgroupId().x])
    Swag.Shader.setMeshOutputs(meshlet.total, meshlet.count)
    if lane < meshlet.count
    {
        (deref triangles)[lane] = meshlet.corners
    }

    var slot = lane
    while slot < meshlet.total
    {
        (deref vertices)[slot] = meshlet.vertex!{Key, Options}(push, slot)
        slot += MeshletTriangles
    }
}

// The triangle in its cluster, which is the number that the fragments of an indexed draw of the cluster read.
struct MeshletSide
{
    #[Swag.Shader.PrimitiveIndex]
    triangle: s32
}

// Does the same for the passes that store which triangle covers each pixel, so that the resolve fetches the same one either way.
#[Swag.Shader.Mesh(MeshletTriangles)]
func identifyMeshlet!{Key: u64, Options: u64}(given: MeshletPush, payload: *const MeshletTasks, vertices: *[MeshletVertices] SurfaceVertex!{Key, Options}, triangles: *[MeshletTriangles] U32x3, sides: *[MeshletTriangles] MeshletSide)
{
    let push    = ref given
    let lane    = Swag.Shader.localInvocationIndex()
    let meshlet = Meshlet.read!{Key, Options}(push, payload.meshlets[Swag.Shader.workgroupId().x])
    Swag.Shader.setMeshOutputs(meshlet.total, meshlet.count)
    if lane < meshlet.count
    {
        (deref triangles)[lane]      = meshlet.corners
        (deref sides)[lane].triangle = cast(s32, meshlet.first + lane)
    }

    var slot = lane
    while slot < meshlet.total
    {
        (deref vertices)[slot] = meshlet.vertex!{Key, Options}(push, slot)
        slot += MeshletTriangles
    }
}
