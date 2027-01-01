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
    Swag.require(validationMessageSource(General, "Loader Message") == "vulkan loader")
    Swag.require(validationMessageSource(Validation, "Loader Message") == "vulkan validation")
    Swag.require(validationMessageSource(General, "other") == "vulkan validation")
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
    Swag.require(report.received == ids.count and report.waived == 1 and report.messages.count == ids.count)
    Swag.require(log.unexpected.load() == ids.count - 1)
    for ref message, index in report.messages
    {
        Swag.require(message.id == ids[index] and message.number == cast(s32, index) and not message.truncated)
        // Only the loader diagnostic is waived.
        Swag.require(message.waived == (index == 0))
        Swag.require(message.severity == (index ? Error : Warning) and message.types == (index ? Validation : General))
        let expected = index == 1 or index == 2 ? SplitText : "test validation diagnostic"
        Swag.require(message.text == expected and message.objects.count == 1)
        let object = ref message.objects[0]
        Swag.require(object.type == .VK_OBJECT_TYPE_QUEUE and object.handle == 7 and object.name == "transient queue")
    }
}

// A loader error is no more a validation error than a loader warning.
#test
{
    var log = VulkanValidationLog{}
    let data = VkDebugUtilsMessengerCallbackDataEXT{pMessageIdName: "Loader Message".buffer,
                                                   pMessage: "synthetic loader error".buffer}
    discard onValidationMessage(.VK_DEBUG_UTILS_MESSAGE_SEVERITY_ERROR_BIT_EXT,
                                .VK_DEBUG_UTILS_MESSAGE_TYPE_GENERAL_BIT_EXT, ref data, ref log)
    let report = log.report()
    Swag.require(report.received == 1 and report.waived == 1 and not log.unexpected.load())
}

// The native test callback ignores warnings but must count errors from the loader too.
#test
{
    let before = Swag.atomicLoad(ref g_ValidationErrors)
    let data = VkDebugUtilsMessengerCallbackDataEXT{pMessageIdName: "Loader Message".buffer,
                                                   pMessage: "synthetic loader error".buffer}
    discard onDebugMessage(.VK_DEBUG_UTILS_MESSAGE_SEVERITY_WARNING_BIT_EXT,
                           .VK_DEBUG_UTILS_MESSAGE_TYPE_GENERAL_BIT_EXT, ref data, null)
    Swag.require(Swag.atomicLoad(ref g_ValidationErrors) == before)
    discard onDebugMessage(.VK_DEBUG_UTILS_MESSAGE_SEVERITY_ERROR_BIT_EXT,
                           .VK_DEBUG_UTILS_MESSAGE_TYPE_GENERAL_BIT_EXT, ref data, null)
    Swag.require(Swag.atomicLoad(ref g_ValidationErrors) == before + 1)
}

// The split-pass report is waived for the checked submission, in the plain form of a 1.4 layer
// and behind the header that a 1.3 layer puts in front of it.
#test
{
    const Text = "vkQueueSubmit2(): pSubmits[0].pCommandBufferInfos[2].commandBuffer resumes a render pass instance, but there is no suspended render pass instance. More."
    const Header = "Validation Error: [ VUID-VkSubmitInfo2KHR-commandBuffer-06192 ] Object 0: handle = 0x7, type = VK_OBJECT_TYPE_QUEUE; | MessageID = 0x36954245 | "
    var log = VulkanValidationLog{layerVersion: makeApiVersion(0, 1, 3, 275), layerImplementation: 1}
    log.splitThread = Env.Process.currentThreadId()
    log.splitQueue = 7
    log.splitEnds.add(2)

    var headed = String.from(Header)
    headed += Text
    var plain = String.from(Text)
    let id = String.from("VUID-VkSubmitInfo2KHR-commandBuffer-06192")
    let objects = [VkDebugUtilsObjectNameInfoEXT{objectType: .VK_OBJECT_TYPE_QUEUE, objectHandle: 7}]
    for text in [plain.buffer, headed.buffer]
    {
        let data = VkDebugUtilsMessengerCallbackDataEXT{pMessageIdName: id.buffer, pMessage: text, objectCount: 1, pObjects: ref objects[0]}
        discard onValidationMessage(.VK_DEBUG_UTILS_MESSAGE_SEVERITY_ERROR_BIT_EXT, .VK_DEBUG_UTILS_MESSAGE_TYPE_VALIDATION_BIT_EXT, ref data, ref log)
    }

    let report = log.report()
    Swag.require(report.received == 2 and report.waived == 2 and not log.unexpected.load())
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
    var previous: u64
    for ref message, index in report.messages
    {
        Swag.require(message.number == cast(s32, index + 2))
        Swag.require(message.observedAt >= previous and message.thread == Env.Process.currentThreadId())
        previous = message.observedAt
    }
}

// Bounded diagnostics keep complete UTF-8 characters and own their text after the log wraps.
#test
{
    var log: VulkanValidationLog
    var id, exactName, splitName: String
    for _ in 253
    {
        id.append("i")
        exactName.append("x")
        splitName.append("s")
    }

    id.append("iié")
    exactName.append("xé with more text")
    splitName.append("💡")
    let idPrefix = id.toString()[0 until 255]
    let exactPrefix = exactName.toString()[0 until 256]
    let splitPrefix = splitName.toString()[0 until 253]
    let objects = [VkDebugUtilsObjectNameInfoEXT{objectType: .VK_OBJECT_TYPE_QUEUE, objectHandle: 7, pObjectName: exactName.buffer},
                   VkDebugUtilsObjectNameInfoEXT{objectType: .VK_OBJECT_TYPE_COMMAND_BUFFER, objectHandle: 8, pObjectName: splitName.buffer}]
    let data = VkDebugUtilsMessengerCallbackDataEXT{pMessageIdName: id.buffer, messageIdNumber: 19,
                                                   pMessage: "UTF-8 validation diagnostic".buffer, objectCount: 2, pObjects: ref objects[0]}
    discard onValidationMessage(.VK_DEBUG_UTILS_MESSAGE_SEVERITY_WARNING_BIT_EXT, .VK_DEBUG_UTILS_MESSAGE_TYPE_VALIDATION_BIT_EXT, ref data, ref log)
    let saved = log.report()
    let bounded = ref saved.messages[0]
    Swag.check(bounded.truncated and bounded.id == idPrefix and Utf8.isValid(bounded.id.toString()))
    Swag.check(bounded.objects[0].name == exactPrefix and Utf8.isValid(bounded.objects[0].name.toString()))
    Swag.check(bounded.objects[1].name == splitPrefix and Utf8.isValid(bounded.objects[1].name.toString()))

    id.clear()
    exactName.clear()
    splitName.clear()
    for index in VulkanValidationLog.Capacity
    {
        var message = VulkanValidationMessage{number: cast(s32, index), text: "replacement"}
        log.record(ref message)
    }

    let latest = log.report()
    Swag.require(latest.received == VulkanValidationLog.Capacity + 1 and latest.messages[0].number == 0)
    Swag.require(saved.received == 1 and bounded.number == 19 and bounded.text == "UTF-8 validation diagnostic")
    Swag.require(bounded.objects[0].handle == 7 and bounded.objects[1].handle == 8)
    Swag.check(bounded.id.count == 255 and bounded.objects[0].name.count == 256 and bounded.objects[1].name.count == 253)
}

// The callback owns bounded copies of the queue and command-buffer labels, in order.
#test
{
    var log: VulkanValidationLog
    var queueName = String.from("transient queue label")
    var nested = String.from("transient command label")
    var queues: [VulkanValidationLog.MaxLabels + 1] VkDebugUtilsLabelEXT
    for ref label, index in queues
    {
        label.pLabelName = queueName.buffer
        label.color = [cast(f32, index) / 32, 0, 0, 1]
    }

    let commands = [VkDebugUtilsLabelEXT{pLabelName: "outer command".buffer, color: [0, 1, 0, 1]},
                    VkDebugUtilsLabelEXT{pLabelName: nested.buffer, color: [0, 0, 1, 1]}]
    let data = VkDebugUtilsMessengerCallbackDataEXT{pMessage: "labeled validation diagnostic".buffer,
                                                   queueLabelCount: cast(u32, queues.count), pQueueLabels: ref queues[0],
                                                   cmdBufLabelCount: cast(u32, commands.count), pCmdBufLabels: ref commands[0]}
    discard onValidationMessage(.VK_DEBUG_UTILS_MESSAGE_SEVERITY_WARNING_BIT_EXT, .VK_DEBUG_UTILS_MESSAGE_TYPE_VALIDATION_BIT_EXT, ref data, ref log)
    queueName.clear()
    nested.clear()
    let report = log.report()
    let message = ref report.messages[0]
    Swag.require(message.truncated and message.queueLabels.count == VulkanValidationLog.MaxLabels)
    for ref label, index in message.queueLabels
    {
        Swag.require(label.name == "transient queue label" and Slice.equals(label.color, queues[index].color))
    }

    Swag.require(message.commandBufferLabels.count == 2)
    Swag.require(message.commandBufferLabels[0].name == "outer command" and Slice.equals(message.commandBufferLabels[0].color, commands[0].color))
    Swag.require(message.commandBufferLabels[1].name == "transient command label" and Slice.equals(message.commandBufferLabels[1].color, commands[1].color))
}
