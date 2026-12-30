#global #[Swag.StrictSafety]
#global internal

using Core, Vulkan

private func formatLossDiagnostic(message: *const VulkanValidationMessage)->String
{
    return Format.toString("diagnostic % number % severity % types % waived % truncated % host tick % thread %\n",
                           message.id.toString(),
                           message.number,
                           message.severity,
                           message.types,
                           message.waived,
                           message.truncated,
                           message.observedAt,
                           message.thread)
}

func appendLossValidation(report: *String, validation: *const VulkanValidationReport)
    where ends report.buffer
    where report.buffer apart from validation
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
        report.append(formatLossDiagnostic(message))
        for ref object in message.objects
        {
            report.appendFormat("  object % handle % name %\n", object.type, object.handle, object.name.toString())
        }

        for ref label in message.queueLabels
        {
            report.appendFormat("  queue label % color %\n", label.name.toString(), label.color)
        }

        for ref label in message.commandBufferLabels
        {
            report.appendFormat("  command buffer label % color %\n", label.name.toString(), label.color)
        }

        report.appendFormat("%\n", message.text.toString())
    }
}

impl VulkanDevice
{
    // Formats the recorded queue and submission state while the caller owns the submit lock.
    mtd const formatLossHistory(operation: string, queueIndex: u32, value, process, observedAt: u64)->String
    {
        var report = Format.toString("% returned VK_ERROR_DEVICE_LOST on %\nqueue % value %\n", operation, .identity, queueIndex, value)
        report.appendFormat("process % device issuer % Vulkan adapter %\n", process, .ticketIssuer, .selectedAdapterId)
        report.appendFormat("host monotonic tick % at % ticks/second\n", observedAt, Time.monotonicFrequency())
        for ref queue, index in .queues
        {
            report.appendFormat("queue % family % submitted % last known complete %\n",
                                index,
                                queue.family,
                                queue.submitted,
                                Atomic.get(ref queue.completed))
        }

        report.appendFormat("stream submitted % last known complete %\n", Atomic.get(ref .streamSubmitted), Atomic.get(ref .streamCompleted))
        report.append("Recent queue submissions and failed attempts in host order (the GPU may execute queues concurrently)\n")
        .flightLog.appendTo(ref report)
        return report
    }
}
