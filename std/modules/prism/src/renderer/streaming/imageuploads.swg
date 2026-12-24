#global internal

using Core

// A mapped upload buffer is lent to one load. The loader releases it on its own thread;
// only the device thread records copies, tests the GPU timeline and reuses the buffer.
#[Swag.NoCopy]
struct ImageUpload
{
    buffer:    BufferHandle
    bytes:     [..] u8 = []
    released:  Swag.AtomicFlag
    submitted: u64
}

#[Swag.NoCopy]
struct ImageUploadPool
{
    device:  maybe *VulkanDevice
    buffers: Array!{*ImageUpload}
    bytes:   u64
    budget:  u64 = 64 * 1024 * 1024
}

impl ImageUploadPool
{
    // Called after the loader has returned all its borrows. Device destruction handles any
    // last copies still on the GPU timeline.
    mtd opDrop()
    {
        if let device = .device
        {
            let gpu: IDevice = device
            for upload in .buffers
            {
                gpu.destroyBuffer(upload.buffer)
                Memory.delete(upload)
            }
        }
    }

    mtd acquire(size: u64)->maybe *ImageUpload fail
        where ends .buffers
    {
        let device        = unwrap .device
        let gpu:  IDevice = device
        let completed     = device.queues[0].completed
        let capacity      = Memory.align(size, 4096)
        var best: maybe *ImageUpload
        for upload in .buffers where upload.released.isRaised() and upload.submitted <= completed
        {
            if upload.bytes.count >= capacity and (not best or upload.bytes.count < best.bytes.count)
            {
                best = upload
            }
        }

        if best
        {
            best.released.reset()
            best.submitted = 0
            return best
        }

        let budget = Math.max(.budget, capacity)
        var index  = 0_u64
        while .bytes > budget - capacity and index < .buffers.count
        {
            let upload = .buffers[index]
            if not upload.released.isRaised() or upload.submitted > completed
            {
                index += 1
                continue
            }

            .bytes -= upload.bytes.count
            gpu.destroyBuffer(upload.buffer)
            Memory.delete(upload)
            .buffers.removeAt(index)
        }

        if .bytes > budget - capacity
        {
            return null
        }

        let buffer = try gpu.createBuffer({size: capacity, usage: .CopySource, memory: .Upload}, [])
        defer #fail gpu.destroyBuffer(buffer)
        let bytes  = try gpu.mapBuffer(buffer)
        let upload = Memory.new!{ImageUpload}()
        upload.buffer = buffer
        upload.bytes  = bytes
        .buffers.add(upload)
        .bytes += bytes.count
        return upload
    }
}

// A ready request is either a decoded byte slice with its header or packed mips in a mapped
// buffer. Packed mips retain the pack's smallest-first order.
struct ImageUploadPart
{
    bytes:  [..] const u8
    mapped: maybe *ImageUpload
    first:  u32
    levels: u32
}
