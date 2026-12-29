#global #[Swag.StrictSafety]
#global public

using Core

// A range of an [[Gpu.UploadRing]] the CPU fills, then a copy reads.
struct UploadAllocation
{
    public
    {
        buffer: BufferHandle     // Upload buffer of the ring.
        offset: u64              // Byte offset of the range in `buffer`.
        bytes:  [..] u8          // Mapped bytes of the range, valid until its frame slot comes back.
    }
}

// Stages CPU data on its way to device memory, one region per frame in flight.
//
// The ring owns one buffer of upload memory, split into one region per slot of a
// [[Gpu.FrameRing]]. A frame allocates ranges linearly in the region of its slot, writes them,
// flushes them, and records copies from them into device buffers or textures, on the transfer
// queue for streaming or on the graphics queue for per-frame data. The region is written again
// only when the frame ring gives the slot back, once the GPU has finished reading it, so a steady
// frame allocates nothing and never waits on a copy it just recorded.
#[Swag.NoCopy]
struct UploadRing
{
    device:     maybe IDevice = null
    buffer:     BufferHandle
    mapped:     [..] u8       = []
    regionSize: u64
    region:     u64     // Byte offset of the current region.
    used:       u64     // Bytes allocated in the current region.
    flushed:    u64     // Bytes of the current region already flushed.
}

impl UploadRing
{
    // Creates a ring of `regions` regions of `regionSize` bytes on `device`.
    //
    // Give it as many regions as the frame ring has slots.
    func create(device: IDevice, regionSize: u64, regions: u32)->UploadRing fail
    {
        Swag.assert(regionSize > 0 and regions > 0, "an upload ring needs a region")
        let buffer = try device.createBuffer(BufferDesc{size: regionSize * regions, usage: .CopySource, memory: .Upload}, [])
        defer #fail device.destroyBuffer(buffer)
        let mapped = try device.mapBuffer(buffer)
        return {device: device, buffer: buffer, mapped: mapped, regionSize: regionSize}
    }

    mtd opDrop()
    {
        if .buffer.isValid()
        {
            (unwrap .device).destroyBuffer(.buffer)
        }
    }

    // Starts filling the region of frame slot `slot`, forgetting what it held.
    //
    // Call it after [[Gpu.FrameRing.begin]] returned `slot`.
    mtd begin(slot: u32)
    {
        .region  = .regionSize * slot
        .used    = 0
        .flushed = 0
        Swag.assert(.region + .regionSize <= .mapped.count, "the slot has no region in the upload ring")
    }

    // Returns `size` bytes of the current region aligned to `alignment`, a power of two.
    //
    // Fails when the region has no room left: the frame stages more than the ring was sized for.
    mtd allocate(size: u64, alignment: u64 = 16)->UploadAllocation fail
    {
        let start = (.used + alignment - 1) & ~(alignment - 1)
        if start + size > .regionSize
        {
            fail Errors.BadParameterError{"the upload ring region of this frame is full"}
        }

        .used = start + size
        let offset = .region + start
        return {.buffer, offset, .mapped[offset until offset + size]}
    }

    // Makes the ranges allocated since the last flush visible to the GPU.
    //
    // Call it after writing them and before submitting the copies that read them.
    mtd flush() fail
    {
        if .used > .flushed
        {
            try (unwrap .device).flushBuffer(.buffer, .region + .flushed, .used - .flushed)
            .flushed = .used
        }
    }

    // Returns the bytes allocated in the current region.
    mtd const usedBytes()->u64 => .used
}
