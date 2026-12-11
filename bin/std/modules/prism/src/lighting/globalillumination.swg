#global internal

using Core, Core.Math

// The GPU side of the probe volume of a renderer: the atlases of the probes' maps, their data,
// the constants the shaders read, and the results of the rays of each update.
//
// [[GlobalIllumination.prepare]] creates them for the layout of the settings, again when it
// changes, every probe fresh. [[GlobalIllumination.beginFrame]] then centers the cascades on the
// eye, chooses the probes the frame updates and writes the constants. Shading passes read the
// volume through [[GlobalIllumination.probeVolumeIndex]] and [[GlobalIllumination.probeDataIndex]],
// which `shaders/probesforward.glsl` reaches from the push constants of the light grid.
#[Swag.NoCopy]
struct GlobalIllumination
{
    volume:          ProbeVolume
    constants:       GpuProbeVolume
    irradiance:      TextureHandle     // Irradiance maps of every probe, Rgba16Float.
    visibility:      TextureHandle     // Mean and mean square distance maps of every probe, Rg16Float.
    irradianceEntry: Descriptor
    visibilityEntry: Descriptor
    sampler:         SamplerHandle     // Bilinear, clamped, without mips.
    samplerEntry:    Descriptor
    data:            BufferHandle      // Two texels per probe: offset and state, grid coordinate and updates.
    dataEntry:       Descriptor
    constantBuffer:  BufferHandle      // The GpuProbeVolume of the frame.
    constantEntry:   Descriptor
    rays:            BufferHandle      // One texel per ray of an update.
    raysEntry:       Descriptor
    active:          bool              // Whether the shading of the frame reads the probes.
    first:           u32               // First probe the frame updates.
}

impl GlobalIllumination
{
    mtd opDrop()
    {
        Swag.assert(not .data.isValid(), "release the global illumination before dropping it")
    }

    // Destroys every GPU resource; the volume starts again at the next preparation.
    mtd release(device: IDevice)
    {
        func destroy(device: IDevice, entry: Descriptor)
        {
            if entry.isValid()
            {
                device.destroyDescriptor(entry)
            }
        }

        destroy(device, .irradianceEntry)
        destroy(device, .visibilityEntry)
        destroy(device, .samplerEntry)
        destroy(device, .dataEntry)
        destroy(device, .constantEntry)
        destroy(device, .raysEntry)

        device.destroyTexture(.irradiance)
        device.destroyTexture(.visibility)
        device.destroySampler(.sampler)
        device.destroyBuffer(.data)
        device.destroyBuffer(.constantBuffer)
        device.destroyBuffer(.rays)
        .irradiance      = {}
        .visibility      = {}
        .sampler         = {}
        .data            = {}
        .constantBuffer  = {}
        .rays            = {}
        .irradianceEntry = {}
        .visibilityEntry = {}
        .samplerEntry    = {}
        .dataEntry       = {}
        .constantEntry   = {}
        .raysEntry       = {}
        .active          = false
        .volume          = {}
    }

    // Creates the resources of the layout of `settings` on `device`, unless they exist for it.
    //
    // Every probe starts fresh: zero maps and zero data, so it gives no light until it updates.
    mtd prepare(device: IDevice, settings: GlobalIlluminationSettings) fail
    {
        if .data.isValid() and not .volume.needsLayout(settings)
        {
            return
        }

        .release(device)
        defer #fail .release(device)
        .volume.setLayout(settings)

        let irradiance = .volume.atlasSize(ProbeVolume.IrradianceTexels)
        let visibility = .volume.atlasSize(ProbeVolume.VisibilityTexels)
        var zeros: Array!{u8}
        zeros.resize(cast(u64, Math.max(irradiance.width * irradiance.height * 8, visibility.width * visibility.height * 4)))
        .irradiance = try device.createTexture({width: irradiance.width, height: irradiance.height, format: .Rgba16Float, mipmaps: false},
                                               zeros[0 until irradiance.width * irradiance.height * 8])
        .visibility = try device.createTexture({width: visibility.width, height: visibility.height, format: .Rg16Float, mipmaps: false},
                                               zeros[0 until visibility.width * visibility.height * 4])
        .sampler    = try device.createSampler({addressU: .ClampToEdge, addressV: .ClampToEdge, mipFilter: .None})

        let probes = cast(u64, .volume.probeCount())
        .data           = try device.createBuffer(BufferDesc{size: probes * 32, usage: .Storage}, [])
        .constantBuffer = try device.createBuffer(BufferDesc{size: #sizeof(GpuProbeVolume), usage: .Storage}, [])
        .rays           = try device.createBuffer(BufferDesc{size: cast(u64, .volume.probesPerFrame) * .volume.raysPerProbe * 16, usage: .Storage}, [])

        .irradianceEntry = try device.createTextureDescriptor(.irradiance)
        .visibilityEntry = try device.createTextureDescriptor(.visibility)
        .samplerEntry    = try device.createSamplerDescriptor(.sampler)
        .dataEntry       = try device.createBufferDescriptor(.data, 0, 0)
        .constantEntry   = try device.createBufferDescriptor(.constantBuffer, 0, 0)
        .raysEntry       = try device.createBufferDescriptor(.rays, 0, 0)
    }

    // Centers the cascades on `eye`, chooses the probes this frame updates, and writes the
    // constants of the frame to the device.
    mtd beginFrame(device: IDevice, settings: GlobalIlluminationSettings, eye: Vector3) fail
    {
        .volume.follow(eye)
        let batch = .volume.schedule()
        .first = batch.first
        .volume.fillConstants(ref .constants, settings, batch.first, .volume.frame)
        .constants.atlases = [.irradianceEntry.index, .visibilityEntry.index, .samplerEntry.index, .dataEntry.index]
        try device.writeBuffer(.constantBuffer, 0, Swag.makeSlice(cast([*] const u8, ref .constants), #sizeof(GpuProbeVolume)))
        .active = true
    }

    // Returns the index of the volume constants in the buffer table, zero when shading does not
    // read the probes.
    mtd const probeVolumeIndex()->u32 => .active ? .constantEntry.index : 0

    // Returns the index of the probe data in the buffer table, zero when shading does not read
    // the probes.
    mtd const probeDataIndex()->u32 => .active ? .dataEntry.index : 0
}
