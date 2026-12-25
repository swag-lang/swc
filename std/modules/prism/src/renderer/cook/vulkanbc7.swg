#global internal

using Core, Core.Math

// Serializes use of a lazily opened cooking device. Loader workers never submit commands to
// the renderer's device, which has its own resources and submission thread.
#[Swag.NoCopy]
struct VulkanBc7Encoder
{
    mutex:      Swag.Mutex
    opened:     bool
    validation: bool
    device:     maybe *VulkanDevice
    pipeline:   PipelineHandle
}

impl VulkanBc7Encoder
{
    private const Source        = #run shaderText(#include("shaders/texturecook.bc7.comp"))
    private const SwagSource    = #run swagShader("fitBlock", "texturecook.bc7.swg", #include("shaders/texturecook.bc7.swg"))
    private const WorkgroupSize = 8_u32

    const Shaders = ShaderSources{glslCompute: Source, swagCompute: SwagSource, name: "texturecook.bc7.comp"}

    // Separates experimental packs when the shader changes.
    func identity()->u64 => Hash.xxHash64(Source)

    mtd opDrop()
    {
        if let device = .device
        {
            VulkanDevice.close(device)
        }
    }

    // Returns a base level in top-first BC7 order, or empty when the CPU should encode it.
    mtd tryEncode(image: Pixel.Image)->Array!{u8}
    {
        .mutex.lock()
        defer .mutex.unlock()
        if not .opened
        {
            .opened = true
            catch .open() { return {}; }
        }

        let device = .device
        if not device
        {
            return {}
        }

        let width      = cast(u32, image.width)
        let height     = cast(u32, image.height)
        let columns    = (width + 3) / 4
        let rows       = (height + 3) / 4
        let outputSize = TextureFormat.Bc7.byteCount(width, height)
        let groupsX    = (columns + WorkgroupSize - 1) / WorkgroupSize
        let groupsY    = (rows + WorkgroupSize - 1) / WorkgroupSize
        if image.pixels.count > device.limits.maxStorageBufferRange or
           outputSize > device.limits.maxStorageBufferRange or
           groupsX > device.limits.maxComputeWorkGroupCount[0] or
           groupsY > device.limits.maxComputeWorkGroupCount[1]
        {
            return {}
        }

        return catch .encode(device, image, outputSize, groupsX, groupsY) orelse Array!{u8}{}
    }

    private mtd open() fail
    {
        let directory = Path.combine(defaultCacheDirectory(), "texture-cook-vulkan")
        let device    = try VulkanDevice.open({cacheDirectory: directory, validation: .validation, shaderFallbacks: false})
        defer #fail VulkanDevice.close(device)
        let gpu: IDevice = device
        let pipeline     = try gpu.createComputePipeline({shaders: Shaders, pushConstantBytes: cast(u32, #sizeof(Shading.CookPush))})
        .pipeline = pipeline
        .device   = device
    }

    private mtd const encode(gpu: IDevice, image: Pixel.Image, outputSize: u64, groupsX, groupsY: u32)->Array!{u8} fail
    {
        let source = try gpu.createBuffer(BufferDesc{size: Math.max(image.pixels.count, 4), usage: .Storage}, image.pixels.toSlice())
        defer gpu.destroyBuffer(source)
        let sourceEntry = try gpu.createBufferDescriptor(source, 0, image.pixels.count)
        defer gpu.destroyDescriptor(sourceEntry)

        let output = try gpu.createBuffer(BufferDesc{size: outputSize, usage: .Storage | .CopySource}, [])
        defer gpu.destroyBuffer(output)
        let outputEntry = try gpu.createBufferDescriptor(output, 0, outputSize)
        defer gpu.destroyDescriptor(outputEntry)
        let readback = try gpu.createBuffer(BufferDesc{size: outputSize, usage: .CopyDest, memory: .Readback}, [])
        defer gpu.destroyBuffer(readback)

        var commands: CommandList
        commands.barrier(Barrier.ofBuffer(output, .AnyRead, .ShaderWrite))
        commands.setPipeline(.pipeline)
        commands.setPushConstants(Shading.CookPush{sourceEntry.index, outputEntry.index, cast(u32, image.width), cast(u32, image.height)})
        commands.dispatch(groupsX, groupsY)
        commands.barrier(Barrier.ofBuffer(output, .ShaderWrite, .CopySource))
        commands.copyBuffer(output, 0, readback, 0, outputSize)

        let lists: [1] *const CommandList = [ref commands]
        let ticket = try gpu.submit(SubmitDesc{queue: .Compute, lists: lists})
        try gpu.wait(ticket)
        try gpu.invalidateBuffer(readback, 0, outputSize)
        let bytes = try gpu.mapBuffer(readback)
        var result: #returntype
        result.add(bytes)
        return result
    }
}
