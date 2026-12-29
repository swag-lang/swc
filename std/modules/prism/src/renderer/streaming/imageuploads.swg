#global internal

using Core

// A mapped upload buffer is lent to one load. The loader releases it on its own thread;
// only the device thread records copies, tests the GPU timeline and reuses the buffer.
#[Swag.NoCopy]
struct MappedUpload
{
    buffer:        BufferHandle
    bytes:         [..] u8 = []
    released:      Swag.AtomicFlag
    submitted:     u64
    stagingCharge: u64
}

#[Swag.NoCopy]
struct MappedUploadPool
{
    device:       maybe *VulkanDevice
    buffers:      Array!{*MappedUpload}
    bytes:        u64
    budget:       u64 = 64 * 1024 * 1024
    shared:       maybe *Streaming.StagingBudget
    chargedBytes: u64
}

impl MappedUploadPool
{
    // Called after the loader has returned all its borrows. Device destruction handles any
    // last copies still on the GPU timeline.
    mtd opDrop()
    {
        .shared?.change(0, .chargedBytes, 0, 0)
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

    // A loader callback only marks its lease returned. The owner adjusts shared
    // admission after that callback, without taking any locks on the callback thread.
    mtd reclaimCharges()
    {
        if let shared = .shared where .chargedBytes
        {
            var returned = 0_u64
            for upload in .buffers where upload.released.isRaised() and upload.stagingCharge
            {
                returned += upload.stagingCharge
                upload.stagingCharge = 0
            }

            .chargedBytes -= returned
            shared.change(0, returned, 0, 0)
        }
    }

    mtd acquire(size: u64)->maybe *MappedUpload fail
        where ends .buffers
    {
        .reclaimCharges()
        let device        = unwrap .device
        let gpu:  IDevice = device
        let completed     = device.graphicsCompleted()
        let capacity      = Memory.align(size, 4096)
        // A release can arrive after the sweep. Its charge must be returned before reuse.
        var best: maybe *MappedUpload
        for upload in .buffers where upload.released.isRaised() and not upload.stagingCharge and upload.submitted <= completed
        {
            if upload.bytes.count >= capacity and (not best or upload.bytes.count < best.bytes.count)
            {
                best = upload
            }
        }

        var charge = .shared ? (best ? best.bytes.count : capacity) : 0
        if charge and not .shared!.tryReserveSpare(charge)
        {
            return null
        }

        defer
        {
            if charge
            {
                .shared!.change(0, charge, 0, 0)
            }
        }

        if best
        {
            best.released.reset()
            best.submitted = 0
            best.stagingCharge = charge
            .chargedBytes += charge
            charge = 0
            return best
        }

        let budget = Math.max(.budget, capacity)
        var index  = 0_u64
        while .bytes > budget - capacity and index < .buffers.count
        {
            let upload = .buffers[index]
            if not upload.released.isRaised() or upload.stagingCharge or upload.submitted > completed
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
        let upload = Memory.new!{MappedUpload}()
        upload.buffer        = buffer
        upload.bytes         = bytes
        upload.stagingCharge = charge
        .chargedBytes += charge
        charge = 0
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
    mapped: maybe *MappedUpload
    first:  u32
    levels: u32
}
