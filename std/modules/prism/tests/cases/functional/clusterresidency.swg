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

// Appending a header and changing existing pages in the same streaming pass keeps
// the existing ranges, while publishing both the new hierarchy and the page changes.
#test
{
    const Existing = 8_u32
    var device: RecordingDevice
    device.featureSet.indirectCount = true
    let gpu: IDevice = ref device
    var streaming: MeshStreaming
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    renderer.meshStreaming = ref streaming
    defer renderer.meshStreaming = null
    renderer.poolClusterPages = true
    renderer.clusterPages.chunks.resize(1)
    streaming.meshes.resize(Existing + 1)
    for number in Existing
    {
        let dag = ref streaming.meshes[number].clusters
        dag.groups.add({childCount: 1})
        dag.clusters.add({source: MeshPageCook.NoGroup, indexCount: 3, resident: number == 1, place: {chunk: 0}})
    }

    Swag.require(expect renderer.refreshClusterResidency())
    let tables = ref renderer.clusterTables
    let topology = tables.tables.buffer
    let residency = tables.residency.buffer
    Swag.require(not tables.isResident(0, 0) and tables.isResident(1, 0))

    let added = ref streaming.meshes[Existing].clusters
    added.groups.add({childCount: 1})
    added.clusters.add({source: MeshPageCook.NoGroup, indexCount: 3, place: {chunk: 0}})
    streaming.clusterRevision += 1
    streaming.newClusterHeaders.add(Existing)
    renderer.publishResidencyPage(ref streaming, Existing)
    renderer.publishResidencyPage(ref streaming, 0)
    streaming.meshes[1].clusters.clusters[0].resident = false
    tables.markPageResidency(ref streaming, 1, 0)
    const Unrelated = 2_u32
    streaming.meshes[Unrelated].clusters.clusters[0].resident = true

    let prior = device.bufferWrites.count
    Swag.require(expect renderer.refreshClusterResidency())
    Swag.require(tables.tables.buffer == topology and tables.residency.buffer == residency)
    Swag.require(tables.isResident(Existing, 0))
    Swag.require(tables.isResident(0, 0) and not tables.isResident(1, 0))
    Swag.require(not tables.isResident(Unrelated, 0))
    Swag.require(tables.chunkPages[0][0] == 1 and tables.chunkPages[1].isEmpty())

    let uploaded = device.contents[residency.id - 1].toSlice()
    let words = Swag.makeSlice(cast([*] const u32, uploaded.buffer), uploaded.count / #sizeof(u32))
    Swag.require(words[tables.meshes[0].residency] == 1 and words[tables.meshes[1].residency] == 0)
    Swag.require(words[tables.meshes[Existing].residency] == 1 and words[tables.meshes[Unrelated].residency] == 0)
    var uploads = 0_u32
    for write in device.bufferWrites.toSlice()[prior until device.bufferWrites.count] where write.buffer == residency.id
    {
        uploads += 1
        Swag.require(write.offset == 0 or write.offset == 4 * #sizeof(u32) or write.offset == Existing * 4 * #sizeof(u32))
    }

    Swag.require(uploads == 3)
}
