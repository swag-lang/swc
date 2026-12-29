#global private
#global namespace Vulkan

using Core

// A labeled application diagnostic passes through the native messenger into the device report.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect Gpu.VulkanDevice.open({validation: true, compileShaders: false})
    defer Gpu.VulkanDevice.close(device)
    let before = device.validationReport()
    let queues = [VkDebugUtilsLabelEXT{pLabelName: "host submission".buffer, color: [1, 0, 0, 1]}]
    let commands = [VkDebugUtilsLabelEXT{pLabelName: "host pass".buffer, color: [0, 1, 0, 1]}]
    let data = VkDebugUtilsMessengerCallbackDataEXT{pMessageIdName: "Prism-Test-Label".buffer,
                                                   pMessage: "native labeled diagnostic".buffer,
                                                   queueLabelCount: cast(u32, queues.count), pQueueLabels: ref queues[0],
                                                   cmdBufLabelCount: cast(u32, commands.count), pCmdBufLabels: ref commands[0]}
    let startedAt = Time.monotonicTicks()
    device.vki.vkSubmitDebugUtilsMessageEXT!(device.instance, .VK_DEBUG_UTILS_MESSAGE_SEVERITY_WARNING_BIT_EXT,
                                            .VK_DEBUG_UTILS_MESSAGE_TYPE_GENERAL_BIT_EXT, ref data)
    let returnedAt = Time.monotonicTicks()
    let report     = device.validationReport()
    Swag.require(report.received == before.received + 1)
    let message = ref report.messages[report.messages.count - 1]
    Swag.require(message.id == "Prism-Test-Label" and message.text == "native labeled diagnostic" and not message.truncated)
    Swag.require(message.observedAt >= startedAt and message.observedAt <= returnedAt)
    Swag.require(message.thread == Env.Process.currentThreadId())
    Swag.require(message.queueLabels.count == 1 and message.queueLabels[0].name == "host submission")
    Swag.require(message.commandBufferLabels.count == 1 and message.commandBufferLabels[0].name == "host pass")
    Swag.require(Slice.equals(message.queueLabels[0].color, queues[0].color) and Slice.equals(message.commandBufferLabels[0].color, commands[0].color))
}
