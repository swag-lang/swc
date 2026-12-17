// The clusters a run of mesh draws reads, shared by the task and mesh stages of the forward
// cluster path (std.prism.012), inserted after the prelude.
//
// A run of clusters draws as one `drawMeshTasks` of one task workgroup per `MESH_CLUSTER_TASK`
// clusters. The push constants name the table of the frame's clusters (Prism.MeshClusterRecord),
// the first record of the run, its length and the counters of the task stage. Each task invocation tests one cluster against the
// frustum and hands its meshlets of at most `MESH_MESHLET_TRIANGLES` triangles to the mesh stage,
// which fetches their vertices and indices from the storage entries of the cluster's page.
//
// A bucket of the GPU cut (Prism.recordCutClusters) draws instead the clusters the cut appended to
// it: `prismPush.meshCut` is then set, and a cluster's record is made from its indexed arguments,
// whose vertex offset is the corner address of its page (Prism.ClusterPagePool), its instance
// slot in the cut buffer and the chunk of the bucket. The cut has tested its
// box already, against the frustum and the depth pyramid.
//
// The same stages draw the clusters in every pass of the camera that draws them: the depth
// prepass, the visibility pass, the G-buffer pass and the opaque forward pass, so that their
// depths agree to the bit.

#define MESH_CLUSTER_TASK 32u
#define MESH_MESHLET_TRIANGLES 64u
#define MESH_MESHLET_VERTICES 192u
#define MESH_CLUSTER_MESHLETS 3u

// One cluster of the frame, as Prism.MeshClusterRecord packs it.
struct MeshClusterRecord
{
    uvec4 buffers;   // Instance slot, then the buffer table entries of the first vertex stream, the indices and the second stream.
    uvec4 range;     // First index, triangle count, floats per vertex of the second stream, unused.
    vec4  center;    // Center of the cluster's box in the primitive's space.
    vec4  extent;    // Half edges of the box, negative when unknown: the cluster is then always drawn.
    vec4  cone;      // Axis of the normals of its triangles, then the sine of their largest angle with it; a zero axis for none.
};

PRISM_BUFFER(MeshClusterRecords) { MeshClusterRecord records[]; } PRISM_BUFFER_INSTANCE(prismMeshClusters);

// The meshlets a task workgroup launches, each the record of its cluster shifted over two bits
// and its meshlet in the cluster.
struct MeshletTasks
{
    uint meshlets[MESH_CLUSTER_TASK * MESH_CLUSTER_MESHLETS];
};

taskPayloadSharedEXT MeshletTasks prismMeshlets;

PRISM_BUFFER(MeshCutWords) { uint words[]; } PRISM_BUFFER_INSTANCE(prismMeshCutWords);

// Reports whether the run is a bucket of the GPU cut.
bool meshCutRun()
{
    return prismPush.meshCut.x != 0u;
}

// Returns how many clusters the run draws.
uint meshRunLength()
{
    if (!meshCutRun())
        return prismPush.meshClusters.z;
    return min(prismBuffer(prismMeshCutWords, prismPush.meshClusters.x).words[prismPush.meshClusters.w], prismPush.meshClusters.z);
}

// Returns the record of cluster `record`: of the frame's table, or the position of a draw in a
// bucket of the GPU cut.
MeshClusterRecord meshCluster(uint record)
{
    if (!meshCutRun())
        return prismBuffer(prismMeshClusters, prismPush.meshClusters.x).records[record];

    uint arguments = prismPush.meshClusters.y + record * 5u;
    MeshClusterRecord cluster;
    cluster.buffers = uvec4(prismBuffer(prismMeshCutWords, prismPush.meshClusters.x).words[prismPush.drawIndex + record], prismPush.meshCut.xyz);
    cluster.range   = uvec4(prismBuffer(prismMeshCutWords, prismPush.meshClusters.x).words[arguments + 3u],
                            prismBuffer(prismMeshCutWords, prismPush.meshClusters.x).words[arguments] / 3u,
                            prismPush.meshCut.w,
                            0u);
    cluster.center  = vec4(0.0);
    cluster.extent  = vec4(-1.0);
    cluster.cone    = vec4(0.0);
    return cluster;
}

// Returns the draw the visibility buffer names cluster `record` by: its position in the frame's
// opaque draws, or, in a bucket of the GPU cut, the identifier of the bucket's first draw plus the
// first instance of the cluster's indexed arguments, its place in the first list, as the indexed
// draws of the cut name it (Prism.VisibilityPass).
uint meshVisibilityDraw(uint record)
{
    if (!meshCutRun())
        return record;
    return prismPush.visibilityDraw + prismBuffer(prismMeshCutWords, prismPush.meshClusters.x).words[prismPush.meshClusters.y + record * 5u + 4u];
}
