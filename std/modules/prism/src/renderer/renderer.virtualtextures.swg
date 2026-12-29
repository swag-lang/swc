#global public

using Core, Core.Errors

#[Swag.NoCopy]
internal struct VirtualTextureMount
{
    source:    Streaming.Pack.Source
    atlas:     Streaming.VirtualTextureAtlas
    stamp:     Cook.SourceStamp
    capacity:  u32
    shareFinePages: bool
    first:     u32          // First page ID from the mount's first binding, used to share reads.
    materials: Array!{u32} // Materials that currently read this allocation.
    failed:    BitArray
}

impl Renderer
{
    // Binds a cooked virtual base-color map to an uploaded scene material.
    //
    // Cook the pack with color usage using [[Prism.Cook.VirtualTexture.cook]]. The renderer
    // pins the coarse mip tail before replacing the binding. The budget counts the new atlas
    // and its page table in device bytes. Capacity limits the page count including the pinned tail.
    // Materials with the same file version and layer capacity may share that allocation and its
    // resident pages. Set `shareFinePages` to also share a fine-page cache with packs of the same
    // format, stored extent and fine capacity. When the shared allocation fits the budget,
    // each pack stores its own coarse mip tail in one layer. The cache replaces the least
    // recently requested page. The binding charges its tail, table and the whole cache
    // against `budget`. Replace or remove the binding on the renderer's thread between draws.
    // Uploading another scene releases these bindings.
    //
    // For material zero of an uploaded scene, bind the pack and request its first fine page.
    //
    // ```swag
    // try renderer.bindVirtualBaseColor(0, "atlas.swagpack", capacity: 16, budget: 8 * 1024 * 1024)
    // discard try renderer.requestVirtualBaseColorPage(0, {0, 0, 0})
    // ```
    mtd bindVirtualBaseColor(material: u32, path: string, capacity: u32, budget: u64, shareFinePages = false) fail
    {
        if material >= .materials.count or material == .defaultMaterial
        {
            fail BadParameterError{"the virtual base-color binding needs an uploaded material"}
        }

        let absolute = try Path.absolute(path)
        let file = absolute.toString()
        let before = catch Cook.SourceIndex.stampOf(file) orelse Cook.SourceStamp{}
        let index = try Streaming.Pack.Index.load(file)
        let after = catch Cook.SourceIndex.stampOf(file) orelse Cook.SourceStamp{}
        let stamp = sameVirtualTextureFile(before, after) ? after : Cook.SourceStamp{}
        let layout = try Cook.VirtualTexture.describe(ref index)
        if layout.options().usage != .Color
        {
            fail BadParameterError{"a virtual base-color pack needs color usage"}
        }

        if not .packFiles
        {
            .packFiles = Memory.new!{Streaming.FileSource}()
            deref .packFiles = Streaming.FileSource.create()
        }

        let previous = .virtualTextureMounts.tryFind(material)
        let shared = .findVirtualTextureAsset(file, stamp, capacity, budget, shareFinePages, previous ? previous.value : null)
        let mount = shared orelse Memory.new!{VirtualTextureMount}()
        defer #fail
        {
            if not shared
            {
                Memory.delete(mount)
                .virtualTextureCaches.trim(.device)
            }
        }

        if not shared
        {
            // A replacement may have published a new file under the same name.
            .packFiles.reopen(file)
            mount.source.open(index, file, .packFiles)
            try mount.atlas.open(.device, ref mount.source, capacity, budget, shareFinePages ? ref .virtualTextureCaches : null)
            mount.stamp          = stamp
            mount.capacity       = capacity
            mount.shareFinePages = shareFinePages
        }

        let count = mount.atlas.feedbackPageCount()
        let first = .nextVirtualTexturePage
        if first > Swag.U32.Max - count
        {
            fail BadParameterError{"the renderer has used all its virtual texture feedback page IDs"}
        }

        .unbindVirtualBaseColor(material)
        .stopVirtualTextureLoads()
        if not shared
        {
            mount.first = first
            .virtualTextureAssets.add(mount)
        }

        mount.materials.add(material)
        discard .virtualTextureMounts.add(material, mount)
        .virtualTextureRanges.add({first, count, material})
        .nextVirtualTexturePage += count
        .virtualTextureEpoch += 1
        .materialTable[material].virtualBaseColor    = mount.atlas.binding().sources.z
        .materialTable[material].virtualFeedbackBase = first
        .markVirtualBaseColorChanged(material)
    }

    // Removes the material's virtual base-color map and restores its authored material binding.
    mtd unbindVirtualBaseColor(material: u32)
    {
        if let found = .virtualTextureMounts.tryFind(material)
        {
            let mount = found.value
            .materialTable[material].virtualBaseColor    = 0
            .materialTable[material].virtualFeedbackBase = 0
            .markVirtualBaseColorChanged(material)
            .stopVirtualTextureLoads()
            .virtualTextureMounts.remove(material)
            mount.materials.remove(material)

            if mount.materials.isEmpty()
            {
                .virtualTextureAssets.remove(mount)
                .dropVirtualTexture(mount)
            }

            for range, index in .virtualTextureRanges where range.material == material
            {
                .virtualTextureRanges.removeAtOrdered(index)
                break
            }

            .virtualTextureEpoch += 1
        }
    }

    // Reads and uploads one exact page of a bound virtual base-color map synchronously.
    //
    // Returns false if the atlas is still in use, the address could only use an ancestor,
    // or there is no binding or unpinned capacity. A mounted page can replace the least
    // recently requested unpinned page. An out-of-range coordinate fails.
    mtd requestVirtualBaseColorPage(material: u32, coord: Cook.VirtualTexture.Coord)->bool fail
    {
        if let found = .virtualTextureMounts.tryFind(material)
        {
            let mount = found.value
            let atlas = ref mount.atlas
            .noteVirtualTextureUsers(atlas)

            let before = atlas.revision()
            var eviction: Streaming.VirtualTextureEviction
            defer
            {
                .markVirtualTexturePageUpdate(mount, before, eviction)
            }
            return try atlas.makeResident(coord, ref eviction)
        }

        return false
    }

    internal mtd trackVirtualTextureUse(ticket: SubmitTicket)
    {
        if not .virtualTextureMounts.isEmpty()
        {
            let previous = ref .virtualTextureUsers[cast(u32, ticket.queue)]
            if ticket.value > previous.value
            {
                deref previous = ticket
            }
        }
    }

    internal mtd releaseVirtualTextures()
    {
        .stopVirtualTextureLoads()
        for mount in .virtualTextureAssets
        {
            .dropVirtualTexture(mount)
        }

        .virtualTextureAssets.clear()
        .virtualTextureMounts.clear()
        .virtualTextureRanges.clear()
        .nextVirtualTexturePage = 1
        .virtualTextureEpoch += 1
        for ref ticket in .virtualTextureUsers
        {
            deref ticket = {}
        }
    }

    internal mtd const noteVirtualTextureUsers(atlas: *Streaming.VirtualTextureAtlas)
    {
        for ticket in .virtualTextureUsers
        {
            atlas.noteUse(ticket)
        }
    }

    internal mtd markVirtualTexturePageUpdate(mount: *const VirtualTextureMount, before: u64, eviction: Streaming.VirtualTextureEviction)
    {
        if mount.atlas.revision() != before
        {
            .markVirtualTextureContentsChanged(mount)
        }

        if let prior = eviction.atlas where prior != ref mount.atlas
        {
            for previous in .virtualTextureAssets where ref previous.atlas == prior
            {
                .markVirtualTextureContentsChanged(previous)
                break
            }
        }
    }

    private mtd markVirtualTextureContentsChanged(mount: *const VirtualTextureMount)
    {
        for material in mount.materials
        {
            .markVirtualBaseColorChanged(material)
        }
    }

    private mtd markVirtualBaseColorChanged(material: u32)
    {
        .imagePublication += 1
        .materialTable[material].imagePublication = imagePublicationWords(.imagePublication)
        .retexturedCasters.add(material)
        .markMaterial(material)
    }

    private mtd const findVirtualTextureAsset(path: string, stamp: Cook.SourceStamp, capacity: u32, budget: u64,
                                             shareFinePages: bool, previous: maybe *VirtualTextureMount)->maybe *VirtualTextureMount
    {
        if stamp.identity
        {
            for mount in .virtualTextureAssets where mount != previous and mount.capacity == capacity and
                                                      mount.shareFinePages == shareFinePages and mount.atlas.allocatedBytes() <= budget
            {
                if mount.source.path == path and sameVirtualTextureFile(mount.stamp, stamp)
                {
                    return mount
                }
            }
        }

        return null
    }

    private mtd dropVirtualTexture(mount: *VirtualTextureMount)
    {
        .noteVirtualTextureUsers(ref mount.atlas)
        Memory.delete(mount)
        .virtualTextureCaches.trim(.device)
    }
}

private func sameVirtualTextureFile(first, second: Cook.SourceStamp)->bool
    => first.identity != 0 and first.identity == second.identity and first.size == second.size and first.modified == second.modified
