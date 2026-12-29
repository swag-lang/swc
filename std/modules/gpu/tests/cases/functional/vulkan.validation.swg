#global private

using Core, Gpu.Vulkan

// A diagnostic outside the checked submission reaches both the report and the count
// used by validation tests, even when its ID matches an old blanket filter.
#test
{
    var log = VulkanValidationLog{layerVersion: makeApiVersion(0, 1, 4, 309), layerImplementation: 1}
    let ids = ["Loader Message", "VUID-VkSubmitInfo2-commandBuffer-06192",
               "VUID-VkSubmitInfo2KHR-commandBuffer-06192", "unexpected-message"]
    const Warning = VkDebugUtilsMessageSeverityFlagBitsEXT.VK_DEBUG_UTILS_MESSAGE_SEVERITY_WARNING_BIT_EXT
    const Error = VkDebugUtilsMessageSeverityFlagBitsEXT.VK_DEBUG_UTILS_MESSAGE_SEVERITY_ERROR_BIT_EXT
    const General = VkDebugUtilsMessageTypeFlagBitsEXT.VK_DEBUG_UTILS_MESSAGE_TYPE_GENERAL_BIT_EXT
    const Validation = VkDebugUtilsMessageTypeFlagBitsEXT.VK_DEBUG_UTILS_MESSAGE_TYPE_VALIDATION_BIT_EXT
    const SplitText = "vkQueueSubmit2(): pSubmits[0].pCommandBufferInfos[3].commandBuffer resumes a render pass instance, but there is no suspended render pass instance."
    for id, index in ids
    {
        var name = String.from("transient queue")
        var text = String.from(index == 1 or index == 2 ? SplitText : "test validation diagnostic")
        let objects = [VkDebugUtilsObjectNameInfoEXT{objectType: .VK_OBJECT_TYPE_QUEUE, objectHandle: 7, pObjectName: name.buffer}]
        let data = VkDebugUtilsMessengerCallbackDataEXT{pMessageIdName: id.buffer, messageIdNumber: cast(s32, index),
                                                       pMessage: text.buffer, objectCount: 1, pObjects: ref objects[0]}
        Swag.require(onValidationMessage(index ? Error : Warning, index ? Validation : General, ref data, ref log) == VK_FALSE)
        name.clear()
        text.clear()
    }

    let report = log.report()
    Swag.require(report.layerVersion == makeApiVersion(0, 1, 4, 309) and report.layerImplementation == 1)
    Swag.require(report.received == ids.count and not report.waived and report.messages.count == ids.count)
    Swag.require(log.unexpected.load() == ids.count)
    for ref message, index in report.messages
    {
        Swag.require(message.id == ids[index] and message.number == cast(s32, index) and not message.waived and not message.truncated)
        Swag.require(message.severity == (index ? Error : Warning) and message.types == (index ? Validation : General))
        let expected = index == 1 or index == 2 ? SplitText : "test validation diagnostic"
        Swag.require(message.text == expected and message.objects.count == 1)
        let object = ref message.objects[0]
        Swag.require(object.type == .VK_OBJECT_TYPE_QUEUE and object.handle == 7 and object.name == "transient queue")
    }
}

// A flood replaces the oldest records without losing the total or reordering the snapshot.
#test
{
    var log: VulkanValidationLog
    let total = VulkanValidationLog.Capacity + 2
    for index in total
    {
        var message = VulkanValidationMessage{number: cast(s32, index)}
        log.record(ref message)
    }

    let report = log.report()
    Swag.require(report.received == total and log.unexpected.load() == total)
    Swag.require(report.messages.count == VulkanValidationLog.Capacity)
    for ref message, index in report.messages
    {
        Swag.require(message.number == cast(s32, index + 2))
    }
}
