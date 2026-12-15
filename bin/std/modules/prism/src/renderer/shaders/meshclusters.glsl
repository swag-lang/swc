// The clusters a run of mesh draws reads, shared by the task and mesh stages of the forward
// cluster path (std.prism.012), inserted after the prelude.
//
// A run of clusters draws as one `drawMeshTasks` of one task workgroup per `MESH_CLUSTER_TASK`
// clusters. The push constants name the table of the frame's clusters (Prism.MeshClusterRecord),
// the first record of the run and its length. Each task invocation tests one cluster against the
// frustum and hands its meshlets of at most `MESH_MESHLET_TRIANGLES` triangles to the mesh stage,
// which fetches their vertices and indices from the storage entries of the cluster's page.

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
};

PRISM_BUFFER(MeshClusterRecords) { MeshClusterRecord records[]; } PRISM_BUFFER_INSTANCE(prismMeshClusters);

// The meshlets a task workgroup launches, each the record of its cluster shifted over two bits
// and its meshlet in the cluster.
struct MeshletTasks
{
    uint meshlets[MESH_CLUSTER_TASK * MESH_CLUSTER_MESHLETS];
};

taskPayloadSharedEXT MeshletTasks prismMeshlets;

MeshClusterRecord meshCluster(uint record)
{
    return prismBuffer(prismMeshClusters, prismPush.meshClusters.x).records[record];
}
