#global internal

using Core, Core.Math

// Keeps a ready delivery alive while a transfer batch can still read its bytes.
func keepStreamRead(device: *VulkanDevice, loader: *Streaming.Loader, request: Streaming.Request) fail
    where device keeps loader
    where ends loader
{
    let claim = loader.retainReady(request)
    Swag.assert(claim.isValid(), "a transfer must keep a ready delivery alive")
    defer #fail loader.release(claim)
    try device.onStreamRetired(func|loader, claim|() { loader.release(claim) })
}

// Reclamation the stream owners have yet to publish after a base upload was refused.
#[Swag.EnumFlags]
enum StreamTrim: u8
{
    None   = 0
    Images = 1
    Meshes = 2
}

// One ready delivery eligible for the device's remaining memory.
struct StreamingUpload
{
    priority: f32
    index:    u32
    image:    bool
    urgent:   bool     // Visible base data can reclaim optional detail when it cannot fit.
    fallback: bool     // An alternative to the preferred image deliveries.
}

impl StreamingUpload
{
    // Hidden replacement bases compete with visible bases at their lowest screen coverage.
    const HandoffReadBoost = 32_f32

    // Visible base data comes first. Coverage compares unlike asset types in screen units.
    // Detail uses the excess of projected error or magnification over its desired level.
    func rank(visible, base: bool, coverage, weight, detail: f32)->f32
    {
        let need = base ? Math.log2(Math.max(coverage * weight, MeshStreaming.MinMeasure)) : detail
        return (visible ? 128 : 0) + (base ? 64 : 0) + Math.clamp(need, -30, 30)
    }

    func compare(left, right: StreamingUpload)->s32
    {
        if left.fallback != right.fallback
        {
            return left.fallback ? 1 : -1
        }

        if left.priority != right.priority
        {
            return right.priority <=> left.priority
        }

        if left.image != right.image
        {
            return left.image ? 1 : -1
        }

        return left.index <=> right.index
    }
}

internal impl Renderer
{
    // Keep the last published resources usable when the loader owns its request tables.
    // Always harvest an available plan. The previous visibility counts may predate
    // this camera. The write loop enforces the deadline against the actual uploads.
    mtd admitStreaming(images: maybe *ImageStreaming, meshes: maybe *MeshStreaming, capped, viewDemandOnly: bool, budget: StreamingFrameBudget) fail
    {
        let renderer = me
        if let textures = images where textures.planner
        {
            if textures.planAvailable() and
               try textures.loader.tryBatch(func|renderer, textures, meshes, capped, viewDemandOnly, ref budget|() fail
            {
                try renderer.admitMeshBatch(textures, meshes, capped, viewDemandOnly, budget)
            })
            {
                return
            }

            try .admitMeshBatch(null, meshes, capped, viewDemandOnly, budget)
            return
        }

        try .admitMeshBatch(images, meshes, capped, viewDemandOnly, budget)
    }

    mtd admitMeshBatch(images: maybe *ImageStreaming, meshes: maybe *MeshStreaming, capped, viewDemandOnly: bool, budget: StreamingFrameBudget) fail
    {
        let renderer = me
        if let geometry = meshes where geometry.planner
        {
            // The workers take the loader for a moment at each page, and pages come by the thousand: a frame that gave up at the
            // first refusal would leave the meshes without detail for seconds. It tries again in the time that streaming has.
            let waiting  = .frameProfiler.beginJob("wait for mesh loader")
            let admitted = try geometry.loader.tryBatch(func|renderer, images, geometry, capped, viewDemandOnly, waiting, ref budget|() fail
            {
                renderer.frameProfiler.endJob(waiting)
                try renderer.pumpStreaming(images, geometry, capped, viewDemandOnly, budget)
            },
                                                        retry: func|ref budget|()->bool => budget.clock.isRunning() and budget.hasRoom())
            if admitted
            {
                return
            }

            .frameProfiler.endJob(waiting)

            if images
            {
                try .pumpStreaming(images, null, capped, viewDemandOnly, budget)
            }

            return
        }

        if images or meshes
        {
            try .pumpStreaming(images, meshes, capped, viewDemandOnly, budget)
        }
    }

    // The logical texture and mesh planners still select their levels and budgets. Commit
    // their ready deliveries together, so the Vulkan ceiling sees the most useful data first.
    mtd pumpStreaming(images: maybe *ImageStreaming, meshes: maybe *MeshStreaming, capped: bool = false, viewDemandOnly = false, budget: StreamingFrameBudget = {}) fail
    {
        .streamUploads.clear()
        .streamCopyBytes = 0
        if .device is VulkanDevice as device where budget.clock.isRunning()
        {
            .streamCopyBytes = cast(u64, device.streamCopyRate() * budget.gpuNs * budget.pace)
            .streamScheduler?.stagingBudget.setLimit(Cook.hostTransferBudget(Streaming.MinStagingBytes))
        }

        var trim           = .streamTrim
        let trimming       = trim != .None
        var imageBaseReady = false
        var meshBaseReady  = false
        let preparing      = .frameProfiler.beginJob("stream prepare")
        let readyImages    = images and images.planAvailable() ? images : null
        if let ready = readyImages
        {
            // The previous planner is finished. Split the target streaming interval
            // across headers, requests and updates before starting the next one.
            ready.uploads.budget = .streamCopyBytes * MappedUploadPool.LoanFrames
            ready.copyBytes   = ready.untimed or .imageUploadFixed ? 0_u64 : .streamCopyBytes
            ready.pace        = ready.untimed ? 1 : budget.pace
            ready.sliceMicros = cast(u64, budget.gpuNs * budget.pace / 3000)
            var published = false
            if let planner = ready.planner
            {
                published = try .takeImagePlan(ready, planner, trimming ? 0_u64 : .imageMemoryBudget, .imageUploadBudget, viewDemandOnly)
            }
            else
            {
                ready.viewDemandOnly = viewDemandOnly
                try .prepareImageUploads(ready, trimming, preparing)
                published = not ready.dropsPending
            }

            if published or ready.active.items.isEmpty()
            {
                trim &= ~StreamTrim.Images
                if not trimming
                {
                    .imageBudgetPending = false
                }
            }

            if let planner = ready.planner
            {
                let available = ready.untimed ? Math.min(planner.uploads.count, 64) : planner.uploads.count
                .streamUploads.add(planner.uploads.toSlice()[0 until available])
                imageBaseReady = planner.baseReady
            }
            else
            {
                imageBaseReady = ready.rankImageUploads(ref .streamUploads)
            }
        }

        if meshes
        {
            meshes.pageUploads.budget = .streamCopyBytes * MappedUploadPool.LoanFrames

            let earlier = meshes.ready.count
            if .prepareMeshUploads(meshes, trimming)
            {
                trim &= ~StreamTrim.Meshes
                if not trimming
                {
                    .meshBudgetPending = false
                }
            }

            let count = meshes.ready.count
            let first = meshes.planner and count ? meshes.planner.nextUpload % count : 0
            let batch = meshes.planner ? Math.min(count, meshes.slice(64)) : count
            // Give freshly delivered bases a chance while the rotating window drains older work.
            let recent = count > batch ? Math.min(count - earlier, meshes.slice(16)) : 0
            for offset in batch + recent
            {
                let fresh = offset >= batch
                let index = fresh ? earlier + offset - batch : (first + offset) % count
                if fresh and (count + index - first) % count < batch
                {
                    continue
                }

                let delivery = meshes.ready[index]
                if not .pendingMeshUpload(delivery)
                {
                    continue
                }

                let mesh       = ref meshes.meshes[delivery.mesh]
                let continuing = delivery.level == MeshStreaming.Whole and mesh.cookedDelivery == delivery.request
                let level      = continuing ? mesh.resident - 1 : delivery.level

                // A finer traced proxy still competes as detail once the camera has a drawable level.
                let firstLevel = level == MeshStreaming.Whole or level + 1 == mesh.levels.count
                let base       = firstLevel and
                                 not .primitives[mesh.primitive].indexCount and
                                 not meshes.hasDrawableBase(delivery.mesh, ref .clusterTables)
                let visible = mesh.seen or mesh.shadow > 0
                let detail  = level == MeshStreaming.Whole ? meshes.need(mesh) : meshes.levelPriority(mesh, level)
                let urgent  = base and (visible or mesh.handoffRefs != 0)
                .streamUploads.add({StreamingUpload.rank(visible or urgent, base, mesh.coverage, mesh.priority, detail), cast(u32, index), false, urgent})
                meshBaseReady = meshBaseReady or urgent
            }

            if let planner = meshes.planner
            {
                planner.nextUpload = first + batch
            }
        }

        if meshes or (readyImages and not readyImages.planner)
        {
            .streamUploads.sort(ref StreamingUpload.compare)
        }

        .frameProfiler.endJob(preparing)
        let writing = .frameProfiler.beginJob("stream writes")

        // When both types need visible base data, keep bundled detail out of their first
        // allocations. It can compete at its own priority on the following frame.
        let baseOnly     = capped and imageBaseReady and meshBaseReady
        var meshUploaded = 0_u64
        var imageUploaded = 0_u64
        var blockedBase  = false

        // An expired window still gets one visible base attempt. If the previous
        // attempt stalled, start with the next urgent base in the ranked uploads.
        var reserved = 0_u64
        let next = .streamReserveNext
        .streamReserveNext = 0
        if next and next < .streamUploads.count and .streamUploads[next].urgent and not budget.hasRoom()
        {
            reserved = next
            .streamUploads.swap(0, reserved)
        }

        var attempted = false
        for upload in .streamUploads
        {
            let expired = not budget.hasRoom()
            if expired and (attempted or not upload.urgent)
            {
                break
            }

            if upload.image
            {
                let textures = unwrap images
                if not textures.canUpdateImages()
                {
                    continue
                }

                var raise = textures.raises[upload.index]
                if raise.fallback and raise.uploadBytes > textures.frameUpload(.imageUploadBudget) - Math.min(imageUploaded, textures.frameUpload(.imageUploadBudget))
                {
                    continue
                }

                let image = ref textures.images[raise.image]
                let missingBase    = not image.residentBytes
                let baseOverBudget = missingBase and textures.minimumResidentBytes > .imageMemoryBudget
                if baseOverBudget and textures.frame < image.baseUploadRetryFrame
                {
                    continue
                }

                // Work that depends on a drop has to wait for the bytes to leave the resident set.
                let other = textures.residentBytes - image.residentBytes
                let room  = textures.dropsPending ? .imageMemoryBudget - Math.min(other, .imageMemoryBudget) : Swag.U64.Max
                if (expired or baseOnly or raise.residentBytes > room) and upload.urgent and raise.partCount > 1
                {
                    raise.first     = image.tailFirst
                    raise.partFirst += raise.partCount - 1
                    raise.partCount = 1
                    raise.uploadBytes   = raise.baseUploadBytes
                    raise.residentBytes = raise.baseResidentBytes
                }

                if raise.residentBytes > room
                {
                    continue
                }

                let changes     = textures.changes
                let preparation = image.preparation
                let sequence    = image.transfer.sequence
                attempted = true
                if expired
                {
                    .streamReserveNext = reserved + 1
                }

                catch .raiseLevels(textures, raise, writing) as error
                {
                    if not (error is GpuMemoryBudgetError)
                    {
                        fail error
                    }

                    if missingBase
                    {
                        let delay = baseOverBudget ? ImageStreaming.BaseUploadRetryFrames : 1
                        image.baseUploadRetryFrame = textures.frame + delay
                    }

                    textures.loader.grantPeerStagingProgress()
                    blockedBase = blockedBase or upload.urgent
                    continue
                }

                let published = textures.changes != changes
                let transferChanged = image.transfer.sequence != sequence
                if (transferChanged and image.transfer.sequence != 0) or (published and sequence == 0)
                {
                    imageUploaded += raise.uploadBytes
                }

                if expired and (published or transferChanged or image.preparation != preparation)
                {
                    .streamReserveNext = 0
                }

                continue
            }

            let geometry = unwrap meshes
            let delivery = geometry.ready[upload.index]
            let mesh     = ref geometry.meshes[delivery.mesh]
            if delivery.level != MeshStreaming.Whole and delivery.level + 1 != mesh.resident
            {
                continue
            }

            let written  = meshUploaded
            let resident = mesh.resident
            let stage    = mesh.stage
            let sequence = mesh.uploadSequence
            attempted = true
            if expired
            {
                .streamReserveNext = reserved + 1
            }

            catch .writeDelivery(geometry, delivery, ref meshUploaded,
                                 baseOnly: (expired or baseOnly) and upload.urgent, urgent: upload.urgent) as error
            {
                if not Gpu.isMemoryExhaustion(error)
                {
                    fail error
                }

                // Leave the published level usable until its replacement can be written.
                .releaseBlockedMeshDelivery(geometry, delivery, error)
                geometry.loader.grantPeerStagingProgress()
                blockedBase = blockedBase or upload.urgent
                continue
            }

            if expired and (meshUploaded != written or mesh.resident != resident or mesh.stage != stage or mesh.uploadSequence != sequence)
            {
                .streamReserveNext = 0
            }
        }

        .frameProfiler.endJob(writing)

        // A busy owner keeps its trim request until its drop work is published. The device
        // continues to charge retired resources until the GPU finishes with them.
        if blockedBase
        {
            if .imageStreaming or images
            {
                trim |= .Images
            }

            if .meshStreaming or meshes
            {
                trim |= .Meshes
            }
        }

        .streamTrim = trim
        if meshes
        {
            if let planner = meshes.planner
            {
                for _ in Math.min(meshes.ready.count, meshes.slice(64))
                {
                    if meshes.ready.isEmpty()
                    {
                        break
                    }

                    planner.nextCleanup %= meshes.ready.count
                    if .pendingMeshUpload(meshes.ready[planner.nextCleanup])
                    {
                        planner.nextCleanup += 1
                    }
                    else
                    {
                        meshes.ready.removeAt(planner.nextCleanup)
                    }
                }
            }
            else
            {
                var kept = 0_u64
                for delivery in meshes.ready where .pendingMeshUpload(delivery)
                {
                    meshes.ready[kept] = delivery
                    kept += 1
                }

                meshes.ready.resize(kept)
            }

            let trimClusters = trimming or blockedBase
            let policy = MeshPlanPolicy.capture(meshes, .meshPlanBudget())
            var clusterRoomKnown = true
            var clusterRoom = trimClusters ? 0 : meshes.clusterBudget
            if let planner = meshes.planner where not meshes.active.items.isEmpty()
            {
                clusterRoomKnown = planner.appliedPolicy.serves(policy)
                clusterRoom      = planner.appliedPolicy.remaining(clusterRoom, policy)
            }

            // Keep the resident cut while the classic plan recalculates how much room it leaves.
            if meshes.hasClusters and budget.hasRoom() and (trimClusters or clusterRoomKnown)
            {
                let clusters = .frameProfiler.beginJob("stream clusters")
                defer .frameProfiler.endJob(clusters)
                var pagesUploaded = .meshPageSpent(meshUploaded)
                catch .pumpMeshClusters(meshes, clusterRoom, ref pagesUploaded, budget) as error
                {
                    if not (error is GpuMemoryBudgetError)
                    {
                        fail error
                    }
                }
            }
        }

        if let ready = readyImages
        {
            let finishing = .frameProfiler.beginJob("stream finish images")
            if ready.planner
            {
                ready.startPlan(.imageMemoryBudget, .imageUploadBudget, .streamTrim != .None, viewDemandOnly)
            }
            else
            {
                .finishImageUploads(ready)
            }

            .frameProfiler.endJob(finishing)
        }
    }

    // Advances textures alone when testing the texture stream's budgets.
    mtd pumpImages() fail => try .pumpStreaming(.imageStreaming, null)
}
