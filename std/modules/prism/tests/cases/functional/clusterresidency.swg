#global private

using Core

private impl Renderer
{
    mtd publishResidencyPage(streaming: *MeshStreaming, mesh: u32)
    {
        .publishMeshCluster(streaming, mesh, 0)
    }
}

// Publishing one hierarchy refreshes its placements. A topology rebuild refreshes every mesh.
#test
{
    var device: RecordingDevice
    device.featureSet.indirectCount = true
    let gpu: IDevice = ref device
    var streaming: MeshStreaming
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    renderer.meshStreaming = ref streaming
    defer renderer.meshStreaming = null
    renderer.poolClusterPages = true
    renderer.clusterPages.chunks.resize(1)
    streaming.meshes.resize(2)
    for ref mesh in streaming.meshes
    {
        mesh.clusters.groups.add({childCount: 1})
        mesh.clusters.clusters.add({source: MeshPageCook.NoGroup, indexCount: 3, place: {chunk: 0}})
    }

    Swag.require(expect renderer.refreshClusterResidency())
    let tables = ref renderer.clusterTables
    Swag.require(not tables.isResident(0, 0) and not tables.isResident(1, 0))

    // A changed but unmarked sentinel detects a traversal of the unrelated hierarchy.
    streaming.meshes[1].clusters.clusters[0].resident = true
    renderer.publishResidencyPage(ref streaming, 0)
    Swag.require(expect renderer.refreshClusterResidency())
    Swag.require(tables.isResident(0, 0) and not tables.isResident(1, 0))

    streaming.clusterRevision += 1
    Swag.require(expect renderer.refreshClusterResidency())
    Swag.require(tables.isResident(0, 0) and tables.isResident(1, 0))

    // Adding a mesh can require a reallocation while the topology revision remains the same.
    streaming.meshes.resize(3)
    let added = ref streaming.meshes[2].clusters
    added.groups.add({childCount: 1})
    added.clusters.add({source: MeshPageCook.NoGroup, indexCount: 3, resident: true, place: {chunk: 0}})
    let limit = device.featureSet.maxStorageBufferBytes
    device.featureSet.maxStorageBufferBytes = #sizeof(Core.Math.Vector4)
    requireError(try renderer.refreshClusterResidency(), Errors.OverflowError)
    device.featureSet.maxStorageBufferBytes = limit
    Swag.require(expect renderer.refreshClusterResidency())
    Swag.require(tables.meshes.count == 3 and tables.isResident(2, 0))
}
