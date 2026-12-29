#global private
#global namespace Vulkan

using Core, Core.Time

var g_StartupLoader: maybe *const Loader

#[Swag.CallingConvention(.C)]
func rejectStartupInstance(info: maybe *const VkInstanceCreateInfo, _: maybe *const VkAllocationCallbacks,
                           _: maybe *VkInstance)->VkResult
{
    if let next = (unwrap info).pNext
    {
        let messenger = cast(*const VkDebugUtilsMessengerCreateInfoEXT, next)
        let text = Format.toString("loader rejected %", "Vulkan 1.3")
        let data = VkDebugUtilsMessengerCallbackDataEXT{pMessageIdName: "Prism-Test-Startup".buffer,
                                                       messageIdNumber: 52, pMessage: text.buffer}
        discard messenger.pfnUserCallback!(.VK_DEBUG_UTILS_MESSAGE_SEVERITY_ERROR_BIT_EXT,
                                           .VK_DEBUG_UTILS_MESSAGE_TYPE_GENERAL_BIT_EXT, ref data, messenger.pUserData)
    }

    return .VK_ERROR_INCOMPATIBLE_DRIVER
}

#[Swag.CallingConvention(.C)]
func resolveStartupInstance(instance: VkInstance, name: [*] const u8)->maybe *const void
{
    if cast(string, cast(const cstring, name)) == "vkCreateInstance"
    {
        return cast(*const void, ref rejectStartupInstance)
    }

    return (unwrap g_StartupLoader).resolveInstance(instance, name)
}

// Keep loader diagnostics even if no instance was created and the opening device was released.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    g_StartupLoader = expect Loader.process()
    defer g_StartupLoader = null
    let loader = expect Loader.fromResolver(ref resolveStartupInstance)
    var report: Gpu.VulkanValidationReport
    var noDriver = false
    let startedAt = Time.monotonicTicks()
    catch
    {
        let device = try Gpu.VulkanDevice.openObserved({validation: true}, null, ref report, loader: ref loader)
        Gpu.VulkanDevice.close(device)
    } as error
    {
        if error is Gpu.VulkanStartupError as startup
        {
            noDriver = startup.reason == .NoDriver
        }
    }

    let returnedAt = Time.monotonicTicks()
    Swag.require(noDriver and report.layerVersion != 0 and report.received == 1 and report.messages.count == 1)
    let retained = report
    requireError(try Gpu.VulkanDevice.openObserved({}, null, ref report, loader: ref loader), Gpu.VulkanStartupError)
    Swag.require(not report.layerVersion and not report.received and report.messages.isEmpty())

    let message = ref retained.messages[0]
    Swag.require(message.id == "Prism-Test-Startup" and message.number == 52 and message.text == "loader rejected Vulkan 1.3")
    Swag.require(message.severity == .VK_DEBUG_UTILS_MESSAGE_SEVERITY_ERROR_BIT_EXT and
                 message.types == .VK_DEBUG_UTILS_MESSAGE_TYPE_GENERAL_BIT_EXT)
    Swag.require(message.observedAt >= startedAt and message.observedAt <= returnedAt and
                 message.thread == Env.Process.currentThreadId())
}

// A labeled application diagnostic passes through the native messenger into the device report.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    var opening: Gpu.VulkanValidationReport
    let device = expect Gpu.VulkanDevice.open({validation: true, compileShaders: false}, ref opening)
    defer Gpu.VulkanDevice.close(device)
    let before = device.validationReport()
    Swag.require(opening.layerVersion != 0 and opening.layerVersion == before.layerVersion and opening.received <= before.received)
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

const WriterCount = 2
const Checkpoint  = 8_u32
const PerWriter   = 48_u32
const IdBase      = 1_000_u32

struct ValidationWriter
{
    device:   *Gpu.VulkanDevice
    first:    u32
    reached:  *Swag.AtomicValue!{u32}
    resume:   *Sync.Event
    finished: *Swag.AtomicValue!{u32}
    thread:   u64
}

func postValidationRecords(thread: *const Threading.Thread)
{
    let writer = expect cast(*ValidationWriter, thread.userParam)
    let device = writer.device
    let queue  = cast(u64, device.queues[0].queue)
    writer.thread = Env.Process.currentThreadId()
    for index in PerWriter
    {
        if index == Checkpoint
        {
            discard writer.reached.add(1)
            writer.resume.wait()
        }

        let number = IdBase + writer.first + index
        let suffix = Format.toString("%", number)
        var object = VkDebugUtilsObjectNameInfoEXT{objectType: .VK_OBJECT_TYPE_QUEUE, objectHandle: queue, pObjectName: suffix.buffer}
        var label = VkDebugUtilsLabelEXT{pLabelName: suffix.buffer, color: [0, 0, 1, 1]}
        let data = VkDebugUtilsMessengerCallbackDataEXT{pMessageIdName: "Prism-Test-Concurrent".buffer,
                                                       messageIdNumber: cast(s32, number), pMessage: suffix.buffer,
                                                       objectCount: 1, pObjects: ref object,
                                                       cmdBufLabelCount: 1, pCmdBufLabels: ref label}
        device.vki.vkSubmitDebugUtilsMessageEXT!(device.instance, .VK_DEBUG_UTILS_MESSAGE_SEVERITY_WARNING_BIT_EXT,
                                                .VK_DEBUG_UTILS_MESSAGE_TYPE_GENERAL_BIT_EXT, ref data)
    }

    discard writer.finished.add(1)
}

func checkConcurrentReport(report: *const Gpu.VulkanValidationReport, writers: [..] const ValidationWriter, earliest: u64)->u64
{
    let retained = Math.min(report.received, Gpu.VulkanValidationLog.Capacity)
    Swag.require(report.messages.count == retained)
    var previousTick = earliest
    var previous: [WriterCount] u32
    var seen: u64
    for ref message in report.messages where message.id == "Prism-Test-Concurrent"
    {
        let number = cast(u32, message.number)
        Swag.require(number >= IdBase and number < IdBase + WriterCount * PerWriter)
        let source = (number - IdBase) / PerWriter
        Swag.require(message.observedAt >= previousTick and message.thread == writers[source].thread)
        Swag.require(number > previous[source] and not message.truncated and not message.waived)
        Swag.require(message.objects.count == 1 and message.objects[0].type == .VK_OBJECT_TYPE_QUEUE and message.objects[0].name == message.text)
        Swag.require(message.commandBufferLabels.count == 1 and message.commandBufferLabels[0].name == message.text)
        Swag.require(message.text == Format.toString("%", number))
        previousTick     = message.observedAt
        previous[source] = number
        seen += 1
    }
    return seen
}

// Messenger callbacks on different producers can wrap the ring while the host snapshots it.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect Gpu.VulkanDevice.open({validation: true, compileShaders: false})
    defer Gpu.VulkanDevice.close(device)
    let baseline = device.validationReport()
    let start    = Time.monotonicTicks()
    var reached, finished: Swag.AtomicValue!{u32}
    var resume: Sync.Event
    resume.init(manual: true)
    var writers: [WriterCount] ValidationWriter =
        [{device, 0, ref reached, ref resume, ref finished}, {device, PerWriter, ref reached, ref resume, ref finished}]
    var threads: [WriterCount] Threading.Thread
    var started: u32
    defer
    {
        resume.signal()
        for ref thread in threads[until started]
        {
            thread.wait()
        }
    }

    for ref thread, index in threads
    {
        expect thread.init(ref postValidationRecords, ref writers[index])
        expect thread.start()
        started += 1
    }

    Threading.waitUntil("both validation writers reach the checkpoint", func|ref reached|()->bool => reached.load() == WriterCount)
    let retained = device.validationReport()
    let reader = Env.Process.currentThreadId()
    Swag.require(writers[0].thread != writers[1].thread and writers[0].thread != reader and writers[1].thread != reader)
    Swag.require(retained.received == baseline.received + WriterCount * Checkpoint)
    Swag.require(checkConcurrentReport(ref retained, writers, start) == WriterCount * Checkpoint)

    resume.signal()
    var previous = retained.received
    while finished.load() < WriterCount
    {
        let report = device.validationReport()
        Swag.require(report.received >= previous and report.waived == baseline.waived)
        discard checkConcurrentReport(ref report, writers, start)
        previous = report.received
        Threading.Thread.sleep(1_ms)
    }

    let latest = device.validationReport()
    Swag.require(latest.received == baseline.received + WriterCount * PerWriter and latest.waived == baseline.waived)
    Swag.require(latest.messages.count == Gpu.VulkanValidationLog.Capacity)
    Swag.require(checkConcurrentReport(ref latest, writers, start) == Gpu.VulkanValidationLog.Capacity)
    Swag.require(device.stats().validationMessages == latest.received - latest.waived)
    Swag.require(retained.received == baseline.received + WriterCount * Checkpoint)
    Swag.require(checkConcurrentReport(ref retained, writers, start) == WriterCount * Checkpoint)
}
