#global internal

using Core, Vulkan

// The command lists and their names are borrowed until submit returns. Keep a bounded copy
// for asynchronous failures, without a GPU query, file write or formatting on a healthy frame.
struct VulkanSubmissionTrace
{
    queueIndex: u32
    result:     VkResult
    value:      u64
    lists:      u64
    commands:   u64
    trace:      SubmitTraceContext
    passes:     String
    truncated:  bool
}

struct VulkanFlightLog
{
    entries:     Array!{VulkanSubmissionTrace}
    next:        u64
    lost:        Swag.AtomicFlag     // Latched before reporting, so every queue can observe the loss.
    archivePath: String     // Set under submitLock after successfully saving the archive.
}

impl VulkanFlightLog
{
    const Capacity     = 128_u64
    const MaxPassBytes = 2048_u64

    mtd record(queueIndex: u32, value: u64, lists: [..] const (*const CommandList), operation: string,
               trace: SubmitTraceContext = {}, result: VkResult = .VK_SUCCESS)
        where ends .entries
    {
        if .entries.isEmpty()
        {
            .entries.resize(Capacity)
        }

        let entry = ref .entries[.next % Capacity]
        .next            += 1
        entry.queueIndex = queueIndex
        entry.result     = result
        entry.value      = value
        entry.lists      = lists.count
        entry.commands   = 0
        entry.trace      = trace
        entry.truncated  = false
        entry.passes.clear()
        if not lists.count
        {
            entry.truncated = operation.count > MaxPassBytes
            if not entry.truncated
            {
                entry.passes.append(operation)
            }

            return
        }

        var previous: string = ""
        for list in lists
        {
            entry.commands += list.commands.count
            if entry.truncated
            {
                continue
            }

            let name = list.passName.count ? list.passName : "unlabelled"
            if name == previous
            {
                continue
            }

            let separator = entry.passes.count ? 2_u64 : 0_u64
            if entry.passes.count + separator + name.count > MaxPassBytes
            {
                entry.truncated = true
                continue
            }

            previous = name
            if separator
            {
                entry.passes.append(", ")
            }

            entry.passes.append(name)
        }
    }

    mtd appendTo(report: *String)
    {
        let count = Math.min(.next, Capacity)
        for i in count
        {
            let entry = ref .entries[(.next - count + i) % Capacity]
            report.appendFormat("queue % value %", entry.queueIndex, entry.value)
            if entry.result != .VK_SUCCESS
            {
                report.appendFormat(" failed attempt %", entry.result)
            }
            report.appendFormat(" lists % commands %", entry.lists, entry.commands)
            if entry.trace.requestSerial
            {
                report.appendFormat(" frame request %", entry.trace.requestSerial)
            }

            if entry.trace.renderSerial
            {
                report.appendFormat(" render submission %", entry.trace.renderSerial)
            }

            report.appendFormat(" passes %", entry.passes)
            if entry.truncated
            {
                report.append(" ...")
            }

            report.append("\n")
        }
    }
}

private func appendLossValidation(report: *String, validation: *const VulkanValidationReport)
{
    if not validation.layerVersion and not validation.received
    {
        return
    }

    let version = validation.layerVersion
    report.appendFormat("\nVulkan validation layer %.%.% implementation % received % waived % retained %\n",
                        apiVersionMajor(version),
                        apiVersionMinor(version),
                        apiVersionPatch(version),
                        validation.layerImplementation,
                        validation.received,
                        validation.waived,
                        validation.messages.count)
    for ref message in validation.messages
    {
        report.appendFormat("diagnostic % number % severity % types % waived % truncated % host tick % thread %\n",
                            message.id,
                            message.number,
                            message.severity,
                            message.types,
                            message.waived,
                            message.truncated,
                            message.observedAt,
                            message.thread)
        for ref object in message.objects
        {
            report.appendFormat("  object % handle % name %\n", object.type, object.handle, object.name)
        }

        for ref label in message.queueLabels
        {
            report.appendFormat("  queue label % color %\n", label.name, label.color)
        }

        for ref label in message.commandBufferLabels
        {
            report.appendFormat("  command buffer label % color %\n", label.name, label.color)
        }

        report.appendFormat("%\n", message.text)
    }
}

private func saveLossReport(path, text: string, replace: bool)->bool
{
    catch File.writeAllTextAtomic(path, text, replace) as error
    {
        Console.printf("Prism could not save % (%)\n", path, Errors.message(error))
        return false
    }

    return true
}

public impl VulkanDevice
{
    // Returns an owned copy of the path of this device's first loss archive.
    //
    // An empty string means the device has yet to report a loss or saving its archive failed.
    // This call can wait for an in-progress report to be saved and never queries the driver.
    mtd deviceLossReportPath()->String
    {
        if not .flightLog.lost.isRaised()
        {
            return {}
        }

        Sync.scopedLock(ref .submitLock)
        return .flightLog.archivePath
    }
}

impl VulkanDevice
{
    // Called with submitLock held, including on the transfer and acceleration workers.
    // Never call the lost device to refine the snapshot. Completion is a lower bound.
    mtd reportLoss(operation: string, queueIndex: u32, value: u64)
    {
        if not .flightLog.lost.raise()
        {
            return
        }

        let observedAt = Time.monotonicTicks()
        let process    = Env.Process.currentProcessId()
        var report = Format.toString("% returned VK_ERROR_DEVICE_LOST on %\nqueue % value %\n", operation, .identity, queueIndex, value)
        report.appendFormat("process % device issuer % Vulkan adapter %\n", process, .ticketIssuer, .selectedAdapterId)
        report.appendFormat("host monotonic tick % at % ticks/second\n", observedAt, Time.monotonicFrequency())
        for ref queue, index in .queues
        {
            report.appendFormat("queue % family % submitted % last known complete %\n",
                                index,
                                queue.family,
                                queue.submitted,
                                Swag.atomicLoad(ref queue.completed))
        }

        report.appendFormat("stream submitted % last known complete %\n", Swag.atomicLoad(ref .streamSubmitted), Swag.atomicLoad(ref .streamCompleted))
        report.append("Recent queue submissions and failed attempts in host order (the GPU may execute queues concurrently)\n")
        .flightLog.appendTo(ref report)
        let validation = .validationReport()
        appendLossValidation(ref report, ref validation)

        let name   = Format.toString("vulkan-device-lost-%-%-%.txt", process, .ticketIssuer, observedAt)
        let path   = Path.combine(.cacheDirectory, name)
        let latest = Path.combine(.cacheDirectory, "vulkan-device-lost.txt")
        let archived  = saveLossReport(path, report, replace: false)
        let refreshed = saveLossReport(latest, report, replace: true)
        if archived or refreshed
        {
            Console.printf("Prism saved the Vulkan device loss report to %\n", archived ? path.toString() : latest.toString())
        }
        else
        {
            Console.printf("%", report)
        }

        if archived
        {
            .flightLog.archivePath = path
        }
    }

    mtd observeStatus(status: VkResult, operation: string, queueIndex: u32 = 0, value: u64 = 0)
    {
        if status == .VK_ERROR_DEVICE_LOST
        {
            Sync.scopedLock(ref .submitLock)
            .reportLoss(operation, queueIndex, value)
        }
    }
}
