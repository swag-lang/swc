#global public

using Core, Vulkan

// An object attached to a Vulkan diagnostic by the loader, layer or driver.
struct VulkanValidationObject
{
    public
    {
        type:   VkObjectType     // Vulkan object type reported by the messenger.
        handle: u64              // Raw Vulkan object handle.
        name:   String           // Debug name supplied for this object.
    }
}

// A queue or command-buffer label attached to a Vulkan diagnostic.
struct VulkanValidationLabel
{
    public
    {
        name:  String         // Name supplied for the debug label.
        color: [4] f32        // RGBA components supplied for the label.
    }
}

// A copy of the metadata and text received by the validation messenger.
//
// Text truncated to its storage limit ends on a UTF-8 character boundary.
// The report retains up to 16 labels from each list in their callback order.
struct VulkanValidationMessage
{
    public
    {
        id:        String                                   // Identifier supplied by the messenger.
        number:    s32                                      // Numeric identifier supplied by the messenger.
        severity:  VkDebugUtilsMessageSeverityFlagBitsEXT   // Severity supplied by the messenger.
        types:     VkDebugUtilsMessageTypeFlagsEXT           // Message categories supplied by the messenger.
        text:      String                                   // Diagnostic text.
        observedAt: u64                                     // [[Core.Time.monotonicTicks]] at insertion in the host log.
        thread:    u64                                      // Host thread that received the validation callback.
        objects:   Array!{VulkanValidationObject}           // Objects attached to this diagnostic.
        waived:    bool                                     // A loader diagnostic, or a verified false positive.
        truncated: bool                                     // The diagnostic exceeded a text, object or label limit.
        queueLabels: Array!{VulkanValidationLabel}          // Labels attached to the queue.
        commandBufferLabels: Array!{VulkanValidationLabel}  // Labels attached to the command buffer.
    }
}

// A snapshot of the warning and error counts, with up to 64 recent messages in log insertion order.
struct VulkanValidationReport
{
    public
    {
        layerVersion:        u32    // Packed Vulkan API version declared by the Khronos layer, or zero.
        layerImplementation: u32    // Implementation version declared by the Khronos layer.
        received:            u64    // Warnings and errors received since opening the device.
        waived:              u64    // Of `received`, reports that are not validation errors.
        messages:            Array!{VulkanValidationMessage}  // Owned copies of the recent diagnostics.
    }
}

internal struct VulkanValidationLog
{
    mutex:               Swag.Mutex
    layerVersion:        u32
    layerImplementation: u32
    received:            u64
    waived:              u64
    unexpected:          Swag.AtomicValue!{u32}
    messages:            Array!{VulkanValidationMessage}
    splitThread:         u64
    splitQueue:          u64
    splitEnds:           Array!{u32}
}

internal impl VulkanValidationLog
{
    const Capacity = 64_u64
    const MaxObjects = 16_u32
    const MaxLabels = 16_u32

    mtd record(message: *VulkanValidationMessage)
    {
        Sync.scopedLock(ref .mutex)
        if .messages.isEmpty()
        {
            .messages.allocator = Swag.defaultAllocator()
            .messages.resize(Capacity)
        }

        if message.waived
        {
            .waived += 1
        }
        else
        {
            discard .unexpected.add(1)
        }

        message.observedAt = Time.monotonicTicks()
        message.thread     = Env.Process.currentThreadId()
        .messages[.received % Capacity] = #move deref message
        .received += 1
    }

    // Marks the command buffers that end a split pass. Each part after the first begins a run.
    mtd beginSplitSubmit(queue: VkQueue, lists: [..] const (*const CommandList), runs: [..] const VulkanListRun)
    {
        Sync.scopedLock(ref .mutex)
        .splitThread = Env.Process.currentThreadId()
        .splitQueue  = cast(u64, queue)
        if not .splitEnds.capacity
        {
            .splitEnds.setAllocator(Swag.defaultAllocator())
        }

        for run, index in runs where index >= 2 and lists[run.first].isResumed() and not lists[run.first].isSuspended()
        {
            let middle = lists[run.first - 1]
            if middle.isResumed() and middle.isSuspended()
            {
                .splitEnds.add(cast(u32, index))
            }
        }
    }

    mtd endSplitSubmit()
    {
        Sync.scopedLock(ref .mutex)
        .splitEnds.clear()
    }

    mtd matchesSplitEnd(queue: u64, index: u32)->bool
    {
        Sync.scopedLock(ref .mutex)
        return .splitThread == Env.Process.currentThreadId() and .splitQueue == queue and .splitEnds.contains(index)
    }

    mtd report()->VulkanValidationReport
    {
        Sync.scopedLock(ref .mutex)
        var result = VulkanValidationReport{layerVersion: .layerVersion, layerImplementation: .layerImplementation,
                                            received: .received, waived: .waived}
        let count = Math.min(.received, Capacity)
        result.messages.reserve(count)
        for index in count
        {
            result.messages.add(.messages[(.received - count + index) % Capacity])
        }

        return result
    }
}

// The submit2 validator updated the suspension flag too early until 1.4.329. The range
// starts with the oldest layer seen to report it, the one of Ubuntu 24.04, and expires at the fix.
private func hasSplitValidationBug(version: u32)->bool
{
    return version >= makeApiVersion(0, 1, 3, 275) and version < makeApiVersion(0, 1, 4, 329)
}

internal impl VulkanDevice
{
    // The validation callback runs on the thread that calls vkQueueSubmit2. Other threads
    // and callbacks outside this call have no access to the already checked command lists.
    mtd submitWithValidationContext(queue: VkQueue, info: *const VkSubmitInfo2, lists: [..] const (*const CommandList),
                                    runs: [..] const VulkanListRun)->VkResult
    {
        if not hasSplitValidationBug(.validationLog.layerVersion) or runs.count < 3 or runs.count != info.commandBufferInfoCount
        {
            return .vkd.vkQueueSubmit2(queue, 1, info, cast(VkFence, 0))
        }

        .validationLog.beginSplitSubmit(queue, lists, runs)
        defer .validationLog.endSplitSubmit()
        return .vkd.vkQueueSubmit2(queue, 1, info, cast(VkFence, 0))
    }
}

private func isSplitValidationFalsePositive(log: *VulkanValidationLog, types: VkDebugUtilsMessageTypeFlagsEXT,
                                           data: *const VkDebugUtilsMessengerCallbackDataEXT, id, text: string)->bool
{
    if types != .VK_DEBUG_UTILS_MESSAGE_TYPE_VALIDATION_BIT_EXT or not data.pObjects or data.objectCount != 1
    {
        return false
    }

    let object = data.pObjects[0]
    if object.objectType != .VK_OBJECT_TYPE_QUEUE
    {
        return false
    }

    if id != "VUID-VkSubmitInfo2-commandBuffer-06192" and id != "VUID-VkSubmitInfo2KHR-commandBuffer-06192"
    {
        return false
    }

    // Layers of 1.3 put the identifier, the objects and the message number in front of the text.
    var body = text
    if Utf8.startsWith(text, "Validation Error: [ ")
    {
        for c, index in text where c == '|' and index + 2 <= text.count
        {
            if Utf8.startsWith(text[index + 2 to], "vkQueueSubmit2")
            {
                body = text[index + 2 to]
                break
            }
        }
    }

    const CorePrefix = "vkQueueSubmit2(): pSubmits[0].pCommandBufferInfos["
    const KhrPrefix = "vkQueueSubmit2KHR(): pSubmits[0].pCommandBufferInfos["
    let start = Utf8.startsWith(body, CorePrefix) ? CorePrefix.count : (Utf8.startsWith(body, KhrPrefix) ? KhrPrefix.count : 0)
    if not start
    {
        return false
    }

    let parsed = catch StrConv.parseU32(body[start to]) { return false }
    return not parsed.ovf and
           Utf8.startsWith(body[start + parsed.eat to], "].commandBuffer resumes a render pass instance, but there is no suspended render pass instance.") and
           log.matchesSplitEnd(object.objectHandle, parsed.value)
}

private func copyValidationText(value: string, limit: u64, truncated: *bool)->String
{
    var size = Math.min(value.count, limit)
    if size < value.count
    {
        deref truncated = true
        // A continuation byte at the cut belongs to a character that does not fit.
        while size and value[size] & 0xC0 == 0x80
        {
            size -= 1
        }
    }

    var result: String
    result.setAllocator(Swag.defaultAllocator())
    result.append(value[0 until size])
    return result
}

private func copyValidationLabels(labels: maybe [*] const VkDebugUtilsLabelEXT, total: u32,
                                  truncated: *bool)->Array!{VulkanValidationLabel}
{
    var result: #returntype
    let count = labels ? Math.min(total, VulkanValidationLog.MaxLabels) : 0
    if count < total
    {
        deref truncated = true
    }

    if count
    {
        let source = unwrap labels
        result.allocator = Swag.defaultAllocator()
        result.reserve(count)
        for index in count
        {
            let label = ref source[index]
            let name = label.pLabelName ? cast(string, cast(const cstring, label.pLabelName)) : ""
            result.add(VulkanValidationLabel{name: copyValidationText(name, 256, truncated), color: label.color})
        }
    }

    return result
}

// The loader and validation layers share the messenger, but own different diagnostics.
internal func validationMessageSource(types: VkDebugUtilsMessageTypeFlagsEXT, id: string)->string
{
    return types == .VK_DEBUG_UTILS_MESSAGE_TYPE_GENERAL_BIT_EXT and id == "Loader Message" ?
        "vulkan loader" : "vulkan validation"
}

#[Swag.CallingConvention(.C)]
internal func onValidationMessage(severity: VkDebugUtilsMessageSeverityFlagBitsEXT,
                                  types: VkDebugUtilsMessageTypeFlagsEXT,
                                  data: maybe *const VkDebugUtilsMessengerCallbackDataEXT,
                                  user: maybe *void)->VkBool32
{
    if not (severity & (.VK_DEBUG_UTILS_MESSAGE_SEVERITY_WARNING_BIT_EXT | .VK_DEBUG_UTILS_MESSAGE_SEVERITY_ERROR_BIT_EXT))
    {
        return VK_FALSE
    }

    let log = cast(*VulkanValidationLog, unwrap user)
    let name = data?.pMessageIdName orelse null
    let text = data?.pMessage orelse null
    let id = name ? cast(string, cast(const cstring, name)) : ""
    let message = text ? cast(string, cast(const cstring, text)) : ""
    var result = VulkanValidationMessage{number: data?.messageIdNumber orelse 0, severity, types}
    result.id   = copyValidationText(id, 256, ref result.truncated)
    result.text = copyValidationText(message, 8192, ref result.truncated)
    if let info = data
    {
        if let objects = info.pObjects
        {
            let count = Math.min(info.objectCount, VulkanValidationLog.MaxObjects)
            result.truncated = result.truncated or count != info.objectCount
            result.objects.allocator = Swag.defaultAllocator()
            result.objects.reserve(count)
            for index in count
            {
                let object = ref objects[index]
                let objectName = object.pObjectName ? cast(string, cast(const cstring, object.pObjectName)) : ""
                result.objects.add(VulkanValidationObject{type: object.objectType, handle: object.objectHandle,
                                                          name: copyValidationText(objectName, 256, ref result.truncated)})
            }
        }

        result.queueLabels = copyValidationLabels(info.pQueueLabels, info.queueLabelCount, ref result.truncated)
        result.commandBufferLabels = copyValidationLabels(info.pCmdBufLabels, info.cmdBufLabelCount, ref result.truncated)
        result.waived = severity == .VK_DEBUG_UTILS_MESSAGE_SEVERITY_ERROR_BIT_EXT and
                        isSplitValidationFalsePositive(log, types, info, id, message)
    }

    // A loader diagnostic describes the installation, such as the manifest of a layer that another
    // program left behind, and not a use of the API.
    let source = validationMessageSource(types, id)
    let loader = source == "vulkan loader"
    result.waived = result.waived or loader

    let waived = result.waived
    log.record(ref result)
    if not waived or loader
    {
        Console.printf("%: %\n", source, message)
    }

    return VK_FALSE
}
