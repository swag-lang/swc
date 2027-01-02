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
    waitingCook:    bool
    drawable:       bool
    complete:       bool
    failed:         bool
    settled:        bool
    visible:        bool
    visibleSettled: bool
    coarse:         bool
    format:         TextureFormat
}

enum ImageEditKind: u8
{
    Activation
    Priority
    Handoff
}

struct ImageEdit
{
    image:    u32
    kind:     ImageEditKind
    enabled:  bool
    priority: f32
}

struct CameraImageDemand
{
    image:    u32
    scale:    f32
    coverage: f32
}

// The device thread owns the demand buffer and the worker owns its sample. While planning,
// the worker borrows the image records and loader. GPU handles remain published until the
// device thread takes the plan. No frame waits for the worker to return the records.
#[Swag.NoCopy]
struct ImagePlanner
{
    scheduler: maybe *StreamingScheduler
    work:      Swag.Work

    demand:          Array!{ImageDemand}
    demandFrame:     u64
    sample:          Array!{ImageDemand}
    sampleFrame:     u64
    demanded:        Array!{u32}      // Only images touched by the current demand sample.
    sampleCount:     u64
    priorityChanged: bool
    edits:           Array!{ImageEdit}   // The device thread queues edits while the worker owns the image records.

    cameraDemand:    Array!{CameraImageDemand}   // CPU demand before adding the batch's GPU samples.

    ready:          bool
    budget:         u64
    uploadBudget:   u64
    viewDemandOnly: bool     // Whether the plan requested finer mips only for measured demand.
    planning:       bool
    mapped:         Array!{u32}
    mappedTails:    Array!{u32}     // Bases offered before any mapped detail during prefetch.
    nextMapped:     u64     // Resume a scan cut short by refused leases.
    nextMappedTail: u64
    drops:          Array!{u32}
    uploads:        Array!{StreamingUpload}
    baseReady:      bool
    cancelled:      Array!{*Gpu.VulkanImagePreparation}
    abandoned:      Array!{u32}     // Transfers that no longer serve the worker's plan.
    stats:          ImageStreamingStats
    nextStats:      ImageStreamingStats
}

impl ImagePlanner
{
    // Unchanged frames can publish a sample every draw. Only a change in coverage, scale or
    // membership needs to wake a renderer that has already processed its last sample.
    mtd const hasPendingInput()->bool
    {
        if .priorityChanged
        {
            return true
        }

        if .sampleFrame == .demandFrame
        {
            return false
        }

        if .demanded.count != .sampleCount
        {
            return true
        }

        for index in .demanded
        {
            if index >= .sample.count
            {
                return true
            }

            let before = ref .sample[index]
            let after  = ref .demand[index]
            if before.frame != .sampleFrame or before.scale != after.scale or before.coverage != after.coverage
            {
                return true
            }
        }

        return false
    }

    mtd captureCameraDemand()
    {
        .cameraDemand.clear()
        for index in .demanded
        {
            let sample = ref .demand[index]
            .cameraDemand.add({index, sample.scale, sample.coverage})
        }
    }
}

impl ImageStreaming
{
    mtd restoreCameraDemand(planner: *ImagePlanner)
    {
        .resetDemand()
        for sample in planner.cameraDemand
        {
            .addDemand(sample.image, sample.scale, sample.coverage)
        }
    }

    mtd const imageStatus(image: *const StreamedImage)->PublishedImageStatus
    {
        let settled  = .isSettled(image)
        let visible  = image.demand != UnseenDemand
        let drawable = image.retryBytes ? image.residentBytes != 0 :
                       image.stage == .Complete or (image.levels.levelCount and image.resident < image.levels.levelCount)
        let coarse   = visible and
                       drawable and
                       image.resident > 0 and
                       image.resident < image.levels.levelCount and
                       .levelPriority(image, image.resident - 1, 1) >= -1
        return {drawable: drawable, coarse: coarse, waitingCook: visible and image.stage == .WaitingCook,
                complete: image.stage == .Complete and not image.retryBytes, failed: image.stage == .Failed, settled: settled, visible: visible,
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
        update(ref stats.waitingCook, before.waitingCook, after.waitingCook)
        update(ref stats.drawable, before.drawable, after.drawable)
        update(ref stats.complete, before.complete, after.complete)
        update(ref stats.failed, before.failed, after.failed)
        update(ref stats.settled, before.settled, after.settled)
        update(ref stats.visible, before.visible, after.visible)
        update(ref stats.visibleSettled, before.visibleSettled, after.visibleSettled)
        update(ref stats.visibleMissing, before.visible and not before.drawable, after.visible and not after.drawable)
        update(ref stats.visibleFailed, before.visible and before.failed and not before.drawable, after.visible and after.failed and not after.drawable)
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
            output.add({StreamingUpload.rank(visible or urgent, base, image.coverage, image.priority, detail),
                        cast(u32, index), true, urgent, raise.fallback})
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
            // No worker plan will collect the packs of images that have all been stopped.
            .collectPacks()
            return
        }

        let planner = unwrap .planner
        planner.sample.resize(planner.demand.count)
        if planner.sampleFrame != planner.demandFrame
        {
            swap(ref planner.sample, ref planner.demand)
            planner.sampleFrame = planner.demandFrame
            planner.sampleCount = planner.demanded.count
        }

        planner.priorityChanged = false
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
        .requestAttempts = 0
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
            if images.viewDemandOnly
            {
                images.requestRankedLevels(.All)
            }
            else
            {
                images.requestRankedLevels(.Tails)
                images.requestRankedLevels(.Detail)
            }

            profiler?.endJob(requests)
        })
    }

    private mtd requestRankedLevels(phase: ImageReadPhase)
    {
        for key in .keys
        {
            let index = cast(u32, key & 0xFFFF_FFFF)
            .requestLevels(ref .images[index], index, phase)
        }
    }

    mtd admitMappedLevels(indices: [..] const u32, resume: *u64, phase: ImageReadPhase)
    {
        if not indices.count
        {
            deref resume = 0
            return
        }

        let count = indices.count
        let first = deref resume % count
        let refusals = .requestAttempts - .requestsMade
        var visited = 0_u64
        let visits = .untimed ? Math.min(count, cast(u64, ImageRequestAttemptsPerFrame)) : count
        for offset in visits
        {
            if not .canRequestImages()
            {
                break
            }

            let image = ref .images[indices[(first + offset) % count]]
            if image.stage == .Levels
            {
                .requestLevels(image, phase: phase)
            }

            visited += 1
        }

        if visited
        {
            // Resume the admission scan after refusals. A tail pass can use the entire cap
            // before a detail pass starts, in which case that pass keeps its earlier position.
            let refused = .requestAttempts - .requestsMade > refusals
            deref resume = refused and visited < count ? (first + visited) % count : 0
        }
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
        planner.mappedTails.clear()
        planner.drops.clear()
        planner.abandoned.clear()
        for index in .active.items
        {
            let image  = ref .images[index]
            let sample = planner.sample[index]
            let seen   = sample.frame != 0 and sample.frame == planner.sampleFrame
            image.demand   = seen ? sample.scale : UnseenDemand
            image.coverage = seen ? sample.coverage : 0
        }

        .prepareReads(memoryBudget)
        let needed = .planRaises(.frameUpload(uploadBudget), memoryBudget)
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
    // An edit can cancel requests or replace a published texture. Apply it on the device thread
    // once the worker releases the image records.
    mtd editStreamedImage(edit: ImageEdit, stamps: maybe *Cook.SourceStampRequests = null)
    {
        let images = .imageStreaming
        if not images or edit.image >= images.images.count or images.images[edit.image].decodedImage
        {
            return
        }

        if let planner = images.planner where planner.work.isPending() or planner.ready or not planner.edits.isEmpty()
        {
            if edit.kind == .Activation and planner.edits.isEmpty()
            {
                let active = edit.image < images.active.positions.count and images.active.positions[edit.image] != 0
                if active == edit.enabled
                {
                    return
                }
            }

            planner.edits.add(edit)
            return
        }

        .applyImageEdit(images, edit, stamps)
    }

    private mtd applyImageEdit(images: *ImageStreaming, edit: ImageEdit, stamps: maybe *Cook.SourceStampRequests)
    {
        switch #complete edit.kind
        {
        case .Activation:
            .setImageActivity(images, edit.image, edit.enabled, stamps)
        case .Priority:
            images.setPriority(edit.image, edit.priority, stamps)
            let image = ref images.images[edit.image]
            if edit.priority <= 0 and image.transfer.sequence and not image.transfer.dropping and
               not image.transfer.serves(image)
            {
                .discardImageTransfer(image)
            }
        case .Handoff:
            let image = ref images.images[edit.image]
            image.handoffRefs = edit.enabled ? image.handoffRefs + 1 : image.handoffRefs - 1
            images.refreshPriorities(image)
        }
    }

    private mtd publishImageEdits(images: *ImageStreaming, planner: *ImagePlanner, hasPlan: bool)
    {
        if planner.edits.isEmpty()
        {
            return
        }

        var edited: HashSet!{u32}
        var stamps: Cook.SourceStampRequests
        for edit in planner.edits
        {
            .applyImageEdit(images, edit, ref stamps)
            discard edited.add(edit.image)
        }

        planner.edits.clear()
        if not hasPlan
        {
            return
        }

        // A plan may still publish work on the untouched images. Skip every operation whose
        // image changed so that no delivery borrows a request that an edit released.
        func omitEdited(indices: *Array!{u32}, edited: *const HashSet!{u32})
        {
            var kept = 0_u64
            for index in deref indices where not edited.contains(index)
            {
                indices[kept] = index
                kept         += 1
            }

            indices.resize(kept)
        }

        omitEdited(ref planner.mapped, ref edited)
        omitEdited(ref planner.mappedTails, ref edited)
        omitEdited(ref planner.drops, ref edited)
        var kept = 0_u64
        planner.baseReady = false
        for upload in planner.uploads where not edited.contains(images.raises[upload.index].image)
        {
            planner.uploads[kept] = upload
            planner.baseReady     = planner.baseReady or upload.urgent
            kept                 += 1
        }

        planner.uploads.resize(kept)
    }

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
        let editing = .frameProfiler.beginJob("stream image edits")
        images.discardImagePlan(planner)
        .publishImageEdits(images, planner, valid)
        .frameProfiler.endJob(editing)
        if not valid
        {
            images.raises.clear()
            planner.uploads.clear()
            planner.baseReady   = false
            images.dropsPending = false
            return false
        }

        for index in planner.abandoned
        {
            let image = ref images.images[index]
            if image.transfer.sequence and not image.transfer.serves(image)
            {
                .discardImageTransfer(image)
            }
        }

        images.requestsMade    = 0
        images.requestAttempts = 0
        images.requestMicros   = 0
        let admitting = .frameProfiler.beginJob("stream image requests")
        if not planner.mapped.isEmpty()
        {
            let stream = images
            stream.loader.batch(func|stream, planner|()
            {
                stream.admitMappedLevels(planner.mappedTails.toSlice(), ref planner.nextMappedTail, .Tails)
                let phase = planner.viewDemandOnly ? ImageReadPhase.All : ImageReadPhase.Detail
                stream.admitMappedLevels(planner.mapped.toSlice(), ref planner.nextMapped, phase)
            })
        }
        else
        {
            planner.nextMapped = 0
            planner.nextMappedTail = 0
        }

        .frameProfiler.endJob(admitting)
        let dropping = .frameProfiler.beginJob("stream image drops")
        defer .frameProfiler.endJob(dropping)
        images.dropsPending = try .publishImageDrops(images, planner.drops.toSlice())
        return not images.dropsPending
    }
}
