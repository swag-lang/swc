#global #[Swag.StrictSafety]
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

impl VulkanSubmissionTrace
{
    const MaxPassBytes = 2048_u64

    private mtd recordPasses(lists: [..] const (*const CommandList), operation: string)
        where ends .passes.buffer
        where .passes.buffer apart from lists, operation
    {
        .commands  = 0
        .truncated = false
        if not lists.count
        {
            .passes.clear()
            .truncated = operation.count > MaxPassBytes
            if not .truncated
            {
                .passes.append(operation)
            }

            return
        }

        // Read the borrowed labels before replacing the entry's owned text.
        var passBytes: [MaxPassBytes] u8
        var used = 0_u64
        var previous:  string = ""
        for list in lists
        {
            .commands += list.commands.count
            if .truncated
            {
                continue
            }

            let name = list.passName.count ? list.passName : "unlabelled"
            if name == previous
            {
                continue
            }

            let separator = used ? 2_u64 : 0_u64
            let available = MaxPassBytes - used
            if separator > available or name.count > available - separator
            {
                .truncated = true
                continue
            }

            previous = name
            if separator
            {
                passBytes[used]     = ','
                passBytes[used + 1] = ' '
                used += separator
            }

            Slice.copy(passBytes[used until used + name.count], name)
            used += name.count
        }

        if used
        {
            .passes = cast(string, passBytes[until used])
        }
        else
        {
            .passes.clear()
        }
    }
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
    const Capacity = 128_u64

    mtd record(queueIndex: u32, value: u64, lists: [..] const (*const CommandList), operation: string, trace: SubmitTraceContext = {}, result: VkResult = .VK_SUCCESS)
        where ends .entries
        where .entries apart from lists, operation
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
        entry.trace      = trace
        entry.recordPasses(lists, operation)
    }

    mtd const appendTo(report: *String)
        where ends report.buffer
        where report.buffer apart from me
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
