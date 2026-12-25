#global private

using Core, Core.Math, Core.Math.Geometry

// What a view of a dense mesh draws from the cluster hierarchy of the mesh, and what streaming that
// takes. The hierarchy is cooked from the waves surface of 144 by 144 cells, packed, and read back
// as the renderer reads it.

// Cooks the cluster hierarchy of `primitive` in memory and returns it as the renderer reads it.
func lodHierarchy(primitive: *const Primitive)->MeshClusterDag
{
    let streams = GeometryStreams.build(primitive)
    let cooked  = MeshPageCook.build(primitive, geometryHead(primitive, streams), streams.view(primitive.indices.toSlice()))
    var writer  = Streaming.Pack.Writer.create(MeshCook.cooker().producer(), 1)
    MeshPageCook.writeDag(ref writer, cooked)
    let bytes = writer.finish()
    let index = expect Streaming.Pack.Index.parse(bytes.toSlice())
    return readMeshClusters(ref index, cast(u32, primitive.indices.count))
}

// Returns the view of the hierarchy, placed at the origin, by `camera` on a square target of
// 64 pixels, with an error of one pixel.
func lodView(camera: OrbitCamera)->MeshClusterView
{
    let viewProjection = camera.viewMatrix().multiplied(camera.projectionMatrix(1))
    return {frustum: Frustum3.fromMatrix(viewProjection),
            transform: Matrix4x4.createIdentity(),
            eye: camera.position(),
            pixels: 64 * 0.5 / Math.tan(camera.verticalFov.radians * 0.5),
            scale: 1,
            error: 1}
}

// What the plans that stream the clusters of a view read. The golden leaves out bytes: the size of
// a cooked cluster follows the program configuration (the cooker's floating-point policy), the
// numbers of clusters do not.
struct LodStream
{
    bytes:    u64     // Bytes of every cluster read.
    loads:    u64     // Clusters read.
    releases: u64     // Clusters released.
    steps:    u64     // Plans until the resident cut was the wanted cut.
}

// Streams the clusters `view` needs from nothing resident, as the renderer plans them: each plan
// reads at most `budget` bytes, the most needed clusters first, and releases those no longer needed.
func lodStream(dag: *MeshClusterDag, view: MeshClusterView, budget: u64)->LodStream
{
    var result: #returntype
    var wanted, resident:    Array!{f32}
    var demand, drawn, keys: Array!{u32}
    for ref cluster in dag.clusters
    {
        cluster.resident = false
    }

    dag.cut(ref wanted, view)
    for step in 256
    {
        resident.clear()
        resident.add(wanted.toSlice())
        dag.keepResident(ref resident, view.frustum)
        demand.clear()
        dag.demand(wanted.toSlice(), resident.toSlice(), ref demand)
        var needed: Array!{bool}
        needed.resize(dag.clusters.count)
        for cluster in demand
        {
            needed[cluster] = true
        }

        var missing = 0_u64
        for ref cluster, number in dag.clusters
        {
            if cluster.resident and not needed[number]
            {
                cluster.resident = false
                result.releases  += 1
            }

            if needed[number] and not cluster.resident
            {
                missing += 1
            }
        }

        if missing == 0
        {
            result.steps = step
            return result
        }

        keys.clear()
        keys.add(demand.toSlice())
        let values = ref wanted
        keys.sort(func|values, dag|(x, y: u32)->s32
        {
            let first  = dag.clusters[x].group
            let second = dag.clusters[y].group
            let a      = (deref values)[first]
            let b      = (deref values)[second]
            return a != b ? (a > b ? -1 : 1) : second <=> first
        })

        var room = budget
        for number in keys
        {
            let cluster = ref dag.clusters[number]
            if cluster.resident
            {
                continue
            }

            if cluster.bytes > room
            {
                break
            }

            room             -= cluster.bytes
            cluster.resident = true
            result.bytes     += cluster.bytes
            result.loads     += 1
        }
    }

    Swag.require(false, "the clusters a view needs did not settle")
    return result
}

#[Swag.TestTag("golden")]
#test
{
    var files = documentFiles()
    let path  = writeWavesDocument(ref files, 144, 0.025)
    let scene = expect Scene.load(path.toString())
    let shape = ref scene.meshes[0].primitives[0]
    var dag   = lodHierarchy(shape)
    Swag.require(not dag.isEmpty())

    var largest = 0_u64
    for cluster in dag.clusters
    {
        largest = Math.max(largest, cluster.bytes)
    }

    var text = String.from("# graph/lod.clusters\n")
    text += Format.toString("source: % triangles\n", shape.indices.count / 3)
    text += Format.toString("hierarchy: % clusters, % groups\n", dag.clusters.count, dag.groups.count)
    text += "views of the surface seen from above (pitch 75), an error of one pixel on a 64 pixel target\n"
    let distances: [5] f32 = [0.12, 0.3, 0.8, 2, 5]
    for distance in distances
    {
        var camera = OrbitCamera{target: {0, 0, 0}, distance: distance, sceneRadius: 2, pitch: Angle.fromDegrees(75)}
        let view   = lodView(camera)
        var wanted: Array!{f32}
        dag.cut(ref wanted, view)
        var refined = 0_u64
        for value in wanted where value > 0
        {
            refined += 1
        }

        var drawn: Array!{u32}
        discard dag.drawn(wanted.toSlice(), view.frustum, ref drawn)
        var indices = 0_u64
        for cluster in drawn
        {
            indices += dag.clusters[cluster].indexCount
        }

        text += Format.toString("distance %: ", GraphDump.fixed(distance))
        text += Format.toString("cut draws % clusters, % triangles; % groups refined\n", drawn.count, indices / 3, refined)

        let wide = lodStream(ref dag, view, Swag.U64.Max)
        let slow = lodStream(ref dag, view, largest)
        text += Format.toString("  streamed at once: % plans, % clusters read", wide.steps, wide.loads)
        text += Format.toString("; one cluster of the largest size per plan: % plans, % clusters read, % released\n", slow.steps, slow.loads, slow.releases)
    }

    assertGraph(text.toString(), "graph/lod.clusters")
}
