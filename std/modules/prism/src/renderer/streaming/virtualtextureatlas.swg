#global internal
#global namespace Streaming

using Core, Core.Math, Core.Errors

private struct VirtualTextureSlot
{
    page: u32 // Page-table word or zero when free.
    touched: u64
}

// Owns a fixed-size atlas and a dense page table for one mounted texture.
// Refresh runs at an admission point between submissions. The last user on each queue orders
// the copies on Vulkan. Other backends defer publication until earlier readers complete.
#[Swag.NoCopy]
struct VirtualTextureAtlas
{
    private device:     maybe IDevice
    private source:     maybe *Pack.Source
    private layout:     Cook.VirtualTexture.Layout
    private texture:    TextureHandle
    private normalZ:    TextureHandle
    private table:      BufferHandle
    private sampler:    SamplerHandle
    private textureId:  Descriptor
    private normalZId:  Descriptor
    private tableId:    Descriptor
    private samplerId:  Descriptor
    private words:      Array!{u32}
    private slots:      Array!{VirtualTextureSlot}
    private users:      [3] SubmitTicket
    private tick:       u64
    private publication: u64
    private tailCount:  u32
    private width:      u32
    private height:     u32
    private format:     TextureFormat
    private gpuBytes:   u64
}

impl VirtualTextureAtlas
{
    // Mounts the pack once and pins its complete mip tail before exposing a binding.
    mtd open(device: IDevice, source: *Pack.Source, capacity: u32, budget: u64) fail
        where .device keeps device
        where .source keeps source
    {
        if .device
        {
            fail BadParameterError{"a virtual texture atlas is already open"}
        }

        let layout = try Cook.VirtualTexture.describe(source.packIndex())
        let tailCount = layout.levels() - layout.tailMip()
        if capacity < tailCount or not device.features().arrayTextures or not device.features().storageBuffers
        {
            fail BadParameterError{"a virtual texture atlas needs room for its tail and array textures"}
        }

        let extent = try layout.extent({0, 0, 0})
        let options = layout.options()
        let format = options.usage == .Color ? options.format.srgbVariant() : options.format
        let paired = format == .Bc5
        var atlas = TextureDesc{width: extent.storedWidth, height: extent.storedHeight,
                                format, mipmaps: false, dimension: .Array2D, layers: capacity}
        var offsets: [Shading.VirtualTextureMipWords] u32
        var wordCount = Shading.VirtualTextureFirstPageWord
        for mip in layout.levels()
        {
            offsets[mip] = wordCount
            let w = Math.max(layout.width() >> mip, 1)
            let h = Math.max(layout.height() >> mip, 1)
            wordCount += atlasPages(w) * atlasPages(h)
        }

        atlas.layers = Math.min(capacity, wordCount - Shading.VirtualTextureFirstPageWord)
        let tableDesc = BufferDesc{size: cast(u64, wordCount) * #sizeof(u32), usage: .Storage}
        var bytes = (try device.textureMemory(atlas)).size + (try device.bufferMemory(tableDesc)).size
        if paired
        {
            var plane = atlas
            plane.format = .Bc4
            bytes += (try device.textureMemory(plane)).size
        }

        if bytes > budget
        {
            fail BadParameterError{"the virtual texture atlas and table exceed their budget"}
        }

        .device    = device
        .source    = source
        .layout    = layout
        .width     = atlas.width
        .height    = atlas.height
        .format    = format
        .gpuBytes  = bytes
        .tailCount = tailCount
        defer #fail .close()

        .slots.resize(atlas.layers)
        .words.resize(wordCount)
        Slice.copy(.words.toSlice()[Shading.VirtualTextureHeaderWords until Shading.VirtualTextureFirstPageWord], offsets)
        .texture   = try createAtlasTexture(device, atlas)
        .textureId = try device.createTextureDescriptor(.texture)
        if paired
        {
            atlas.format = .Bc4
            .normalZ   = try createAtlasTexture(device, atlas)
            .normalZId = try device.createTextureDescriptor(.normalZ)
        }

        .sampler   = try device.createSampler({addressU: .ClampToEdge, addressV: .ClampToEdge, mipFilter: .None})
        .samplerId = try device.createSamplerDescriptor(.sampler)
        let binding = .binding()
        #assert(#sizeof(Shading.VirtualTextureBinding) == Shading.VirtualTextureHeaderWords * #sizeof(u32))
        Memory.copy(.words.storage(), ref binding, #sizeof(Shading.VirtualTextureBinding))
        let contents = cast([..] const u8, .words.toSlice())
        if device is VulkanDevice as vk
        {
            .table = try vk.createDeviceBuffer(tableDesc, contents, concurrentRead: true)
        }
        else
        {
            .table = try device.createBuffer(tableDesc, contents)
        }

        .tableId   = try device.createBufferDescriptor(.table, 0, tableDesc.size)
        for layer in tailCount
        {
            let mip  = layout.tailMip() + layer
            let page = try Cook.VirtualTexture.readPage(source, {mip, 0, 0})
            // An unreadable intermediate tail page can use its pinned ancestor too.
            if page.coord.mip == mip
            {
                try .publish(page.coord, page.extent, page.bytes.toSlice(), layer)
            }
        }
    }

    mtd opDrop() => .close()

    mtd close()
    {
        if let device = .device
        {
            for ref ticket in .users
            {
                discard catch device.wait(deref ticket)
                deref ticket = {}
            }

            device.destroyDescriptor(.samplerId)
            device.destroyDescriptor(.tableId)
            device.destroyDescriptor(.normalZId)
            device.destroyDescriptor(.textureId)
            device.destroySampler(.sampler)
            device.destroyBuffer(.table)
            device.destroyTexture(.normalZ)
            device.destroyTexture(.texture)
            .device = null
            .source = null
            .samplerId = {}
            .tableId   = {}
            .normalZId = {}
            .textureId = {}
            .sampler   = {}
            .table     = {}
            .normalZ   = {}
            .texture   = {}
            .words.clear()
            .slots.clear()
            .tick = 0
            .publication = 0
            .gpuBytes = 0
        }
    }

    mtd const allocatedBytes()->u64 => .gpuBytes
    mtd const revision()->u64 => .publication
    mtd const feedbackPageCount()->u32 => cast(u32, .words.count) - Shading.VirtualTextureFirstPageWord

    // Installs this mount's range of page IDs before any draw can sample it.
    mtd setFeedbackPageBase(base: u32) fail
    {
        try .writeWord(Shading.VirtualTextureFeedbackBaseWord, base)
    }

    mtd const feedbackCoord(offset: u32)->Cook.VirtualTexture.Coord
    {
        let word = offset + Shading.VirtualTextureFirstPageWord
        var mip = .layout.levels() - 1
        while word < .words[Shading.VirtualTextureHeaderWords + mip]
        {
            mip -= 1
        }

        let first = .words[Shading.VirtualTextureHeaderWords + mip]
        let columns = atlasPages(Math.max(.layout.width() >> mip, 1))
        let page = word - first
        return {mip, page % columns, page / columns}
    }

    mtd const binding()->Shading.VirtualTextureBinding
    {
        Swag.assert(.device)
        let options = .layout.options()
        return { [.textureId.index, .samplerId.index, .tableId.index, .normalZId.index],
                 [.layout.width(), .layout.height(), .layout.levels(), options.gutter],
                 [.width, .height, cast(u32, options.wrapS), cast(u32, options.wrapT)] }
    }

    // Records the submission that consumed the atlas. Older uses of the same queue retire with it.
    mtd noteUse(ticket: SubmitTicket)
    {
        let user = ref .users[cast(u32, ticket.queue)]
        if ticket.value > user.value
        {
            deref user = ticket
        }
    }

    mtd const feedbackId(coord: Cook.VirtualTexture.Coord)->u32
        => .words[Shading.VirtualTextureFeedbackBaseWord] + (.wordAt(coord) - Shading.VirtualTextureFirstPageWord)

    mtd const fineLayers()->u64 => .slots.count - .tailCount

    mtd const isResident(coord: Cook.VirtualTexture.Coord)->bool => .words[.wordAt(coord)] != 0

    mtd const resourceSize(name: string, coord: Cook.VirtualTexture.Coord)->u64 fail
    {
        let extent = try .layout.extent(coord)
        return Cook.VirtualTexture.pageResourceSize((unwrap .source).packIndex(), name, extent, .layout.options().format)
    }

    // Makes the addressed page more recent or loads it when there is a reusable layer.
    // Returns false if the atlas is busy, the only usable result is an ancestor, or all layers are pinned.
    mtd makeResident(coord: Cook.VirtualTexture.Coord)->bool fail
    {
        discard try .layout.extent(coord)
        if let entry = .words[.wordAt(coord)] where entry
        {
            .touch(entry - 1)
            return true
        }

        if not .canReplace()
        {
            return false
        }

        let page = try Cook.VirtualTexture.readPage(unwrap .source, coord)
        return (try .publishPage(page.coord, page.bytes.toSlice())) and .wordAt(page.coord) == .wordAt(coord)
    }

    // Publishes an exact page that has already been read, in order between its old and new users.
    mtd publishPage(coord: Cook.VirtualTexture.Coord, bytes: [..] const u8)->bool fail
    {
        let extent = try .layout.extent(coord)
        let word = .wordAt(coord)
        if let entry = .words[word] where entry
        {
            .touch(entry - 1)
            return true
        }

        if not .fineLayers()
        {
            return false
        }

        let device = unwrap .device
        if device is VulkanDevice as vk where not vk.capturesTransfers()
        {
            try vk.orderUploadsAfter(.users)
        }
        else if not .canReplace()
        {
            return false
        }

        let slot = .oldestLayer()
        if let previous = .slots[slot].page where previous
        {
            try .writeWord(previous, 0)
            .slots[slot] = {}
        }

        try .publish(coord, extent, bytes, slot)
        return true
    }

    private mtd const canReplace()->bool
    {
        let device = unwrap .device
        for ticket in .users where not device.isComplete(ticket)
        {
            return false
        }

        return .fineLayers() != 0
    }

    private mtd const wordAt(coord: Cook.VirtualTexture.Coord)->u32
    {
        let width = Math.max(.layout.width() >> coord.mip, 1)
        return .words[Shading.VirtualTextureHeaderWords + coord.mip] + coord.y * atlasPages(width) + coord.x
    }

    private mtd const oldestLayer()->u32
    {
        var oldest = .tailCount
        for layer in .tailCount until cast(u32, .slots.count)
        {
            if .slots[layer].touched < .slots[oldest].touched
            {
                oldest = layer
            }
        }

        return oldest
    }

    private mtd touch(layer: u32)
    {
        .tick += 1
        .slots[layer].touched = .tick
    }

    private mtd publish(coord: Cook.VirtualTexture.Coord, extent: Cook.VirtualTexture.Extent, bytes: [..] const u8, layer: u32) fail
    {
        let device = unwrap .device
        let first = .format.byteCount(extent.storedWidth, extent.storedHeight)
        try .uploadPlane(device, .texture, .format, extent, layer, bytes[until first])
        if .normalZ.isValid()
        {
            try .uploadPlane(device, .normalZ, .Bc4, extent, layer, bytes[first to])
        }

        // Publish only once both planes have been queued, in order before subsequent sampling.
        let word = .wordAt(coord)
        try .writeWord(word, layer + 1)
        .slots[layer].page = word
        .touch(layer)
    }

    private mtd const uploadPlane(device: IDevice, texture: TextureHandle, format: TextureFormat, extent: Cook.VirtualTexture.Extent, layer: u32, bytes: [..] const u8) fail
    {
        if extent.storedWidth == .width and extent.storedHeight == .height
        {
            try device.writeTexture({texture, layer: layer}, bytes)
            return
        }

        let block = format.isCompressed() ? 4_u32 : 1_u32
        let sourcePitch = format.byteCount(extent.storedWidth, block)
        let targetPitch = format.byteCount(.width, block)
        var padded: Array!{u8}
        padded.resize(format.byteCount(.width, .height))
        for y in extent.storedHeight / block
        {
            Memory.copy(padded.storage() + y * targetPitch, bytes.buffer + y * sourcePitch, sourcePitch)
        }

        try device.writeTexture({texture, layer: layer}, padded.toSlice())
    }

    private mtd writeWord(word, value: u32) fail
    {
        let device = unwrap .device
        try device.writeBuffer(.table, cast(u64, word) * #sizeof(u32), Swag.makeSlice(cast([*] const u8, ref value), #sizeof(u32)))
        .words[word] = value
        .publication += 1
    }
}

private func createAtlasTexture(device: IDevice, desc: TextureDesc)->TextureHandle fail
{
    if device is VulkanDevice as vk
    {
        return try vk.createDeviceTexture(desc, [], concurrentRead: true)
    }

    return try device.createTexture(desc, [])
}

private func atlasPages(texels: u32)->u32 => (texels - 1) / Cook.VirtualTexture.PageTexels + 1
