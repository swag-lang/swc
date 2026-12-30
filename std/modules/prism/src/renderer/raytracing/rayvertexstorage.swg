#global internal

using Core, Core.Math

// Keeps the vertex data in a single allocation. Large arrays use a descriptor per range
// and a small storage table of the descriptor indices, so a ray can still index any vertex.
//
// Only the shaders of a device whose descriptors are short look for a range: see [[stageOf]].
struct RayVertexStorage
{
    data:        ElementArray = {concurrentRead: true}
    table:       ElementArray = {concurrentRead: true}
    descriptors: Array!{Descriptor}
    pageShift:   u32
}

impl RayVertexStorage
{
    // The file of the shaders that tells whether the vertices can have several ranges, then the same one when they can.
    const OneRange      = #run swagGeneratedFile("vertexpages.swg", #include("shaders/vertexpages.swg"))
    const SeveralRanges = #run severalRanges()

    private func severalRanges()->ShaderFiles
    {
        var source = String.from(cast(string, #include("shaders/vertexpages.swg")))
        let length = source.count
        source.replace("HasVertexPages = false", "HasVertexPages = true")
        Swag.assert(source.count != length)
        return swagGeneratedFile("vertexpages.swg", source.toString())
    }

    // Tells whether a device whose descriptors reach `descriptorBytes` bytes can need several ranges.
    //
    // The others reach nearly 4 GB, some ninety million vertices, and [[write]] fails past it.
    func hasPages(descriptorBytes: u64)->bool => descriptorBytes != 0 and descriptorBytes < 0xFFFF_0000

    // Returns the text of a stage for a device whose descriptors reach `descriptorBytes` bytes.
    func stageOf(text: string, descriptorBytes: u64)->String
    {
        var result = String.from(text)
        if hasPages(descriptorBytes)
        {
            result.replace(textOf(OneRange).toString(), textOf(SeveralRanges).toString())
        }

        return result
    }

    mtd const binding()->u32 => .pageShift != 0 ? .table.descriptor.index : .data.descriptor.index

    mtd write(device: IDevice, elements: [..] const Vector4, descriptorBytes: u64, kept = 0_u64, growing = false, source = BufferHandle{}, headroom = 0_u64) fail
    {
        if elements.count <= .data.count
        {
            if kept < elements.count
            {
                try .data.writeAt(device, kept, elements[kept until elements.count])
            }

            return
        }

        let limit    = descriptorBytes == 0 ? Swag.U64.Max : descriptorBytes / #sizeof(Vector4)
        let capacity = growing ? Math.max(elements.count, .data.count * 2) : elements.count + headroom
        let minimum  = headroom ? elements.count : 0
        var replacement: RayVertexStorage
        defer #fail replacement.release(device)

        var copyDevice: maybe *VulkanDevice
        if device is VulkanDevice as vulkan where kept
        {
            copyDevice = vulkan
        }

        let streamDestination = copyDevice?.capturesTransfers() orelse false
        var bytes: [..] const u8 = []
        if not copyDevice
        {
            bytes = Swag.makeSlice(cast([*] const u8, elements.buffer), elements.count * #sizeof(Vector4))
        }

        if elements.count <= limit
        {
            try replacement.data.replace(device, Math.min(capacity, limit), bytes, minimumCapacity: minimum, streamDestination: streamDestination)
        }
        else if not hasPages(descriptorBytes)
        {
            fail Errors.OverflowError{"the vertices of the traced scene are more than a buffer descriptor of the device can name"}
        }
        else
        {
            var pageSize = 1_u64
            while pageSize <= limit / 2
            {
                pageSize *= 2
                replacement.pageShift += 1
            }

            // Vulkan's storage descriptor offsets have a power-of-two alignment at most
            // 256 bytes. Align the ranges while keeping each inside the advertised limit.
            Swag.assert(pageSize * #sizeof(Vector4) >= 256)
            let {buffer: buffer, capacity: reserved} = try ElementArray.allocate(device, capacity, bytes, minimum, concurrentRead: true, streamDestination: streamDestination)
            replacement.data.buffer = buffer
            replacement.data.count  = reserved

            var indices: Array!{Vector4}
            let pages = (reserved + pageSize - 1) / pageSize
            for page in pages
            {
                let offset     = page * pageSize
                let count      = Math.min(pageSize, reserved - offset)
                let descriptor = try device.createBufferDescriptor(replacement.data.buffer,
                                                                   offset * #sizeof(Vector4),
                                                                   count * #sizeof(Vector4))
                replacement.descriptors.add(descriptor)
                indices.add({cast #bit (f32, descriptor.index), 0, 0, 0})
            }

            if device is VulkanDevice as vulkan where vulkan.capturesTransfers()
            {
                let bytes = Swag.makeSlice(cast([*] const u8, unwrap indices.buffer), indices.count * #sizeof(Vector4))
                try replacement.table.replace(device, indices.count, try vulkan.keepStreamPayload(bytes))
            }
            else
            {
                try replacement.table.write(device, indices.toSlice())
            }
        }

        if copyDevice
        {
            try replacement.data.writeAfterCopy(copyDevice, source.isValid() ? source : .data.buffer, elements, kept)
        }

        .release(device)
        deref me = #move replacement
    }

    mtd release(device: IDevice)
    {
        for descriptor in .descriptors
        {
            device.destroyDescriptor(descriptor)
        }

        .descriptors.clear()
        .data.release(device)
        .table.release(device)
        .pageShift = 0
    }
}
