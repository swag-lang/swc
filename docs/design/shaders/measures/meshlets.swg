// The task and mesh stages of the opaque pass of Prism, from `forward.task`, `forward.mesh` and `meshclusters.glsl`, whose
// comments explain them: the clusters that the camera sees, then the triangles of their meshlets.
using Swag

alias F32x2  = #simd [2] f32
alias F32x3  = #simd [3] f32
alias F32x4  = #simd [4] f32
alias S32x2  = #simd [2] s32
alias U32x2  = #simd [2] u32
alias U32x3  = #simd [3] u32
alias U32x4  = #simd [4] u32
alias Matrix = [4] F32x4     // Columns, for column vectors

const TaskClusters     = 32_u32
const MeshletTriangles = 64_u32
const MeshletVertices  = 192_u32
const ClusterMeshlets  = 3_u32
const FloatsOfVertex   = 12_u32

struct FrameRecord
{
    viewProjection, inverseViewProjection: Matrix
    cameraPosition: F32x4
}

struct DrawRecord
{
    model:        Matrix
    normalMatrix: [3] F32x4
    deformation:  U32x4
}

struct ClusterRecord
{
    buffers, range:       U32x4
    center, extent, cone: F32x4
}

struct MeshletPush
{
    lightData, drawTable, materialTable, drawIndex, materialIndex, probeVolume, probeData: u32
    levelFade, casterOffset:  f32
    drawSlots, frameRecord, visibilityDraw: u32
    clusters, cut, occlusion: U32x4
}

struct MeshletTasks
{
    meshlets: [TaskClusters * ClusterMeshlets] u32
}

struct MeshletVertex
{
    #[Swag.Shader.StrictPosition]
    position:      F32x4
    worldPosition: F32x3
    worldNormal:   F32x3
    worldTangent:  F32x4
    texCoord:      F32x2
    #[Swag.Shader.Flat(15)]
    drawInstance: u32
}

groupshared var TaskMeshlets: [TaskClusters] u32
groupshared var TaskTotal:    u32
groupshared var TaskCounts:   [4] u32
groupshared var MeshLowest, MeshHighest: u32

func splat(x: f32)->F32x4              => [x, x, x, x]
func dot(a, b: F32x3)->f32             => Swag.vecDot(a, b)
func length(a: F32x3)->f32             => Swag.sqrt(dot(a, a))
func isZero(v: F32x3)->bool            => v.x == 0 and v.y == 0 and v.z == 0
func readWord(table, index: u32)->u32  => Shader.readBuffer!{u32}(0, 2, table)[index]
func readFloat(table, index: u32)->f32 => Shader.readBuffer!{f32}(0, 2, table)[index]

func place(m: Matrix, v: F32x3)->F32x4
{
    let first  = Swag.fusedMulAdd(m[2], splat(v.z), m[3])
    let second = Swag.fusedMulAdd(m[1], splat(v.y), first)
    return Swag.fusedMulAdd(m[0], splat(v.x), second)
}

func transform(m: Matrix, v: F32x4)->F32x4
{
    let first  = Swag.fusedMulAdd(m[2], splat(v.z), m[3] * v.w)
    let second = Swag.fusedMulAdd(m[1], splat(v.y), first)
    return Swag.fusedMulAdd(m[0], splat(v.x), second)
}

func multiply(a, b: Matrix)->Matrix     => [transform(a, b[0]), transform(a, b[1]), transform(a, b[2]), transform(a, b[3])]
func rotate(m: Matrix, v: F32x3)->F32x3 => m[0].xyz * v.x + m[1].xyz * v.y + m[2].xyz * v.z

func inverse(m: Matrix)->Matrix
{
    let a: F32x3 = m[0].xyz
    let b: F32x3 = m[1].xyz
    let c: F32x3 = m[2].xyz
    let d: F32x3 = m[3].xyz
    let x        = m[0].w
    let y        = m[1].w
    let z        = m[2].w
    let w        = m[3].w
    var s        = Swag.vecCross(a, b)
    var t        = Swag.vecCross(c, d)
    var u        = a * y - b * x
    var v        = c * w - d * z
    let scale    = 1 / (dot(s, v) + dot(t, u))
    s *= scale
    t *= scale
    u *= scale
    v *= scale
    let row0 = Swag.vecCross(b, v) + t * y
    let row1 = Swag.vecCross(v, a) - t * x
    let row2 = Swag.vecCross(d, u) + s * w
    let row3 = Swag.vecCross(u, c) - s * z
    return [[row0.x, row1.x, row2.x, row3.x],
            [row0.y, row1.y, row2.y, row3.y],
            [row0.z, row1.z, row2.z, row3.z],
            [-dot(b, t), dot(a, t), -dot(d, s), dot(c, s)]]
}

func isCutRun(push: *const MeshletPush)->bool => push.cut.x != 0

func runLength(push: *const MeshletPush)->u32
{
    return not isCutRun(push) ? push.clusters.z : Swag.min(readWord(push.clusters.x, push.clusters.w), push.clusters.z)
}

func clusterAt(push: *const MeshletPush, record: u32)->ClusterRecord
{
    if not isCutRun(push)
    {
        return Shader.readBuffer!{ClusterRecord}(0, 2, push.clusters.x)[record]
    }

    let arguments = push.clusters.y + record * 5
    var result: #returntype
    result.buffers = [readWord(push.clusters.x, push.drawIndex + record), push.cut.x, push.cut.y, push.cut.z]
    result.range   = [readWord(push.clusters.x, arguments + 3), readWord(push.clusters.x, arguments) / 3, push.cut.w, 0]
    result.extent  = splat(-1)
    return result
}

func drawAt(push: *const MeshletPush, instance: u32)->*const DrawRecord => ref Shader.readBuffer!{DrawRecord}(0, 2, push.drawTable)[instance]
func frameOf(push: *const MeshletPush)->*const FrameRecord => ref Shader.readBuffer!{FrameRecord}(0, 2, push.frameRecord)[0]

// Tells whether the box of a cluster may reach the view.
func isVisible(push: *const MeshletPush, cluster: ClusterRecord)->bool
{
    if cluster.extent.x < 0
    {
        return true
    }

    let clip        = multiply(frameOf(push).viewProjection, drawAt(push, cluster.buffers.x).model)
    let center      = place(clip, cluster.center.xyz)
    let rowW: F32x3 = [clip[0].w, clip[1].w, clip[2].w]
    let extent      = cluster.extent.xyz
    for axis in 3
    {
        let row: F32x3 = [clip[0][axis], clip[1][axis], clip[2][axis]]
        let side       = center[axis]
        if center.w + side + dot(Swag.abs(rowW + row), extent) < 0 or center.w - side + dot(Swag.abs(rowW - row), extent) < 0
        {
            return false
        }
    }

    return true
}

// Tells whether every triangle of a cluster faces away from the camera.
func isBackFacing(push: *const MeshletPush, cluster: ClusterRecord)->bool
{
    if cluster.extent.x < 0 or dot(cluster.cone.xyz, cluster.cone.xyz) < 0.5
    {
        return false
    }

    let draw = drawAt(push, cluster.buffers.x)
    if draw.normalMatrix[0].w == 0
    {
        return false
    }

    let frame  = frameOf(push)
    let local  = inverse(draw.model)
    var toCluster: F32x3
    var radius = 0_f32
    if frame.viewProjection[0].w != 0 or
       frame.viewProjection[1].w != 0 or
       frame.viewProjection[2].w != 0
    {
        let eye = place(local, frame.cameraPosition.xyz)
        toCluster = cluster.center.xyz - eye.xyz / eye.w
        radius    = length(cluster.extent.xyz)
    }
    else
    {
        toCluster = rotate(local, frame.inverseViewProjection[2].xyz)
    }

    // A margin for the rounding of the transforms.
    let distance = length(toCluster)
    return dot(toCluster, cluster.cone.xyz) >= cluster.cone.w * distance + radius + 1e-4 * distance
}

// Returns the farthest depth that a texel of the pyramid holds, each level read by its number.
func farthestOf(push: *const MeshletPush, texel: S32x2, level: s32)->f32
{
    let pyramid = Shader.texture2D(0, 0, push.occlusion.x)
    switch level
    {
    case 0:  return Shader.fetch(pyramid, texel, 0).y
    case 1:  return Shader.fetch(pyramid, texel, 1).y
    case 2:  return Shader.fetch(pyramid, texel, 2).y
    case 3:  return Shader.fetch(pyramid, texel, 3).y
    case 4:  return Shader.fetch(pyramid, texel, 4).y
    case 5:  return Shader.fetch(pyramid, texel, 5).y
    case 6:  return Shader.fetch(pyramid, texel, 6).y
    case 7:  return Shader.fetch(pyramid, texel, 7).y
    case 8:  return Shader.fetch(pyramid, texel, 8).y
    case 9:  return Shader.fetch(pyramid, texel, 9).y
    case 10: return Shader.fetch(pyramid, texel, 10).y
    case 11: return Shader.fetch(pyramid, texel, 11).y
    case 12: return Shader.fetch(pyramid, texel, 12).y
    case 13: return Shader.fetch(pyramid, texel, 13).y
    case 14: return Shader.fetch(pyramid, texel, 14).y
    case 15: return Shader.fetch(pyramid, texel, 15).y
    default: return 1
    }
}

// Tells whether the box of a cluster is behind the pyramid of depths.
func isOccluded(push: *const MeshletPush, cluster: ClusterRecord)->bool
{
    if push.occlusion.z == 0 or cluster.extent.x < 0
    {
        return false
    }

    let clip        = multiply(frameOf(push).viewProjection, drawAt(push, cluster.buffers.x).model)
    var low:  F32x2 = [1, 1]
    var high: F32x2 = [-1, -1]
    var nearest     = 1_f32
    for corner in 8_u32
    {
        let side: F32x3 = [corner & 1 != 0 ? 1 : -1, corner & 2 != 0 ? 1 : -1, corner & 4 != 0 ? 1 : -1]
        let point       = place(clip, cluster.center.xyz + side * cluster.extent.xyz)
        if point.w <= 0 or point.z <= -point.w
        {
            return false
        }

        let ndc = point.xyz / point.w
        low     = Swag.min(low, ndc.xy)
        high    = Swag.max(high, ndc.xy)
        nearest = Swag.min(nearest, ndc.z * 0.5 + 0.5)
    }

    // The pixels whose centers the projection may cover, with one more on each side.
    let view: U32x2 = [push.occlusion.w & 0xFFFF, push.occlusion.w >> 16]
    let last        = cast(S32x2, view) - 1
    let zero: S32x2 = [0, 0]
    let first       = Swag.min(Swag.max(cast(S32x2, Swag.floor((low * 0.5 + 0.5) * cast(F32x2, view))) - 1, zero), last)
    let end         = Swag.min(Swag.max(cast(S32x2, Swag.floor((high * 0.5 + 0.5) * cast(F32x2, view))) + 1, zero), last)

    // The finest level where they span at most two texels in each direction.
    let levels = cast(s32, push.occlusion.z)
    var level  = 0_s32
    while level + 1 < levels
    {
        let span = (end >> (level + 1)) - (first >> (level + 1))
        if span.x <= 1 and span.y <= 1
        {
            break
        }

        level += 1
    }

    let from     = first >> (level + 1)
    let past     = end >> (level + 1)
    var farthest = 0_f32
    for y in from.y to past.y
    {
        for x in from.x to past.x
        {
            farthest = Swag.max(farthest, farthestOf(push, [x, y], level))
        }
    }

    return nearest > farthest + 1e-6
}

#[Swag.Shader.Task(32)]
func launchMeshlets(push: MeshletPush, payload: *MeshletTasks)
{
    let lane      = Shader.localInvocationIndex()
    let position  = Shader.workgroupId().x * TaskClusters + lane
    let record    = isCutRun(ref push) ? position : push.clusters.y + position
    let isCounted = not isCutRun(ref push) and push.clusters.w != 0
    var meshlets  = 0_u32
    if isCounted
    {
        if lane < 4
        {
            TaskCounts[lane] = 0
        }

        Shader.workgroupBarrier()
    }

    if position < runLength(ref push)
    {
        let cluster = clusterAt(ref push, record)
        var outcome = 0_u32
        if not isVisible(ref push, cluster)
        {
            outcome = 1
        }
        else if isBackFacing(ref push, cluster)
        {
            outcome = 2
        }
        else if isOccluded(ref push, cluster)
        {
            outcome = 3
        }
        else
        {
            meshlets = (cluster.range.y + MeshletTriangles - 1) / MeshletTriangles
        }

        if isCounted
        {
            discard Shader.atomicAdd(ref TaskCounts[outcome], 1)
        }
    }

    TaskMeshlets[lane] = meshlets
    Shader.workgroupBarrier()
    if isCounted and lane < 4 and TaskCounts[lane] != 0
    {
        discard Shader.atomicAdd(ref Shader.buffer!{u32}(0, 2, push.clusters.w)[lane], TaskCounts[lane])
    }

    // Each lane gets the place of its first meshlet.
    if lane == 0
    {
        var total = 0_u32
        for ref count in TaskMeshlets
        {
            let own = deref count
            deref count = total
            total       += own
        }

        TaskTotal = total
    }

    Shader.workgroupBarrier()
    let first = TaskMeshlets[lane]
    for meshlet in meshlets
    {
        payload.meshlets[first + meshlet] = record << 2 | meshlet
    }

    Shader.emitMeshTasks([TaskTotal, 1, 1])
}

func vertexOf(cluster: ClusterRecord, corner: u32)->u32 => readWord(cluster.buffers.z, cluster.range.x + corner)

func drawNormal(draw: *const DrawRecord, normal: F32x3)->F32x3
{
    let a = draw.normalMatrix[0].xyz
    let b = draw.normalMatrix[1].xyz
    let c = draw.normalMatrix[2].xyz
    let transformed = a * normal.x + b * normal.y + c * normal.z
    if draw.normalMatrix[0].w == 0 and isZero(transformed)
    {
        var axis = dot(a, a) >= dot(b, b) ? a : b
        axis = dot(axis, axis) >= dot(c, c) ? axis : c
        return isZero(axis) ? [0, 1, 0] : axis
    }

    return transformed
}

func readVertex(push: *const MeshletPush, cluster: ClusterRecord, vertex: u32)->MeshletVertex
{
    let table           = cluster.buffers.y
    let first           = vertex * FloatsOfVertex
    let position: F32x3 = [readFloat(table, first), readFloat(table, first + 1), readFloat(table, first + 2)]
    let normal:   F32x3 = [readFloat(table, first + 3), readFloat(table, first + 4), readFloat(table, first + 5)]
    let tangent:  F32x4 = [readFloat(table, first + 8), readFloat(table, first + 9), readFloat(table, first + 10), readFloat(table, first + 11)]
    let draw            = drawAt(push, cluster.buffers.x)

    // The other passes compute the position with the same code.
    var world, clip: F32x4
    #[Swag.StrictFloat]
    {
        world = place(draw.model, position)
        clip  = transform(frameOf(push).viewProjection, world)
    }

    let turned = rotate(draw.model, tangent.xyz)
    var result: #returntype
    result.position      = clip
    result.worldPosition = world.xyz
    result.worldNormal   = drawNormal(draw, normal)
    result.worldTangent  = [turned.x, turned.y, turned.z, draw.normalMatrix[1].w < 0 ? -tangent.w : tangent.w]
    result.texCoord      = [readFloat(table, first + 6), readFloat(table, first + 7)]
    result.drawInstance  = cluster.buffers.x
    return result
}

#[Swag.Shader.Mesh(64)]
func buildMeshlet(push: MeshletPush, payload: *const MeshletTasks, vertices: *[MeshletVertices] MeshletVertex, triangles: *[MeshletTriangles] U32x3)
{
    let task    = payload.meshlets[Shader.workgroupId().x]
    let cluster = clusterAt(ref push, task >> 2)
    let first   = (task & 3) * MeshletTriangles
    let count   = Swag.min(cluster.range.y - first, MeshletTriangles)
    let lane    = Shader.localInvocationIndex()
    if lane == 0
    {
        MeshLowest  = Swag.U32.Max
        MeshHighest = 0
    }

    // The run of vertices that the triangles refer to.
    Shader.workgroupBarrier()
    var corners: U32x3
    if lane < count
    {
        let corner = (first + lane) * 3
        corners = [vertexOf(cluster, corner), vertexOf(cluster, corner + 1), vertexOf(cluster, corner + 2)]
        discard Shader.atomicMin(ref MeshLowest, Swag.min(corners.x, Swag.min(corners.y, corners.z)))
        discard Shader.atomicMax(ref MeshHighest, Swag.max(corners.x, Swag.max(corners.y, corners.z)))
    }

    Shader.workgroupBarrier()
    let isCompact = count != 0 and MeshHighest - MeshLowest < Swag.min(MeshletVertices, count * 3)
    let total     = isCompact ? MeshHighest - MeshLowest + 1 : count * 3
    Shader.setMeshOutputs(total, count)
    if lane < count
    {
        (deref triangles)[lane] = isCompact ? corners - MeshLowest : [lane * 3, lane * 3 + 1, lane * 3 + 2]
    }

    var slot = lane
    while slot < total
    {
        let vertex = isCompact ? MeshLowest + slot : vertexOf(cluster, first * 3 + slot)
        (deref vertices)[slot] = readVertex(ref push, cluster, vertex)
        slot += 64
    }
}
