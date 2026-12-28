#global internal

using Core

struct ImageDemand
{
    frame:    u64
    scale:    f32
    coverage: f32
}

struct PublishedImageStatus
{
    drawable:       bool
    complete:       bool
    failed:         bool
    settled:        bool
    visible:        bool
    visibleSettled: bool
    coarse:         bool
    format:         TextureFormat
}

// The device thread owns the demand buffer and the worker owns its sample. While planning,
// the worker borrows the image records and loader. GPU handles remain published until the
// device thread takes the plan. No frame waits for the worker to return the records.
#[Swag.NoCopy]
struct ImagePlanner
{
    scheduler: maybe *StreamingScheduler
    work:      Swag.Work

    demand:      Array!{ImageDemand}
    demandFrame: u64
    sample:      Array!{ImageDemand}
    sampleFrame: u64

    ready:          bool
    budget:         u64
    uploadBudget:   u64
    viewDemandOnly: bool     // Whether the plan requested finer mips only for measured demand.
    planning:       bool
    mapped:         Array!{u32}
    drops:          Array!{u32}
    uploads:        Array!{StreamingUpload}
    baseReady:      bool
    cancelled:      Array!{*Gpu.VulkanImagePreparation}
    stats:          ImageStreamingStats
    nextStats:      ImageStreamingStats
}

impl ImageStreaming
{
    mtd const imageStatus(image: *const StreamedImage)->PublishedImageStatus
    {
        let settled  = .isSettled(image)
        let visible  = image.demand != UnseenDemand
        let drawable = image.stage == .Complete or (image.levels.levelCount and image.resident < image.levels.levelCount)
        let coarse   = visible and
                       drawable and
                       image.resident > 0 and
                       image.resident < image.levels.levelCount and
                       .levelPriority(image, image.resident - 1, 1) >= -1
        return {drawable: drawable, coarse: coarse,
                complete: image.stage == .Complete, failed: image.stage == .Failed, settled: settled, visible: visible,
                visibleSettled: visible and settled, format: image.residentBytes ? image.format : .Rgba8}
    }

    // The full counters come from the worker. Account for the few records changed by the
    // device thread before the next plan starts, so stats describe what was just drawn.
    mtd recordImageStatus(before: PublishedImageStatus, image: *const StreamedImage)
    {
        let planner = .planner
        if not planner
        {
            return
        }

        func update(count: *u32, old, current: bool)
        {
            deref count = (deref count) - cast(u32, old) + cast(u32, current)
        }

        let after = .imageStatus(image)
        let stats = ref planner.stats
        update(ref stats.drawable, before.drawable, after.drawable)
        update(ref stats.complete, before.complete, after.complete)
        update(ref stats.failed, before.failed, after.failed)
        update(ref stats.settled, before.settled, after.settled)
        update(ref stats.visible, before.visible, after.visible)
        update(ref stats.visibleSettled, before.visibleSettled, after.visibleSettled)
        update(ref stats.visibleMissing, before.visible and not before.drawable, after.visible and not after.drawable)
        update(ref stats.visibleCoarse, before.coarse, after.coarse)
        update(ref stats.bc1, before.format == .Bc1, after.format == .Bc1)
        update(ref stats.bc5, before.format == .Bc5, after.format == .Bc5)
        update(ref stats.bc7, before.format == .Bc7, after.format == .Bc7)
    }

    mtd const planAvailable()->bool => not .planner or not .planner.work.isPending()

    // A catalog edit can invalidate indices and release the requests borrowed by the plan.
    // These edits, including scene teardown, run between frames.
    mtd invalidatePlan()
    {
        if let planner = .planner
        {
            planner.work.wait()
            .discardImagePlan(planner)
        }
    }

    mtd rankImageUploads(output: *Array!{StreamingUpload})->bool
        where ends output
    {
        var baseReady = false
        for raise, index in .raises
        {
            let image   = ref .images[raise.image]
            let base    = image.stage == .Whole or image.resident == image.levels.levelCount
            let visible = image.demand != UnseenDemand
            let detail  = base ? 0 : .levelPriority(image, image.resident - 1, 1)
            let urgent  = base and (visible or image.handoffRefs != 0)
            output.add({StreamingUpload.rank(visible or urgent, base, image.coverage, image.priority, detail), cast(u32, index), true, urgent})
            baseReady = baseReady or urgent
        }

        return baseReady
    }

    mtd discardImagePlan(planner: *ImagePlanner)
    {
        for job in planner.cancelled
        {
            job.cancel()
        }

        planner.cancelled.clear()
        if planner.ready
        {
            planner.stats = planner.nextStats
            planner.ready = false
        }
    }

    mtd startPlan(memoryBudget, uploadBudget: u64, trim, viewDemandOnly: bool)
        where ends any ImagePlanner.sample
    {
        if .active.items.isEmpty()
        {
            return
        }

        let planner = unwrap .planner
        planner.sample.resize(planner.demand.count)
        if planner.sampleFrame != planner.demandFrame
        {
            swap(ref planner.sample, ref planner.demand)
            planner.sampleFrame = planner.demandFrame
        }

        .viewDemandOnly = viewDemandOnly
        .frame += 1
        let images    = me
        let budget    = trim ? 0_u64 : memoryBudget
        let scheduler = unwrap planner.scheduler
        scheduler.submit(ref planner.work, func|images, planner, scheduler, budget, uploadBudget|()
        {
            let span = scheduler.beginWork("Plan texture residency")
            defer span.finish()
            images.buildPlan(planner, budget, uploadBudget)
        })
    }

    mtd prepareReads(memoryBudget: u64, profiler: maybe *FrameProfiler = null, parent: ProfileJob = {})
    {
        .headersRead   = 0
        .headerMicros  = 0
        .requestsMade  = 0
        .requestMicros = 0
        let images = me
        .loader.batch(func|images, memoryBudget, profiler, parent|()
        {
            let pump = profiler ? profiler.beginJob("texture loader", parent) : ProfileJob{}
            images.delivered.clear()
            images.loader.pump(ref images.delivered)
            profiler?.endJob(pump)
            let headers = profiler ? profiler.beginJob("texture headers", parent) : ProfileJob{}
            images.readDeliveries()
            profiler?.endJob(headers)
            let plan = profiler ? profiler.beginJob("texture plan", parent) : ProfileJob{}
            images.plan(memoryBudget)
            profiler?.endJob(plan)
            let requests = profiler ? profiler.beginJob("texture requests", parent) : ProfileJob{}
            images.keys.clear()
            for index in images.active.items
            {
                let image = ref images.images[index]
                switch image.stage
                {
                case .Levels:         images.updateRequests(image, index)
                case .Header, .Whole: images.followDemand(image)
                default:              break
                }
            }

            Slice.sort(images.keys.toSlice())
            for key in images.keys
            {
                let index = cast(u32, key & 0xFFFF_FFFF)
                images.requestLevels(ref images.images[index], index)
            }

            profiler?.endJob(requests)
        })
    }

    mtd buildPlan(planner: *ImagePlanner, memoryBudget, uploadBudget: u64)
        where ends .drops
        where ends planner.drops
        where ends planner.uploads
    {
        planner.planning       = true
        planner.budget         = memoryBudget
        planner.uploadBudget   = uploadBudget
        planner.viewDemandOnly = .viewDemandOnly
        defer planner.planning = false
        planner.mapped.clear()
        planner.drops.clear()
        for index in .active.items
        {
            let image  = ref .images[index]
            let sample = planner.sample[index]
            let seen   = sample.frame != 0 and sample.frame == planner.sampleFrame
            image.demand   = seen ? sample.scale : UnseenDemand
            image.coverage = seen ? sample.coverage : 0
        }

        .prepareReads(memoryBudget)
        let needed = .planRaises(uploadBudget, memoryBudget)
        if needed and .evictable
        {
            .planDrops(needed)
            for index in .active.items where .images[index].levels.levelCount and .images[index].dropTo > .images[index].resident
            {
                planner.drops.add(index)
            }
        }

        planner.uploads.clear()
        planner.baseReady = .rankImageUploads(ref planner.uploads)
        planner.uploads.sort(ref StreamingUpload.compare)
        .finishPlan()
        planner.nextStats = .readStats()
        planner.ready     = true
    }
}

impl Renderer
{
    // Takes a completed plan. Mapped staging allocations and descriptor changes belong to the
    // device thread. Their admission limits are checked between operations.
    //
    // A plan built under looser limits than the current ones is dropped: a smaller upload budget,
    // or prefetch where only measured demand now counts. A stricter plan still applies, so a
    // renderer that alternates between the two policies keeps loading.
    #[Swag.Discardable]
    mtd takeImagePlan(images: *ImageStreaming, planner: *ImagePlanner, budget, uploadBudget: u64, viewDemandOnly: bool)->bool fail
    {
        images.updates      = 0
        images.updateMicros = 0
        let valid = planner.ready and
                    planner.budget == budget and
                    planner.uploadBudget <= uploadBudget and
                    (planner.viewDemandOnly or not viewDemandOnly)
        images.discardImagePlan(planner)
        if not valid
        {
            images.raises.clear()
            planner.uploads.clear()
            planner.baseReady   = false
            images.dropsPending = false
            return false
        }

        images.requestsMade  = 0
        images.requestMicros = 0
        let stream = images
        stream.loader.batch(func|stream, planner|()
        {
            for index in planner.mapped
            {
                if stream.requestsMade >= ImageStreaming.ImageRequestsPerFrame or stream.requestMicros >= ImageStreaming.ImageAdmissionMicros
                {
                    break
                }

                let image = ref stream.images[index]
                if image.stage == .Levels
                {
                    stream.requestLevels(image)
                }
            }
        })

        images.dropsPending = try .publishImageDrops(images, planner.drops.toSlice())
        return not images.dropsPending
    }
}
