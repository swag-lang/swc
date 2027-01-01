#global private

using Core

// A slot reuses each page descriptor within a frame, then forgets it on reuse;
// other slots keep their own descriptors through that retirement.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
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

    for _ in MeshClusterTable.MinIndexedPages * 4
    {
        pages.add(expect gpu.createBuffer({size: 16, usage: .Storage}, []))
    }

    var entries: [2] Array!{u32}
    for slot in 2_u32
    {
        let records = expect table.begin(gpu, slot, 1)
        Swag.require(records.count == 1)
        for page in pages
        {
            entries[slot].add(expect table.pageEntry(gpu, slot, page))
        }
    }

    let live = device.liveEntries(.Buffer)
    for slot in 2_u32
    {
        for page, index in pages
        {
            Swag.require(expect table.pageEntry(gpu, slot, page) == entries[slot][index])
        }
        Swag.require(table.buffers[slot].pages.count == pages.count)
        Swag.require(table.buffers[slot].pageIndices.count == pages.count)
    }
    Swag.require(device.liveEntries(.Buffer) == live)
    Swag.require(expect table.pageEntry(gpu, 0, {}) == 0)

    // Reusing one slot releases only its descriptors and clears the index.
    discard expect table.begin(gpu, 0, 0)
    Swag.require(table.buffers[0].pages.isEmpty() and table.buffers[0].pageIndices.isEmpty())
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
    Swag.require(table.buffers[0].pages.count == pages.count and table.buffers[0].pageIndices.count == pages.count)
    Swag.require(device.liveEntries(.Buffer) == live)
}
