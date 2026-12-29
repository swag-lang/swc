#global public

using Core, Core.Errors

#[Swag.NoCopy]
internal struct VirtualTextureMount
{
    source: Streaming.Pack.Source
    atlas:  Streaming.VirtualTextureAtlas
    first:  u32
    failed: BitArray
}

impl Renderer
{
    // Binds a cooked virtual base-color map to an uploaded scene material.
    //
    // Cook the pack with color usage using [[Prism.Cook.VirtualTexture.cook]]. The renderer
    // pins the coarse mip tail before replacing the binding. The budget counts the new atlas
    // and its page table in device bytes. Capacity limits the layers including the pinned tail.
    // Replace or remove the binding on the renderer's thread between draws. Uploading another
    // scene releases these bindings.
    //
    // For material zero of an uploaded scene, bind the pack and request its first fine page.
    //
    // ```swag
    // try renderer.bindVirtualBaseColor(0, "atlas.swagpack", capacity: 16, budget: 8 * 1024 * 1024)
    // discard try renderer.requestVirtualBaseColorPage(0, {0, 0, 0})
    // ```
    mtd bindVirtualBaseColor(material: u32, path: string, capacity: u32, budget: u64) fail
    {
        if material >= .materials.count or material == .defaultMaterial
        {
            fail BadParameterError{"the virtual base-color binding needs an uploaded material"}
        }

        let index = try Streaming.Pack.Index.load(path)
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

        let mount = Memory.new!{VirtualTextureMount}()
        defer #fail Memory.delete(mount)
        mount.source.open(index, path, .packFiles)
        try mount.atlas.open(.device, ref mount.source, capacity, budget)
        let count = mount.atlas.feedbackPageCount()
        let first = .nextVirtualTexturePage
        if first > Swag.U32.Max - count
        {
            fail BadParameterError{"the renderer has used all its virtual texture feedback page IDs"}
        }

        try mount.atlas.setFeedbackPageBase(first)
        .unbindVirtualBaseColor(material)
        .stopVirtualTextureLoads()
        mount.first = first
        discard .virtualTextureMounts.add(material, mount)
        .virtualTextureRanges.add({first, count, material})
        .nextVirtualTexturePage += count
        .virtualTextureEpoch += 1
        .materialTable[material].virtualBaseColor = mount.atlas.binding().sources.z
        .markVirtualBaseColorChanged(material)
    }

    // Removes the material's virtual base-color map and restores its authored material binding.
    mtd unbindVirtualBaseColor(material: u32)
    {
        if let found = .virtualTextureMounts.tryFind(material)
        {
            .materialTable[material].virtualBaseColor = 0
            .markVirtualBaseColorChanged(material)
            .stopVirtualTextureLoads()
            .dropVirtualTexture(found.value)
            .virtualTextureMounts.remove(material)
            for range, index in .virtualTextureRanges where range.material == material
            {
                .virtualTextureRanges.removeAt(index)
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
            let atlas = ref found.value.atlas
            .noteVirtualTextureUsers(atlas)

            let before = atlas.revision()
            defer
            {
                if atlas.revision() != before
                {
                    .markVirtualBaseColorChanged(material)
                }
            }

            return try atlas.makeResident(coord)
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
        for _, mount in .virtualTextureMounts
        {
            .dropVirtualTexture(mount)
        }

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

    internal mtd markVirtualBaseColorChanged(material: u32)
    {
        .imagePublication += 1
        .materialTable[material].imagePublication = imagePublicationWords(.imagePublication)
        .retexturedCasters.add(material)
        .markMaterial(material)
    }

    private mtd const dropVirtualTexture(mount: *VirtualTextureMount)
    {
        .noteVirtualTextureUsers(ref mount.atlas)

        Memory.delete(mount)
    }
}
