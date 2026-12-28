#global internal

using Core, Core.Math

// Instance of each position of the frame's sorted draw lists, read by the forward vertex stage.
//
// `recordDraws` draws a run of consecutive keys that differ only by their instance as one
// instanced draw: the push constants name the table and the run's first position, and the
// vertex stage reads the instance of `gl_InstanceIndex` there (`drawInstance` in the prelude).
// The table of a view has one upload buffer per frame slot, written once that slot comes back,
// so a frame never writes what the GPU still reads.
struct DrawSlotTable
{
    buffers: Array!{DrawSlotBuffer}
    entry:   u32     // Buffer table entry of the current frame's table, zero for none.
}

struct DrawSlotBuffer
{
    buffer:     BufferHandle
    descriptor: Descriptor
    data:       [..] u32 = []
    capacity:   u64
}

impl DrawSlotTable
{
    // Position a list without slots gives `recordDraws`: its draws are not merged.
    const None = Swag.U32.Max

    // Returns `count` writable entries of the table of frame slot `slot`, whose work is complete.
    mtd begin(device: IDevice, slot: u32, count: u64)->[..] u32 fail
        where ends .buffers
    {
        .entry = 0
        if not count
        {
            return []
        }

        if .buffers.count <= slot
        {
            .buffers.resize(slot + 1)
        }

        let table = ref .buffers[slot]
        if table.capacity < count
        {
            let capacity = try GpuCullBuffer.grownWords(count, GpuCullBuffer.wordLimit(device))
            table.release(device)
            table.buffer     = try device.createBuffer(BufferDesc{size: capacity * #sizeof(u32), usage: .Storage, memory: .Upload}, [])
            table.descriptor = try device.createBufferDescriptor(table.buffer, 0, 0)
            var bytes = try device.mapBuffer(table.buffer)
            table.data     = Swag.makeSlice(cast([*] u32, bytes.buffer), capacity)
            table.capacity = capacity
        }

        .entry = table.descriptor.index
        return table.data[0 until count]
    }

    // Makes the first `count` entries of the table of frame slot `slot` visible to the GPU.
    mtd flush(device: IDevice, slot: u32, count: u64) fail
    {
        if count
        {
            try device.flushBuffer(.buffers[slot].buffer, 0, count * #sizeof(u32))
        }
    }

    mtd release(device: IDevice)
    {
        for ref table in .buffers
        {
            table.release(device)
        }

        .buffers.clear()
        .entry = 0
    }
}

impl DrawSlotBuffer
{
    mtd release(device: IDevice)
    {
        if .buffer.isValid()
        {
            device.destroyDescriptor(.descriptor)
            device.destroyBuffer(.buffer)
        }

        deref me = {}
    }
}
