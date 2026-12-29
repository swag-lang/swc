#global internal
#global namespace Streaming

using Core, Core.Math, Core.Errors

private struct VirtualTextureSlot
{
    page: u32 // Page-table word or zero when free.
    touched: u64
}

struct VirtualTextureEviction
{
    atlas: maybe *VirtualTextureAtlas
}

struct VirtualTextureCacheSlot
{
    atlas:   maybe *VirtualTextureAtlas // The atlas must stay at this address until it closes.
    page:    u32
    touched: u64
}

// Physical fine layers for compatible color textures, replaced by least recent request.
#[Swag.NoCopy]
struct VirtualTexturePageCache
{
    desc:       TextureDesc
    texture:    TextureHandle
    entry:      Descriptor
    bytes:      u64
    slots:      Array!{VirtualTextureCacheSlot}
    references: u32
    tick:       u64
    users:      [3] SubmitTicket
}

impl VirtualTexturePageCache
{
    mtd const oldestLayer()->u32
    {
        var oldest = 0_u32
        for layer in 1 until cast(u32, .slots.count)
        {
            if .slots[layer].touched < .slots[oldest].touched
            {
                oldest = layer
            }
        }

        return oldest
    }

    mtd touch(layer: u32)
    {
        .tick += 1
        .slots[layer].touched = .tick
    }

    mtd release(atlas: *const VirtualTextureAtlas)
    {
        for ref slot in .slots where slot.atlas == atlas
        {
            deref slot = {}
        }

        .references -= 1
    }
}

// The caches used by a renderer. An unused cache is destroyed with its last texture binding.
#[Swag.NoCopy]
struct VirtualTextureCaches
{
    private entries: Array!{*VirtualTexturePageCache}
}

impl VirtualTextureCaches
{
    mtd acquire(device: IDevice, desc: TextureDesc, bytes: u64)->*VirtualTexturePageCache fail
    {
        for cache in .entries where cache.desc.format == desc.format and cache.desc.width == desc.width and
                                    cache.desc.height == desc.height and cache.desc.layers == desc.layers
        {
            cache.references += 1
            return cache
        }

        let texture = try createAtlasTexture(device, desc)
        defer #fail device.destroyTexture(texture)
        let entry = try device.createTextureDescriptor(texture)
        let cache = Memory.new!{VirtualTexturePageCache}()
        cache.desc       = desc
        cache.texture    = texture
        cache.entry      = entry
        cache.bytes      = bytes
        cache.references = 1
        cache.slots.resize(desc.layers)
        .entries.add(cache)
        return cache
    }

    mtd trim(device: IDevice)
    {
        var index = 0_u64
        while index < .entries.count
        {
            let cache = .entries[index]
            if cache.references
            {
                index += 1
                continue
            }

            device.destroyDescriptor(cache.entry)
            device.destroyTexture(cache.texture)
            Memory.delete(cache)
            .entries.removeAt(index)
        }
    }
}

// Owns a fixed-size atlas and a dense page table for one mounted texture.
// Refresh runs at an admission point between submissions. The last user on each queue orders
// the copies on Vulkan. Other backends defer publication until earlier readers complete.
#[Swag.NoCopy]
struct VirtualTextureAtlas
{
    private device:     maybe IDevice
    private source:     maybe *Pack.Source
    private cache:      maybe *VirtualTexturePageCache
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
    private packedTailHeight: u32
    private tailRows:   [Shading.VirtualTextureMipWords] u32
    private missingTailPages: u32
    private tailRepair: Array!{u8}
    private width:      u32
    private height:     u32
    private format:     TextureFormat
    private gpuBytes:   u64
}

impl VirtualTextureAtlas
{
    // Mounts the pack once and pins its complete mip tail before exposing a binding.
    mtd open(device: IDevice, source: *Pack.Source, capacity: u32, budget: u64, caches: maybe *VirtualTextureCaches = null) fail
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
        let tableBytes = (try device.bufferMemory(tableDesc)).size
        var bytes = (try device.textureMemory(atlas)).size + tableBytes
        if paired
        {
            var plane = atlas
            plane.format = .Bc4
            bytes += (try device.textureMemory(plane)).size
        }

        var cacheDesc: TextureDesc
        var cacheBytes: u64
        var packedTailHeight: u32
        var tailRows: [Shading.VirtualTextureMipWords] u32
        if caches and options.usage == .Color and atlas.layers > tailCount
        {
            var fine = atlas
            fine.layers -= tailCount
            var tail = atlas
            tail.layers = 1
            tail.height = 0
            for mip in layout.tailMip() until layout.levels()
            {
                tailRows[mip] = tail.height
                let page = try layout.extent({mip, 0, 0})
                tail.height += page.storedHeight
            }

            let local = (try device.textureMemory(tail)).size + tableBytes
            let shared = (try device.textureMemory(fine)).size
            if local <= budget and shared <= budget - local
            {
                atlas            = tail
                bytes            = local
                cacheDesc        = fine
                cacheBytes       = shared
                packedTailHeight = tail.height
            }
        }

        if bytes > budget
        {
            fail BadParameterError{"the virtual texture atlas and table exceed their budget"}
        }

        .device    = device
        .source    = source
        .layout    = layout
        .width     = extent.storedWidth
        .height    = extent.storedHeight
        .format    = format
        .gpuBytes  = bytes
        .tailCount = tailCount
        .packedTailHeight = packedTailHeight
        .tailRows  = tailRows
        defer #fail .close()

        if cacheBytes
        {
            .cache = try (unwrap caches).acquire(device, cacheDesc, cacheBytes)
        }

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
        #assert(#sizeof(Shading.VirtualTextureBinding) == Shading.VirtualTextureTailHeightWord * #sizeof(u32))
        Memory.copy(.words.storage(), ref binding, #sizeof(Shading.VirtualTextureBinding))
        if let cache = .cache
        {
            .words[Shading.VirtualTextureCacheWord] = cache.entry.index
        }

        if .packedTailHeight
        {
            try .openPackedTail(device, source)
        }

        let contents = cast([..] const u8, .words.toSlice())
        if device is VulkanDevice as vk
        {
            .table = try vk.createDeviceBuffer(tableDesc, contents, concurrentRead: true)
        }
        else
        {
            .table = try device.createBuffer(tableDesc, contents)
        }

        .tableId = try device.createBufferDescriptor(.table, 0, tableDesc.size)
        if .packedTailHeight
        {
            return
        }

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

            if let cache = .cache
            {
                cache.release(me)
                .cache = null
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
            .tailRepair.free()
            .missingTailPages = 0
            .packedTailHeight = 0
            .tick = 0
            .publication = 0
            .gpuBytes = 0
        }
    }

    mtd const ownedBytes()->u64 => .gpuBytes

    mtd const allocatedBytes()->u64 => .gpuBytes + (.cache ? .cache.bytes : 0)

    mtd const sharesFinePages(other: *const VirtualTextureAtlas)->bool
        => me == other or (.cache and .cache == other.cache)
    mtd const revision()->u64 => .publication
    mtd const feedbackPageCount()->u32 => cast(u32, .words.count) - Shading.VirtualTextureFirstPageWord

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
        keepVirtualTextureUse(.users, ticket)
        if let cache = .cache
        {
            keepVirtualTextureUse(cache.users, ticket)
        }
    }

    mtd const feedbackOffset(coord: Cook.VirtualTexture.Coord)->u32
        => .wordAt(coord) - Shading.VirtualTextureFirstPageWord

    mtd const fineLayers()->u64 => .cache ? .cache.slots.count : .slots.count - .tailCount

    mtd const isResident(coord: Cook.VirtualTexture.Coord)->bool => .words[.wordAt(coord)] != 0

    mtd const resourceSize(name: string, coord: Cook.VirtualTexture.Coord)->u64 fail
    {
        let extent = try .layout.extent(coord)
        return Cook.VirtualTexture.pageResourceSize((unwrap .source).packIndex(), name, extent, .layout.options().format)
    }

    // Makes the addressed page more recent or loads it when there is a reusable layer.
    // Returns false if the atlas is busy, the only usable result is an ancestor, or all layers are pinned.
    mtd makeResident(coord: Cook.VirtualTexture.Coord, eviction: maybe *VirtualTextureEviction = null)->bool fail
    {
        discard try .layout.extent(coord)
        if let entry = .words[.wordAt(coord)] where entry
        {
            .touchResident(entry)
            return true
        }

        if not .canReplace()
        {
            return false
        }

        let page = try Cook.VirtualTexture.readPage(unwrap .source, coord)
        return (try .publishPage(page.coord, page.bytes.toSlice(), eviction)) and .wordAt(page.coord) == .wordAt(coord)
    }

    // Publishes an exact page that has already been read, in order between its old and new users.
    mtd publishPage(coord: Cook.VirtualTexture.Coord, bytes: [..] const u8, eviction: maybe *VirtualTextureEviction = null)->bool fail
    {
        let extent = try .layout.extent(coord)
        let word = .wordAt(coord)
        if let entry = .words[word] where entry
        {
            .touchResident(entry)
            return true
        }

        if not .fineLayers()
        {
            return false
        }

        let device = unwrap .device
        if device is VulkanDevice as vk where not vk.capturesTransfers()
        {
            try vk.orderUploadsAfter(.cache ? .cache.users : .users)
        }
        else if not .canReplace()
        {
            return false
        }

        if coord.mip >= .layout.tailMip()
        {
            if .packedTailHeight
            {
                try .repairPackedTail(device, coord, extent, bytes)
            }
            else
            {
                try .publish(coord, extent, bytes, coord.mip - .layout.tailMip())
            }
            return true
        }

        if let cache = .cache
        {
            try .publishShared(cache, word, extent, bytes, eviction)
            return true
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

    // Place block-aligned tail pages in one layer and publish their row offsets with the table.
    private mtd openPackedTail(device: IDevice, source: *Pack.Source) fail
    {
        .words[Shading.VirtualTextureTailHeightWord] = .packedTailHeight
        var packed: Array!{u8}
        packed.resize(.format.byteCount(.width, .packedTailHeight))
        for mip in .layout.tailMip() until .layout.levels()
        {
            let page = try Cook.VirtualTexture.readPage(source, {mip, 0, 0})
            if page.coord.mip == mip
            {
                .copyPackedTailPage(packed.toSlice(), mip, page.extent, page.bytes.toSlice())
                .words[.wordAt(page.coord)] = .packedTailWord(mip)
                .publication += 1
            }
            else
            {
                .missingTailPages += 1
            }
        }

        try device.writeTexture({texture: .texture}, packed.toSlice())
        // Keep a CPU copy only while a missing page can still need to update the shared layer.
        if .missingTailPages
        {
            .tailRepair = #move packed
        }
    }

    private mtd repairPackedTail(device: IDevice, coord: Cook.VirtualTexture.Coord, extent: Cook.VirtualTexture.Extent,
                                 bytes: [..] const u8) fail
    {
        Swag.assert(.missingTailPages)
        .copyPackedTailPage(.tailRepair.toSlice(), coord.mip, extent, bytes)
        try device.writeTexture({texture: .texture}, .tailRepair.toSlice())
        try .writeWord(.wordAt(coord), .packedTailWord(coord.mip))
        .missingTailPages -= 1
        if not .missingTailPages
        {
            .tailRepair.free()
        }
    }

    private mtd const packedTailWord(mip: u32)->u32
        => Shading.VirtualTexturePackedTail | (.tailRows[mip] + 1)

    private mtd const copyPackedTailPage(target: [..] u8, mip: u32, extent: Cook.VirtualTexture.Extent,
                                         bytes: [..] const u8)
    {
        let block = .format.isCompressed() ? 4_u32 : 1_u32
        let sourcePitch = .format.byteCount(extent.storedWidth, block)
        let targetPitch = .format.byteCount(.width, block)
        let start = .tailRows[mip] / block
        for y in extent.storedHeight / block
        {
            Memory.copy(target.buffer + (start + y) * targetPitch, bytes.buffer + y * sourcePitch, sourcePitch)
        }
    }

    private mtd const canReplace()->bool
    {
        let device = unwrap .device
        let users = .cache ? .cache.users : .users
        for ticket in users where not device.isComplete(ticket)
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

    private mtd touchResident(entry: u32)
    {
        let layer = (entry & ~Shading.VirtualTextureCacheLayer) - 1
        if (entry & Shading.VirtualTextureCacheLayer) != 0
        {
            (unwrap .cache).touch(layer)
        }
        else if (entry & Shading.VirtualTexturePackedTail) == 0
        {
            .touch(layer)
        }
    }

    private mtd publishShared(cache: *VirtualTexturePageCache, word: u32, extent: Cook.VirtualTexture.Extent,
                              bytes: [..] const u8, eviction: maybe *VirtualTextureEviction) fail
    {
        let layer = cache.oldestLayer()
        let slot = ref cache.slots[layer]
        if let previous = slot.atlas
        {
            try previous.writeWord(slot.page, 0)
            if eviction
            {
                eviction.atlas = previous
            }

            deref slot = {}
        }

        try .uploadPlane(unwrap .device, cache.texture, .format, extent, layer, bytes)
        try .writeWord(word, Shading.VirtualTextureCacheLayer | (layer + 1))
        slot.atlas = me
        slot.page  = word
        cache.touch(layer)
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

private func keepVirtualTextureUse(users: [..] SubmitTicket, ticket: SubmitTicket)
{
    let user = ref users[cast(u32, ticket.queue)]
    if ticket.value > user.value
    {
        deref user = ticket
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
