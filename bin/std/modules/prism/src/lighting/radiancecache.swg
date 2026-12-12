#global internal

using Core, Core.Math

// World-space cache cells store the mean radiance returned by probe rays that hit them.
struct RadianceCacheCell
{
    position: [3] s32
    radiance: Vector3
    samples:  u32
    occupied: bool
}

// CPU model of the fixed-capacity cache, used to test the shader's hashing and probing rules.
struct RadianceCacheModel
{
    cells: Array!{RadianceCacheCell}
}

internal impl RadianceCacheCell
{
    const ProbeLimit  = 16_u32
    const SampleLimit = 4096_u32

    // Converts a world position to a half-meter cell, matching the cache shader.
    func at(position: Vector3)->[3] s32
    {
        return [Math.floorS32(position.x * 2), Math.floorS32(position.y * 2), Math.floorS32(position.z * 2)]
    }

    // Hashes signed cell coordinates to a repeatable bucket.
    func hash(position: [3] s32)->u32
    {
        var value = cast(u32, position[0]) * 73856093_u32
        value ^= cast(u32, position[1]) * 19349663_u32
        value ^= cast(u32, position[2]) * 83492791_u32
        value ^= value >> 16
        value *= 2246822519_u32
        value ^= value >> 13
        return value
    }
}

internal impl RadianceCacheModel
{
    // Creates an empty table whose capacity is a power of two.
    mtd init(capacity: u32)
    {
        Swag.assert(capacity >= 2 and (capacity & (capacity - 1)) == 0)
        .cells.resize(capacity)
    }

    // Adds `radiance` to the cell, or returns false when every bucket is occupied.
    mtd update(position: [3] s32, radiance: Vector3)->bool
    {
        let mask = cast(u32, .cells.count - 1)
        let base = RadianceCacheCell.hash(position) & mask
        for offset in Math.min(cast(u32, .cells.count), RadianceCacheCell.ProbeLimit)
        {
            let index = (base + cast(u32, offset)) & mask
            var cell  = ref .cells[index]
            if not cell.occupied
            {
                cell.position = position
                cell.radiance = radiance
                cell.samples  = 1
                cell.occupied = true
                return true
            }

            if cell.position == position
            {
                if cell.samples >= RadianceCacheCell.SampleLimit
                {
                    cell.samples /= 2
                }

                cell.radiance += (radiance - cell.radiance) / cast(f32, cell.samples + 1)
                cell.samples  += 1
                return true
            }
        }

        return false
    }

    // Returns the mean radiance stored for `position`.
    mtd const lookup(position: [3] s32, result: *Vector3)->bool
    {
        let mask = cast(u32, .cells.count - 1)
        let base = RadianceCacheCell.hash(position) & mask
        for offset in Math.min(cast(u32, .cells.count), RadianceCacheCell.ProbeLimit)
        {
            let cell = .cells[(base + cast(u32, offset)) & mask]
            if not cell.occupied
            {
                return false
            }

            if cell.position == position
            {
                deref result = cell.radiance
                return true
            }
        }

        return false
    }
}

// Owns the persistent shader table of world-space radiance cells.
struct RadianceCache
{
    buffer:     BufferHandle
    descriptor: Descriptor
}

internal impl RadianceCache
{
    const Capacity = 4096_u32

    // Each entry is two uvec4 values: cell coordinates and publication state, then fixed-point
    // radiance sums and the sample count.
    const EntryBytes = 32_u64

    mtd prepare(device: IDevice) fail
    {
        if .buffer.isValid()
        {
            return
        }

        var zeros: Array!{u8}
        zeros.resize(cast(u64, Capacity) * EntryBytes)
        .buffer     = try device.createBuffer(BufferDesc{size: cast(u64, Capacity) * EntryBytes, usage: .Storage}, zeros.toSlice())
        .descriptor = try device.createBufferDescriptor(.buffer, 0, 0)
    }

    // Forgets samples from the previous scene after a renderer uploads another one.
    mtd clear(device: IDevice) fail
    {
        if not .buffer.isValid()
        {
            return
        }

        var zeros: Array!{u8}
        zeros.resize(cast(u64, Capacity) * EntryBytes)
        try device.writeBuffer(.buffer, 0, zeros.toSlice())
    }

    mtd release(device: IDevice)
    {
        if .descriptor.isValid()
        {
            device.destroyDescriptor(.descriptor)
        }

        if .buffer.isValid()
        {
            device.destroyBuffer(.buffer)
        }

        .descriptor = {}
        .buffer     = {}
    }
}
