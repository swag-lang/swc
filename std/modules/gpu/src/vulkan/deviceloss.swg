#global internal

using Core, Vulkan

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
