#global internal

using Core, Core.Threading

/*
Pipelines are built on threads of their own rather than on the shared task pool. One driver
compilation can last tens of seconds, and the pool admits a single background body at a time
once memory runs low: a large scene would then build its pipelines one after another, behind
the longest of them and behind every texture and mesh decode.

A lane takes a waiting base material first so the scene can draw. Prepared passes and exact
materials then share admission in enqueue order. Among the exact materials, those that the
latest frames ask for pass first: what the camera shows does not wait for what it left.
*/

// One thread that builds pipelines, started with the first one it is given.
//
// It is busy while it holds a job. The device's `pipelineLock` guards both.
#[Swag.NoCopy]
struct VulkanPipelineLane
{
    executor: Swag.Executor
    cook:     maybe *VulkanCookJob
    prepared: maybe *VulkanPreparedPipeline
}

impl VulkanPipelineLane
{
    // Lanes that build even when memory is low.
    const MinCount = 2_u32

    // Free physical memory each further lane asks for before it starts a pipeline.
    const HeadroomBytes = 1024 * 1024 * 1024_u64

    // Building time after which the pipeline cache is worth a save before the device closes.
    const UnsavedNs = 2_000_000_000_u64

    // Returns how many pipelines a device builds at once: a third of the processor, so that
    // frames and streaming keep the rest. A compile-time run has no threads.
    func defaultCount()->u32 => Swag.jit() ? 0 : Hardware.processorShare(MinCount, 3)

    mtd const isBusy()->bool => .cook != null or .prepared != null

    // Runs the job the lane holds.
    mtd run()
    {
        if let job = .cook
        {
            job.run()
        }
        else if let job = .prepared
        {
            job.run()
        }
    }
}

impl VulkanDevice
{
    // Returns the maximum number of concurrent background pipeline builds.
    public mtd pipelineConcurrency()->u32
    {
        Sync.scopedLock(ref .pipelineLock)
        return .pipelineLaneLimit
    }

    // Limits new pipeline builds. Zero pauses admission, while work already running can finish.
    // Raising the limit admits waiting work under the device's memory policy.
    public mtd setPipelineConcurrency(limit: u32)
    {
        .pipelineLock.lock()
        let increased = limit > .pipelineLaneLimit
        .pipelineLaneLimit = limit
        .addPipelineLanes(limit)
        .pipelineLock.unlock()

        if increased
        {
            .startPipelines()
        }
    }

    // Creates the lanes missing for `count` of them, called under the lock. A lane stays in place, as
    // its thread holds its address.
    mtd addPipelineLanes(count: u32)
    {
        while .pipelineLanes.count < count
        {
            .pipelineLanes.add(Memory.new!{VulkanPipelineLane}())
        }
    }

    // Hands waiting pipelines to the idle lanes, the most urgent first.
    //
    // A job leaves the waiting list as its work is submitted, both under the lock: whoever finds
    // it started can wait for its work.
    mtd startPipelines()
    {
        Sync.scopedLock(ref .pipelineLock)
        for
        {
            let idle = .idleLane()
            if not idle
            {
                return
            }

            let lane: *VulkanPipelineLane = idle
            lane.cook = .nextCook(essential: true)
            if not lane.cook
            {
                // All remaining material cooks are exact, in enqueue order.
                let exactOrder = .waitingCooks.isEmpty() ? Swag.U64.Max : .waitingCooks[0].queueOrder
                lane.prepared = .nextPrepared(before: exactOrder)
                if not lane.prepared
                {
                    lane.cook = .nextCook(essential: false)
                    if not lane.cook
                    {
                        lane.prepared = .nextPrepared(before: Swag.U64.Max)
                    }
                }
            }

            if not lane.isBusy()
            {
                return
            }

            if not lane.executor.isStarted()
            {
                lane.executor.start("Prism Pipeline", .Background)
            }

            let work = lane.cook ? ref lane.cook.work : ref (unwrap lane.prepared).work
            work.submit(func|device = me, lane|()
            {
                let start = deviceProfileNow()
                lane.run()
                device.releaseLane(lane, deviceProfileNow() - start)
            },
                        .Background,
                        ref lane.executor)
        }
    }

    // Takes `job` out of the waiting list, and returns whether it was there: the caller then
    // runs it or drops it.
    mtd takeWaitingCook(job: *VulkanCookJob)->bool
    {
        Sync.scopedLock(ref .pipelineLock)
        for index in .waitingCooks.count where .waitingCooks[index] == job
        {
            .waitingCooks.removeAtOrdered(index)
            job.waiting = false
            return true
        }

        return false
    }

    // Returns whether `job` waits for a lane.
    mtd isCookWaiting(job: *VulkanCookJob)->bool
    {
        Sync.scopedLock(ref .pipelineLock)
        return job.waiting
    }

    // Frees `lane`, which spent `elapsed` nanoseconds on its job, and gives the lanes the next ones.
    private mtd releaseLane(lane: *VulkanPipelineLane, elapsed: u64)
    {
        .pipelineLock.lock()
        lane.cook        = null
        lane.prepared    = null
        .pipelineBuildNs += elapsed
        .saveBuiltPipelines()
        .pipelineLock.unlock()
        .startPipelines()
    }

    // Saves the pipeline cache off the lanes once they built everything asked of them, called under
    // the lock: a program that does not close its device would otherwise build it all again.
    private mtd saveBuiltPipelines()
    {
        if not .pipelineStore or
           .pipelineBuildNs < VulkanPipelineLane.UnsavedNs or
           .waitingCooks.count or
           .pipelineSave.isPending()
        {
            return
        }

        for lane in .pipelineLanes where lane.isBusy()
        {
            return
        }

        for job in .preparedJobs where not job.started
        {
            return
        }

        .pipelineBuildNs = 0
        .pipelineSave.submit(func|device = me|() { device.saveIdlePipelineCache() }, .Background)
    }

    // Saves the pipeline cache, or leaves it to the end of the driver compilations under way.
    //
    // The device thread also compiles, outside the lanes. Intel's driver crashes when the cache is
    // read while another thread compiles into it, although Vulkan synchronizes both calls.
    private mtd saveIdlePipelineCache()
    {
        if not .pipelineCacheLock.tryLock()
        {
            Sync.scopedLock(ref .pipelineLock)
            .pipelineBuildNs = Math.max(.pipelineBuildNs, VulkanPipelineLane.UnsavedNs)
            return
        }

        defer .pipelineCacheLock.unlock()
        .savePipelineCache()
    }

    // Ends a driver compilation started under the shared cache lock, and starts the save it held back.
    mtd endDriverBuild()
    {
        .pipelineCacheLock.unlockShared()
        Sync.scopedLock(ref .pipelineLock)
        .saveBuiltPipelines()
    }

    // Returns a lane that may start a pipeline now, called under the lock.
    //
    // A driver compilation can take hundreds of megabytes, so the lanes past the first ones
    // start only while memory is left for them. The answer leaves room for `spare` more pipelines.
    private mtd idleLane(spare = 0_u32)->maybe *VulkanPipelineLane
    {
        if not .pipelineLaneLimit
        {
            return null
        }

        var idle: maybe *VulkanPipelineLane
        var busy = spare
        for lane, index in .pipelineLanes
        {
            if lane.isBusy()
            {
                busy += 1
            }
            else if index < .pipelineLaneLimit and not idle
            {
                idle = lane
            }
        }

        // Lanes above a reduced limit may still be finishing a build.
        if busy >= .pipelineLaneLimit
        {
            return null
        }

        if busy < VulkanPipelineLane.MinCount
        {
            return idle
        }

        let memory = Swag.availablePhysicalMemory()
        if memory.valid and memory.bytes < VulkanPipelineLane.HeadroomBytes
        {
            return null
        }

        #static if #os == Swag.TargetOs.Linux
        {
            if pipelineCgroupHeadroom() < VulkanPipelineLane.HeadroomBytes
            {
                return null
            }
        }

        return idle
    }

    // Takes a waiting material cook of one kind, called under the lock: those found in the cache first, then
    // those a draw asked for last ([[VulkanCookJob.askedRound]]), the oldest first.
    mtd nextCook(essential: bool)->maybe *VulkanCookJob
    {
        let compiles = .mayCompile()
        var chosen   = Swag.U64.Max
        var latest   = 0_u64
        for job, index in .waitingCooks where job.essential == essential
        {
            let origin = job.stageOrigin()
            if origin == .Cached
            {
                chosen = index
                break
            }

            // The end of a lookup calls the lanes again. An essential job does not wait for it,
            // as no other work may take its lane meanwhile: the lane waits for the lookup.
            if essential or (compiles and (origin == .Missing or not job.searched))
            {
                let round = job.askedRound.load()
                if chosen == Swag.U64.Max or round > latest
                {
                    chosen = index
                    latest = round
                }
            }
        }

        if chosen == Swag.U64.Max
        {
            return null
        }

        let job = .waitingCooks[chosen]
        .waitingCooks.removeAtOrdered(chosen)
        job.waiting = false
        return job
    }

    // Returns whether a lane may compile shaders now, called under the lock.
    //
    // A compilation leaves a lane free, when there are several: a pipeline found in the cache must
    // not wait for it, as a renderer draws its surfaces only once that pipeline is there.
    private mtd mayCompile()->bool
    {
        for lane in .pipelineLanes
        {
            if let job = lane.cook
            {
                if job.stageOrigin() != .Cached
                {
                    return .idleLane(spare: 1) != null
                }
            }
        }

        return true
    }

    // Takes the oldest pending preparation before the given queue position, under the lock.
    private mtd nextPrepared(before: u64)->maybe *VulkanPreparedPipeline
    {
        for job in .preparedJobs where not job.started
        {
            if job.queueOrder >= before
            {
                return null
            }

            job.started = true
            return job
        }

        return null
    }
}
