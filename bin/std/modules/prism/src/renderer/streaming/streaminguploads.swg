#global internal

using Core, Core.Math

// One ready delivery eligible for the device's remaining memory.
struct StreamingUpload
{
    priority: f32
    index:    u32
    image:    bool
    urgent:   bool     // Visible base data can reclaim optional detail when it cannot fit.
}

impl StreamingUpload
{
    // Visible base data comes first. Coverage compares unlike asset types in screen units.
    // Detail uses the excess of projected error or magnification over its desired level.
    func rank(visible, base: bool, coverage, weight, detail: f32)->f32
    {
        let need = base ? Math.log2(Math.max(coverage * weight, MeshStreaming.MinMeasure)) : detail
        return (visible ? 128 : 0) + (base ? 64 : 0) + Math.clamp(need, -30, 30)
    }

    func compare(left, right: StreamingUpload)->s32
    {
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
    // The logical texture and mesh planners still select their levels and budgets. Commit
    // their ready deliveries together, so the Vulkan ceiling sees the most useful data first.
    mtd pumpStreaming(images: maybe *ImageStreaming, meshes: maybe *MeshStreaming, capped: bool = false) fail
    {
        .streamUploads.clear()
        var imageBaseReady = false
        var meshBaseReady  = false
        let preparing = .frameProfiler.beginJob("stream prepare")
        if images
        {
            try .prepareImageUploads(images, .streamTrim, preparing)
            for raise, index in images.raises
            {
                let image   = ref images.images[raise.image]
                let base    = image.stage == .Whole or image.resident == image.levels.levelCount
                let visible = image.demand != UnseenDemand
                let detail  = base ? 0 : images.levelPriority(image, image.resident - 1, 1)
                let urgent  = visible and base
                .streamUploads.add({StreamingUpload.rank(visible, base, image.coverage, image.priority, detail), cast(u32, index), true, urgent})
                imageBaseReady = imageBaseReady or urgent
            }
        }

        if meshes
        {
            .prepareMeshUploads(meshes, .streamTrim)
            for delivery, index in meshes.ready where .pendingMeshUpload(delivery)
            {
                let mesh    = ref meshes.meshes[delivery.mesh]
                let continuing = delivery.level == MeshStreaming.Whole and mesh.cookedDelivery == delivery.request
                let level      = continuing ? mesh.resident - 1 : delivery.level
                let base       = level == MeshStreaming.Whole or level >= Math.min(mesh.proxy, cast(u32, mesh.levels.count - 1))
                let visible    = mesh.seen or mesh.shadow > 0
                let detail     = base ? 0 : meshes.levelPriority(mesh, level)
                let urgent  = visible and base
                .streamUploads.add({StreamingUpload.rank(visible, base, mesh.coverage, mesh.priority, detail), cast(u32, index), false, urgent})
                meshBaseReady = meshBaseReady or urgent
            }
        }

        .streamUploads.sort(ref StreamingUpload.compare)
        .frameProfiler.endJob(preparing)
        let writing = .frameProfiler.beginJob("stream writes")

        // When both types need visible base data, keep bundled detail out of their first
        // allocations. It can compete at its own priority on the following frame.
        let baseOnly     = capped and imageBaseReady and meshBaseReady
        var meshUploaded = 0_u64
        var blockedBase  = false
        for upload in .streamUploads
        {
            if upload.image
            {
                let textures = unwrap images
                if textures.dropsPending or not textures.canUpdateImages()
                {
                    continue
                }

                var raise    = textures.raises[upload.index]
                if baseOnly and upload.urgent and raise.partCount > 1
                {
                    raise.first     = textures.images[raise.image].tailFirst
                    raise.partFirst += raise.partCount - 1
                    raise.partCount = 1
                }

                catch .raiseLevels(textures, raise, writing) as error
                {
                    if not (error is GpuMemoryBudgetError)
                    {
                        fail error
                    }

                    blockedBase = blockedBase or upload.urgent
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

            catch .writeDelivery(geometry, delivery, ref meshUploaded, baseOnly: baseOnly and upload.urgent) as error
            {
                if not (error is GpuMemoryBudgetError)
                {
                    fail error
                }

                // A warm pack can replace the fallback of its cold cook with a different
                // level layout. The trim pass cannot evict this incompatible layout.
                let gpu = ref .primitives[mesh.primitive]
                if delivery.level != MeshStreaming.Whole and gpu.levelCount and gpu.levelCount != mesh.levels.count
                {
                    .releaseLevels(mesh.primitive)
                }

                blockedBase = blockedBase or upload.urgent
                continue
            }
        }

        .frameProfiler.endJob(writing)

        // A refusal of visible base data takes optional detail out of the next plan. Its memory
        // remains charged until the GPU finishes with it, so denied deliveries remain queued.
        .streamTrim = blockedBase
        if meshes
        {
            var kept = 0_u64
            for delivery in meshes.ready where .pendingMeshUpload(delivery)
            {
                meshes.ready[kept] = delivery
                kept += 1
            }

            meshes.ready.resize(kept)
            if meshes.hasClusters
            {
                let clusters = .frameProfiler.beginJob("stream clusters")
                defer .frameProfiler.endJob(clusters)
                catch .pumpMeshClusters(meshes, blockedBase ? 0 : meshes.clusterBudget, ref meshUploaded) as error
                {
                    if not (error is GpuMemoryBudgetError)
                    {
                        fail error
                    }
                }
            }
        }

        if images
        {
            let finishing = .frameProfiler.beginJob("stream finish images")
            .finishImageUploads(images)
            .frameProfiler.endJob(finishing)
        }
    }

    // Advances textures alone when testing the texture stream's budgets.
    mtd pumpImages() fail => try .pumpStreaming(.imageStreaming, null)
}
