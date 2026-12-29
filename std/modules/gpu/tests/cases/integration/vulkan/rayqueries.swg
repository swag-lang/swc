#global private

using Core, Vulkan

// A device opened without ray queries reports none and still runs work under validation.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect VulkanDevice.open({validation: true, rayQueries: false, shaderFallbacks: false})
    defer
    {
        let messages = device.stats().validationMessages
        VulkanDevice.close(device)
        Swag.require(messages == 0, "the Vulkan validation layer reported messages")
    }

    let gpu: IDevice = device
    Swag.require(not gpu.features().rayQuery)
    let target = expect gpu.createTarget({width: 8, height: 8})
    defer gpu.destroyTarget(target)
    var list: CommandList
    list.beginPass(target, {})
    list.endPass()
    expect gpu.wait(expect gpu.submit({lists: [ref list]}))
}


private const TestScratchFloor = 2_u64 * 1024 * 1024
var g_ProxyBuildSizes: maybe PFN_vkGetAccelerationStructureBuildSizesKHR

#[Swag.CallingConvention(.C)]
func boundedProxyBuildSizes(device: VkDevice, buildType: VkAccelerationStructureBuildTypeKHR,
                            info: maybe *const VkAccelerationStructureBuildGeometryInfoKHR,
                            counts: maybe [*] const u32, result: maybe *VkAccelerationStructureBuildSizesInfoKHR)
{
    (unwrap g_ProxyBuildSizes)(device, buildType, info, counts, result)
    let sizes = unwrap result
    sizes.buildScratchSize = Math.max(sizes.buildScratchSize, TestScratchFloor)
}

private impl Vulkan.DeviceTable
{
    mtd setProxyBuildSizes(entry: maybe PFN_vkGetAccelerationStructureBuildSizesKHR)
    {
        .vkGetAccelerationStructureBuildSizesKHR = entry
    }
}

// The batch owns its build workspace through its fence. The completed BLAS can be rebuilt
// through the normal command path after the temporary workspace has been returned.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect VulkanDevice.open({validation: true, shaderFallbacks: false})
    defer VulkanDevice.close(device)
    let gpu: IDevice = device
    if not gpu.features().rayQuery
    {
        return
    }

    // Keep a material scratch cost on software Vulkan as well as dedicated adapters.
    let sizes = device.vkd.vkGetAccelerationStructureBuildSizesKHR
    g_ProxyBuildSizes = sizes
    device.vkd.setProxyBuildSizes(ref boundedProxyBuildSizes)
    defer device.vkd.setProxyBuildSizes(sizes)

    const Triangles = 8192_u32
    const Count     = 12_u32
    var positions: Array!{f32}
    positions.resize(Triangles * 9)
    for triangle in Triangles
    {
        let x = cast(f32, triangle % 128) * 2
        let y = cast(f32, triangle / 128) * 2
        let t = triangle * 9
        positions[t]     = x
        positions[t + 1] = y
        positions[t + 3] = x + 1
        positions[t + 4] = y
        positions[t + 6] = x
        positions[t + 7] = y + 1
    }

    let bytes = Swag.makeSlice(cast([*] const u8, positions.storage()), positions.count * #sizeof(f32))
    let vertices = expect gpu.createBuffer({size: bytes.count, usage: .AccelerationInput, memory: .Upload}, bytes)
    defer gpu.destroyBuffer(vertices)
    let geometries: [1] AccelerationGeometry = [{vertexBuffer: vertices, vertexCount: Triangles * 3, opaque: true}]
    var bottoms: [Count] AccelerationStructureHandle
    defer
    {
        for bottom in bottoms
        {
            gpu.destroyAccelerationStructure(bottom)
        }
    }

    for ref bottom in bottoms
    {
        deref bottom = expect gpu.createAccelerationStructure({level: .Bottom, geometries, preferFastBuild: true})
    }

    let resident = device.stats().usedBytes
    var recordingBytes: u64
    scope
    {
        let recording = expect device.recordProxyBuilds(bottoms, {count: Count, triangles: Triangles * Count}, null)
        defer device.releaseProxyRecording(recording)
        recordingBytes = device.stats().usedBytes
        Threading.waitUntil("the test acceleration batch completes", func|device, recording|()->bool
        {
            return expect device.proxyRecordingComplete(recording)
        })

        for bottom in bottoms
        {
            expect device.markAccelerationBuilt(bottom)
        }
    }

    let finished = device.stats().usedBytes
    Swag.require(recordingBytes >= resident + Count * TestScratchFloor and finished == resident,
                 "scratch should be allocated for recording and returned after the fence")

    let bottom = bottoms[0]
    var rebuild: CommandList
    rebuild.barrier(Barrier.ofAccelerationStructure(bottom, .AccelerationRead, .AccelerationWrite))
    rebuild.buildAccelerationStructure(bottom)
    rebuild.barrier(Barrier.ofAccelerationStructure(bottom, .AccelerationWrite, .AccelerationRead))
    expect gpu.wait(expect gpu.submit({lists: [ref rebuild]}))
    Swag.require(device.stats().usedBytes > finished, "a direct rebuild must have its own scratch")
    Swag.require(device.stats().validationMessages == 0 and device.stats().stateMismatches == 0)
}
