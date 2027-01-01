#global private

using Core

// Real Vulkan descriptors keep their slot-local identity across indexed lookups and retirement.
#[Swag.TestTag("integration.renderer.vulkan.meshclusterlookup")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if gpu.features().maxBindlessBuffers < 256
    {
        reportSkippedCase()
        return
    }

    var table: MeshClusterTable
    var pages: Array!{BufferHandle}
    defer
    {
        table.release(gpu)
        for page in pages
        {
            gpu.destroyBuffer(page)
        }
    }
    for _ in MeshClusterTable.MinIndexedPages * 2
    {
        pages.add(expect gpu.createBuffer({size: 16, usage: .Storage}, []))
    }

    var entries: [2] Array!{u32}
    for slot in 2_u32
    {
        discard expect table.begin(gpu, slot, 1)
        for page in pages
        {
            entries[slot].add(expect table.pageEntry(gpu, slot, page))
        }
    }
    for slot in 2_u32
    {
        for page, index in pages
        {
            Swag.require(expect table.pageEntry(gpu, slot, page) == entries[slot][index])
        }
        Swag.require(table.buffers[slot].pageIndices.count == pages.count)
    }

    discard expect table.begin(gpu, 0, 0)
    for page, index in pages
    {
        Swag.require(expect table.pageEntry(gpu, 1, page) == entries[1][index])
    }
    discard expect table.begin(gpu, 0, 1)
    for page in pages.toSlice().reversed()
    {
        let entry = expect table.pageEntry(gpu, 0, page)
        Swag.require(expect table.pageEntry(gpu, 0, page) == entry)
    }
    Swag.require(table.buffers[0].pageIndices.count == pages.count)
    Swag.require(device.stats().stateMismatches == 0)
    Swag.require(device.stats().validationMessages == 0)
}
