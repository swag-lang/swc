#global internal
#global namespace Vulkan

using Core

// A buffer and the memory bound to it.
struct TestBuffer
{
    buffer: VkBuffer
    memory: VkDeviceMemory
}

impl TestContext
{
    // Creates a buffer of `size` bytes in memory with every `memoryFlags` bit.
    mtd createBuffer(size: VkDeviceSize, usage: VkBufferUsageFlags, memoryFlags: VkMemoryPropertyFlags)->TestBuffer
    {
        var result:    #returntype
        with var info: VkBufferCreateInfo
        {
            .size        = size
            .usage       = usage
            .sharingMode = .VK_SHARING_MODE_EXCLUSIVE
        }

        expect Gpu.Vulkan.check(.vkd.vkCreateBuffer(.device, ref info, null, ref result.buffer), "vkCreateBuffer")
        var requirements: VkMemoryRequirements
        .vkd.vkGetBufferMemoryRequirements(.device, result.buffer, ref requirements)
        with var allocation: VkMemoryAllocateInfo
        {
            .allocationSize  = requirements.size
            .memoryTypeIndex = me.findMemoryType(requirements.memoryTypeBits, memoryFlags)
        }

        expect Gpu.Vulkan.check(.vkd.vkAllocateMemory(.device, ref allocation, null, ref result.memory), "vkAllocateMemory")
        expect Gpu.Vulkan.check(.vkd.vkBindBufferMemory(.device, result.buffer, result.memory, 0), "vkBindBufferMemory")
        return result
    }

    mtd destroyBuffer(buffer: TestBuffer)
    {
        .vkd.vkDestroyBuffer(.device, buffer.buffer, null)
        .vkd.vkFreeMemory(.device, buffer.memory, null)
    }

    // Creates a shader module from SPIR-V words.
    mtd createShaderModule(words: [..] const u32)->VkShaderModule
    {
        var result:    #returntype
        with var info: VkShaderModuleCreateInfo
        {
            .codeSize = words.count * #sizeof(u32)
            .pCode    = words.buffer
        }

        expect Gpu.Vulkan.check(.vkd.vkCreateShaderModule(.device, ref info, null, ref result), "vkCreateShaderModule")
        return result
    }

    // Submits one command buffer to the queue and waits for it with a fence.
    mtd submitAndWait(commands: VkCommandBuffer)
    {
        var fence:     VkFence
        var fenceInfo: VkFenceCreateInfo
        expect Gpu.Vulkan.check(.vkd.vkCreateFence(.device, ref fenceInfo, null, ref fence), "vkCreateFence")
        defer .vkd.vkDestroyFence(.device, fence, null)

        var commandInfo: VkCommandBufferSubmitInfo
        commandInfo.commandBuffer = commands
        with var submit: VkSubmitInfo2
        {
            .commandBufferInfoCount = 1
            .pCommandBufferInfos    = ref commandInfo
        }

        expect Gpu.Vulkan.check(.vkd.vkQueueSubmit2(.queue, 1, ref submit, fence), "vkQueueSubmit2")
        expect Gpu.Vulkan.check(.vkd.vkWaitForFences(.device, 1, ref fence, VK_TRUE, Swag.U64.Max), "vkWaitForFences")
    }

    // Creates a command pool on the context queue and allocates one primary command buffer.
    mtd createCommands()->struct {pool: VkCommandPool, buffer: VkCommandBuffer}
    {
        var result:   #returntype
        var poolInfo: VkCommandPoolCreateInfo
        poolInfo.queueFamilyIndex = .queueFamily
        expect Gpu.Vulkan.check(.vkd.vkCreateCommandPool(.device, ref poolInfo, null, ref result.pool), "vkCreateCommandPool")
        with var allocation: VkCommandBufferAllocateInfo
        {
            .commandPool        = result.pool
            .level              = .VK_COMMAND_BUFFER_LEVEL_PRIMARY
            .commandBufferCount = 1
        }

        expect Gpu.Vulkan.check(.vkd.vkAllocateCommandBuffers(.device, ref allocation, ref result.buffer), "vkAllocateCommandBuffers")
        return result
    }
}
