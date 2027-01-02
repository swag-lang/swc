#global internal

using Core, Core.Math, Vulkan

// Command buffers of one submission, translated from its lists and not submitted yet.
struct VulkanEncodedLists
{
    queueIndex: u32
    lists:      Array!{u64}     // Addresses of the lists, compared and never read.
    runs:       Array!{VulkanListRun}
    buffers:    Array!{VkCommandBuffer}
    lanes:      Array!{u32}
    weights:    Array!{u64}
    counts:     VulkanDeviceStats
}

impl VulkanEncodedLists
{
    // Returns the record of `lists` on `queueIndex`, cut into runs of at most `limit` commands.
    func plan(queueIndex: u32, lists: [..] const (*const CommandList), limit: u64)->VulkanEncodedLists
    {
        var result: #returntype
        result.queueIndex = queueIndex
        planListRuns(lists, limit, ref result.runs)
        result.buffers.resize(result.runs.count)
        result.lanes.resize(result.runs.count)
        result.weights.resize(result.runs.count)
        return result
    }

    // Names the lists the record belongs to, so that their submission finds it.
    mtd nameLists(lists: [..] const (*const CommandList))
    {
        .lists.reserve(lists.count)
        for list in lists
        {
            .lists.add(cast(u64, list))
        }
    }

    mtd const names(lists: [..] const (*const CommandList))->bool
    {
        if .lists.count != lists.count
        {
            return false
        }

        for list, index in lists where .lists[index] != cast(u64, list)
        {
            return false
        }

        return true
    }
}

// Returns the commands `lists` hold together.
func commandsOf(lists: [..] const (*const CommandList))->u64
{
    var result = 0_u64
    for list in lists
    {
        result += list.commands.count
    }

    return result
}

impl VulkanDevice
{
    // Fails when `lists` cannot run as one submission, before any command is translated.
    mtd checkLists(lists: [..] const (*const CommandList)) fail
    {
        for list, index in lists
        {
            try checkDispatchGroupCounts(list.dispatchGroups, .limits.maxComputeWorkGroupCount)
            let resumable = index + 1 < lists.count and lists[index + 1].isResumed()
            if list.isSuspended() != resumable
            {
                fail Errors.BadParameterError{"a suspended command list is not followed by a resumed one in its submission"}
            }

            if list.isResumed() and not index
            {
                fail Errors.BadParameterError{"a resumed command list starts its submission"}
            }
        }
    }

    // Returns the most commands a run holds when `commands` are translated in parallel.
    mtd const runCommands(commands: u64)->u64
        => Math.max(commands / (Hardware.processorCount() * 2), Math.min(.parallelCommands, MinRunCommands))

    // Translates the planned runs of `encoded` in parallel, each into a command buffer of its own
    // lane. `encoded` and `descs` have the same order; a record without runs is left alone.
    //
    // A failure leaves the buffers already begun in the records, for [[VulkanDevice.recycleEncoded]].
    mtd encodeRuns(encoded: [..] VulkanEncodedLists, descs: [..] const SubmitDesc) fail
    {
        // Jobs start longest first, the number of commands standing for the cost of a run: the
        // runners that take the last, short runs finish close together.
        var jobs: Array!{struct {submission, run: u32}}
        .encodeOrder.clear()
        for ref record, submission in encoded
        {
            for run, index in record.runs
            {
                record.lanes[index] = cast(u32, jobs.count)
                .encodeOrder.add((run.commands << 20) | jobs.count)
                jobs.add({cast(u32, submission), cast(u32, index)})
            }

            if record.runs.count
            {
                try .createLanes(ref .queues[record.queueIndex], cast(u32, jobs.count))
            }
        }

        Swag.assert(jobs.count <= 0xF_FFFF, "translate at most 1048575 command buffers at once")
        .encodeOrder.sortReverse()

        // Each job resets, begins and ends the command buffer of its own lane: on some drivers,
        // resetting a buffer that held a large list costs as much as a part of its translation,
        // and ending one takes longer than submitting it.
        var counts: Array!{VulkanDeviceStats}
        counts.resize(jobs.count)
        var encoding = {device: me, encoded: encoded, descs: descs, jobs: jobs.toSlice(), order: .encodeOrder.toSlice(), counts: counts.toSlice()}
        try parallel for |ref encoding| rank in jobs.count
        {
            let index    = encoding.order[rank] & 0xF_FFFF
            let job      = encoding.jobs[index]
            let record   = ref encoding.encoded[job.submission]
            let desc     = ref encoding.descs[job.submission]
            let run      = record.runs[job.run]
            let queue    = ref encoding.device.queues[record.queueIndex]
            let commands = try encoding.device.beginCommands(queue, record.lanes[job.run], run.commands, ref record.weights[job.run])
            record.buffers[job.run] = commands
            for listIndex in run.first until run.first + run.count
            {
                let begin   = desc.timings.count ? Time.monotonicTicks() : 0
                var encoder = encoding.device.encoder(desc.lists[listIndex], record.queueIndex, commands)
                try encoder.run()
                addCounts(ref encoding.counts[index], encoder.counts)
                if desc.timings.count
                {
                    desc.timings[listIndex] = {begin, Time.monotonicTicks()}
                }
            }

            try check(encoding.device.endCommands(commands, job.run + 1 == record.runs.count), "vkEndCommandBuffer")
        }

        for job, index in jobs
        {
            addCounts(ref encoded[job.submission].counts, counts[index])
        }
    }

    // Returns the command buffers of a record that is not submitted to their lanes.
    mtd recycleEncoded(encoded: *VulkanEncodedLists)
    {
        let queue = ref .queues[encoded.queueIndex]
        for buffer, index in encoded.buffers where buffer != cast(VkCommandBuffer, 0)
        {
            .recycle(queue, buffer, encoded.lanes[index], encoded.weights[index], queue.submitted)
        }

        encoded.buffers.clear()
        encoded.runs.clear()
    }

    // Drops what [[ISubmissionEncoding.encodeAhead]] translated and no submission took.
    mtd discardEncoded()
    {
        for ref record in .encodedAhead
        {
            .recycleEncoded(record)
        }

        .encodedAhead.clear()
        .nextEncoded = 0
    }

    // Moves to `encoded` the command buffers translated ahead for `desc`, if any. Records are
    // taken in order: any other submission drops those that remain.
    mtd takeEncoded(desc: SubmitDesc, queueIndex: u32, encoded: *VulkanEncodedLists)->bool
    {
        if .nextEncoded == .encodedAhead.count
        {
            return false
        }

        let record = ref .encodedAhead[.nextEncoded]
        if record.queueIndex != queueIndex or not record.names(desc.lists)
        {
            .discardEncoded()
            return false
        }

        .nextEncoded += 1
        let ahead = not record.runs.isEmpty()
        if ahead
        {
            deref encoded = #move deref record
        }

        if .nextEncoded == .encodedAhead.count
        {
            .encodedAhead.clear()
            .nextEncoded = 0
        }

        return ahead
    }
}

impl ISubmissionEncoding for VulkanDevice
{
    mtd impl encodeAhead(submissions: [..] const SubmitDesc)
    {
        .discardEncoded()
        var commands = 0_u64
        var lists    = 0_u64
        for desc in submissions
        {
            commands += commandsOf(desc.lists)
            lists    += desc.lists.count
        }

        if lists < 2 or commands < .parallelCommands
        {
            return
        }

        // Pipelines whose shaders cooked take the place of their fallback before any list reads
        // them, and stay until the last of these submissions.
        .pollShaderReload()
        .publishCompletedPipelines()
        let limit = .runCommands(commands)
        for desc in submissions
        {
            // A structure gets its scratch memory when its submission records the build. Lists
            // that cannot run leave their error to their submission too.
            var ahead = true
            for list in desc.lists where list.builds
            {
                ahead = false
                break
            }

            catch .checkLists(desc.lists)
            {
                ahead = false
            }

            let queueIndex = .kindQueue[cast(u32, desc.queue)]
            var record     = ahead ? VulkanEncodedLists.plan(queueIndex, desc.lists, limit) : VulkanEncodedLists{queueIndex: queueIndex}
            record.nameLists(desc.lists)
            .encodedAhead.add(#move record)
        }

        catch .encodeRuns(.encodedAhead.toSlice(), submissions)
        {
            .discardEncoded()
        }
    }
}
