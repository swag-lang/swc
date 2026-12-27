#global internal

using Core, Core.Math, Gpu

#assert(#sizeof(Shading.BakedLightVolumeData) == 9 * #sizeof(Vector4))

// The persistent GPU copy of one author-supplied volume.
struct BakedLightVolumeTable
{
    buffer:   ElementArray = {concurrentRead: true}
    textures: [8] TextureHandle
    entries:  [8] Descriptor
    bytes:    u64
}

impl BakedLightVolumeTable
{
    mtd upload(renderer: *Renderer, volume: *const BakedLightVolume) fail
    {
        let device = renderer.device
        if volume.indirection.isEmpty() or
           not device.features().volumeTextures or
           not device.features().samplesFormat(.Rg11B10Float)
        {
            return
        }

        try .uploadTexture(device, 0, volume.gridSize, .Rgba8, volume.indirection.toSlice())
        try .uploadTexture(device, 1, volume.atlasSize, .Rg11B10Float, volume.ambient.toSlice())
        for ref layer, index in volume.coefficients
        {
            try .uploadTexture(device, index + 2, volume.atlasSize, .Rgba8, layer.toSlice())
        }

        let extent = volume.bounds.size()
        let origin = volume.bounds.min
        let record = Shading.BakedLightVolumeData{
            worldToVolume: columnsOf(volume.worldToVolume),
            origin: [origin.x, origin.y, origin.z, cast(f32, volume.brickSize)],
            inverseSpan: [1 / extent.x, 1 / extent.y, 1 / extent.z, 0],
            sources: [.entries[0].index, .entries[1].index, renderer.clampEntry.index, 0],
            coefficients0: [.entries[2].index, .entries[3].index, .entries[4].index, 0],
            coefficients1: [.entries[5].index, .entries[6].index, .entries[7].index, 0]}
        let rows = Swag.makeSlice(cast([*] const Vector4, cast(*const void, ref record)), 9)
        try .buffer.write(device, rows)
    }

    private mtd uploadTexture(device: IDevice, index: u64, size: [3] u32, format: TextureFormat, bytes: [..] const u8) fail
    {
        .textures[index] = try device.createTexture({width: size[0], height: size[1], depth: size[2], format,
                                                     dimension: .Texture3D, mipmaps: false},
                                                    bytes)
        .entries[index] = try device.createTextureDescriptor(.textures[index])
        .bytes += bytes.count
    }

    mtd release(device: IDevice)
    {
        for texture, index in .textures where texture.isValid()
        {
            device.destroyDescriptor(.entries[index])
            device.destroyTexture(texture)
        }

        .buffer.release(device)
        deref me = {}
    }
}
