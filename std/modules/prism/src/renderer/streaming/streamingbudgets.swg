#global #[Swag.StrictSafety]
#global public

using Core

// The bytes of GPU memory the streamed geometry and images of a [[Prism.Renderer]] may hold.
struct StreamingBudgets
{
    public
    {
        mesh:  u64     // Bytes of the streamed geometry ([[Prism.Renderer.setMeshMemoryBudget]]).
        image: u64     // Bytes of the streamed images ([[Prism.Renderer.setImageMemoryBudget]]).
    }
}

impl StreamingBudgets
{
    // Fewest bytes a derived geometry budget gives: the coarsest levels and a few finer ones.
    const MinMesh = 64 * 1024 * 1024_u64

    // Fewest bytes a derived image budget gives: the smallest levels and a few finer ones.
    const MinImage = 128 * 1024 * 1024_u64

    // Derived budgets are multiples of this many bytes.
    const Granule = 16 * 1024 * 1024_u64

    // Shares what remains of the device-local memory the process may use, `memory`, once the
    // memory it holds outside streaming and a reserve are set aside.
    //
    // `streamedBytes` is the part of the usage of `memory` the streamed geometry and images hold:
    // it goes back to the share, so that what streams in does not shrink the budgets that let it
    // in. An eighth of the budget stays free for render targets, transient resources and the
    // margin of the driver. The geometry takes a third of the rest, the images the other two,
    // rounded down to [[Prism.StreamingBudgets.Granule]] when both preferred minimums fit.
    // Below that threshold, the budgets still fit within the available share.
    // With no device memory information, the preferred minimums serve as defaults.
    func fromDevice(memory: DeviceMemory, streamedBytes: u64)->StreamingBudgets
    {
        if not memory.heapCount
        {
            return {MinMesh, MinImage}
        }

        return splitShare(streamingShare(memory, streamedBytes))
    }

    // Gives the geometry a third of `share`, or more when the geometry no plan can drop, `needed`
    // bytes, does not fit there: at most two thirds. Without that room a large scene never loads
    // the cluster roots that replace its heaviest levels, whatever the images leave unused.
    internal func splitShare(share: u64, needed = 0_u64)->StreamingBudgets
    {
        let mesh = Math.max(share / 3, Math.min(needed, share - share / 3))
        if share < MinMesh + MinImage
        {
            return {mesh, share - mesh}
        }

        return {Math.max(MinMesh, mesh - mesh % Granule), Math.max(MinImage, (share - mesh) - (share - mesh) % Granule)}
    }

    // Returns the bytes streaming may hold on a device of memory `memory`, as [[fromDevice]] shares them.
    private func streamingShare(memory: DeviceMemory, streamedBytes: u64)->u64
    {
        let budget     = memory.localBudget()
        let usage      = memory.localUsage()
        let fixed      = usage - Math.min(usage, streamedBytes)
        let afterFixed = budget - Math.min(budget, fixed)
        return afterFixed - Math.min(afterFixed, budget / 8)
    }

    // Returns the budgets [[fromDevice]] gives when either budget is set manually.
    // A non-null `mesh` or `image` gives that budget exactly. An automatic budget
    // uses at most the share left after a manual one, even below its preferred minimum.
    func beside(memory: DeviceMemory, streamedBytes: u64, mesh, image: maybe *const u64)->StreamingBudgets
    {
        let share = memory.heapCount ? streamingShare(memory, streamedBytes) : 0
        return besideShare(share, memory.heapCount != 0, mesh, image)
    }

    private func besideShare(share: u64, known: bool, mesh, image: maybe *const u64, needed = 0_u64)->StreamingBudgets
    {
        func rest(share, taken, usual, preferred: u64)->u64
        {
            let left = share - Math.min(share, taken)
            return Math.min(usual, left < preferred ? left : left - left % Granule)
        }

        var result = known ? splitShare(share, needed) : StreamingBudgets{MinMesh, MinImage}
        if mesh
        {
            result.mesh = deref mesh
        }

        if image
        {
            result.image = deref image
        }

        if known and mesh and not image
        {
            result.image = rest(share, result.mesh, result.image, MinImage)
        }
        else if known and image and not mesh
        {
            result.mesh = rest(share, result.image, result.mesh, MinMesh)
        }

        return result
    }

    // Returns `derived` where it moved enough from `me` to be worth following, `me` elsewhere.
    //
    // A budget changes when the new value differs by a sixteenth or more, so that the small
    // movements of the memory of the device do not make streaming drop and read levels again.
    mtd const follow(derived: StreamingBudgets)->StreamingBudgets
    {
        func settle(current, next: u64)->u64
        {
            let change = current > next ? current - next : next - current
            // Compared through a division: a budget the caller set may be the largest value.
            return not current or change > (current - 1) / 16 ? next : current
        }

        return {settle(.mesh, derived.mesh), settle(.image, derived.image)}
    }
}

// What a [[Prism.Renderer]] holds in GPU memory against its budgets, from
// [[Prism.Renderer.memoryReport]].
struct RendererMemory
{
    public
    {
        device:         DeviceMemory     // The memory of the device when the last frame began.
        meshBudget:     u64              // Bytes the streamed geometry may hold.
        meshResident:   u64              // Bytes of uploaded and streamed scene geometry.
        clusterPayload: u64              // Bytes of packed pages placed in the cluster buffers, including uploads in flight.
        clusterCommitted: u64            // Bytes of cluster buffers, including free ranges, guard words and pending GPU retirement.
        meshEvicted:    u64              // Levels of geometry dropped since the upload because the budget needed their bytes.
        meshBudgetSet:  bool             // Whether [[Prism.Renderer.setMeshMemoryBudget]] chose the geometry budget, rather than the device memory.
        imageBudget:    u64              // Bytes the streamed images may hold.
        imageResident:  u64              // Bytes of uploaded and streamed scene textures.
        imageEvicted:   u64              // Image levels dropped since the upload because the budget needed their bytes.
        imageBudgetSet: bool             // Whether [[Prism.Renderer.setImageMemoryBudget]] chose the image budget, rather than the device memory.
        meshVisible:    u32              // Streamed primitives in the previous camera demand sample.
        meshMissing:    u32              // Of those, primitives without drawable geometry in at least one sampled view.
        meshWaitingCook: u32             // Of the missing ones, primitives waiting for memory to finish cooking.
        meshFailed:     u32              // Of the missing ones, primitives that could not be loaded.
        meshCoarse:     u32              // Of the visible ones, primitives whose finest resident classic level exceeds the camera error. Cluster cuts can supply finer detail.
        pagesWanted:    u32              // Cluster pages the views of the current plan ask for.
        pagesMissing:   u32              // Of those, pages that are not drawable yet.
        pagesReading:   u32              // Of the missing ones, pages being read or copied to the device.
        pagesMissingBytes: u64           // Bytes the missing pages take once resident.
        pagesIdleBytes: u64              // Bytes of resident pages that no view of the current plan asks for.
        imageVisible:   u32              // Streamed images in the latest published demand sample.
        imageMissing:   u32              // Of those, images with no drawable level.
        imageFailed:    u32              // Of those, images that could not be loaded.
        imageCoarse:    u32              // Of the visible ones, drawable images needing finer detail for filtering before the memory budget is applied.
        imageWaitingCook: u32            // Visible textures waiting for memory to finish cooking.
        imageSettled:   u32              // Of the visible ones, images settled under the current budget, including failures.
        streamingShare: u64              // Bytes available to streaming detail after fixed storage and the reserve, at the last device memory sample.
        manualOvercommit: u64            // Bytes by which manual detail allowances exceed that share, or zero when device memory is unknown.
        meshFixed:      u64              // Bytes of resident geometry held whole.
        imageFixed:     u64              // Bytes of uploaded textures and whole streamed image chains.
        budgetBase:     StreamingBudgets // Bytes of whole assets counted within each budget at the last sample, including geometry uploads reserved then.
    }
}

impl Renderer
{
    // Gives the streamed geometry and images budgets derived from the memory of the device again,
    // in place of those set with [[Prism.Renderer.setMeshMemoryBudget]] and
    // [[Prism.Renderer.setImageMemoryBudget]], from now on.
    //
    // This is how a renderer starts. Streaming follows recent device memory samples as the
    // reported budget moves: see [[Prism.StreamingBudgets.fromDevice]].
    mtd useDeviceMemoryBudgets()
    {
        let images = .imageMemoryBudget
        let meshes = .meshMemoryBudget
        .meshBudgetSet  = false
        .imageBudgetSet = false
        .followDeviceMemory(settle: false)
        .imageBudgetPending = .imageBudgetPending or images != .imageMemoryBudget
        .meshBudgetPending  = .meshBudgetPending or meshes != .meshMemoryBudget
    }

    // Returns the most recent device memory sample and the storage of scene geometry and textures.
    mtd memoryReport()->RendererMemory
    {
        let whole = .wholeBudgetStorage()
        var result = RendererMemory{device: .deviceMemory, meshBudget: .meshMemoryBudget, meshResident: .meshResidentBytes(),
                                    clusterPayload: .clusterPages.payloadBytes, clusterCommitted: .clusterPages.totalCommittedBytes(),
                                    meshBudgetSet: .meshBudgetSet, imageBudget: .imageMemoryBudget, imageBudgetSet: .imageBudgetSet,
                                    streamingShare: .deviceStreamingShare, meshFixed: whole.mesh, imageFixed: .uploadedTextureBytes + whole.image,
                                    budgetBase: .deviceBudgetBase}
        if .deviceMemory.heapCount
        {
            let mesh        = .meshBudgetSet ? detailAllowance(.meshMemoryBudget, result.budgetBase.mesh) : 0
            let image       = .imageBudgetSet ? detailAllowance(.imageMemoryBudget, result.budgetBase.image) : 0
            let coveredMesh = Math.min(mesh, result.streamingShare)
            let excessMesh  = mesh - coveredMesh
            let excessImage = image - Math.min(image, result.streamingShare - coveredMesh)
            result.manualOvercommit = excessMesh + Math.min(excessImage, Swag.U64.Max - excessMesh)
        }

        result.imageResident = .uploadedTextureBytes
        if let meshes = .meshStreaming
        {
            result.meshEvicted = meshes.evicted
            result.meshVisible = meshes.visible
            result.meshMissing = meshes.missing
            result.meshWaitingCook = meshes.missingWaiting
            result.meshFailed  = meshes.missingFailed
            result.meshCoarse  = meshes.coarse
            for load in meshes.clusterDemand where load.mesh < meshes.meshes.count
            {
                let dag = ref meshes.meshes[load.mesh].clusters
                if load.cluster >= dag.clusters.count
                {
                    continue
                }

                let page = ref dag.clusters[load.cluster]
                if load.priority <= 0
                {
                    result.pagesIdleBytes += page.resident ? page.poolBytes() : 0
                    continue
                }

                result.pagesWanted += 1
                if not page.resident
                {
                    result.pagesMissing      += 1
                    result.pagesReading      += page.request.isValid() or page.uploadSequence != 0 ? 1 : 0
                    result.pagesMissingBytes += page.poolBytes()
                }
            }
        }

        if let images = .imageStreaming
        {
            result.imageResident += images.residentBytes
            result.imageEvicted  = images.evicted
            let sample = images.planner ? images.planner.stats : images.readStats()
            result.imageVisible = sample.visible
            result.imageMissing = sample.visibleMissing
            result.imageFailed  = sample.visibleFailed
            result.imageCoarse  = sample.visibleCoarse
            result.imageSettled = sample.visibleSettled
            result.imageWaitingCook = sample.waitingCook
        }

        return result
    }
}

// Declarations of a budget cover their whole streamed assets first.
private func detailAllowance(budget, whole: u64)->u64 => budget - Math.min(budget, whole)

internal impl Renderer
{
    // Reads the memory of the device and moves the budgets that no setter chose toward what it
    // gives them: by a sixteenth or more with `settle`, as a frame does, or exactly to it, as a
    // renderer that starts or goes back to the device does.
    mtd followDeviceMemory(settle = true)
    {
        .applyDeviceMemory(.device.memoryStatus(), settle)
    }

    // Whole geometry and whole streamed images count in their own budgets.
    // Eager textures already come out of the device usage outside those budgets.
    private mtd const wholeBudgetStorage()->StreamingBudgets
    {
        let meshes = .meshStreaming ? .meshStreaming.wholeBytes : 0
        let images = .imageStreaming ? .imageStreaming.wholeResidentBytes : 0
        return {.eagerMeshBytes + meshes, images}
    }

    mtd applyDeviceMemory(memory: DeviceMemory, settle: bool)
    {
        let previous = .deviceBudgetBase
        var base     = .wholeBudgetStorage()
        if let meshes = .meshStreaming
        {
            base.mesh += meshes.reservedWholeBytes + meshes.transfer.wholeBytes() + meshes.baseTransfer.wholeBytes()
        }

        let known  = memory.heapCount != 0
        let images = .imageStreaming ? .imageStreaming.residentBytes : 0
        let detail = .meshCommittedBytes() - base.mesh + (images - base.image)
        .deviceMemory         = memory
        .deviceStreamingShare = known ? StreamingBudgets.streamingShare(memory, detail) : 0
        .deviceBudgetBase     = base
        if .meshBudgetSet and .imageBudgetSet
        {
            return
        }

        let mesh  = detailAllowance(.meshMemoryBudget, base.mesh)
        let image = detailAllowance(.imageMemoryBudget, base.image)
        let derived = StreamingBudgets.besideShare(.deviceStreamingShare, known,
                                                   .meshBudgetSet ? ref mesh : null,
                                                   .imageBudgetSet ? ref image : null,
                                                   .meshStreaming ? .meshStreaming.neededBytes : 0)
        let current  = StreamingBudgets{detailAllowance(.meshMemoryBudget, previous.mesh),
                                        detailAllowance(.imageMemoryBudget, previous.image)}
        let followed = settle ? current.follow(derived) : derived
        if not .meshBudgetSet
        {
            .meshMemoryBudget = base.mesh + Math.min(followed.mesh, derived.mesh)
        }

        if not .imageBudgetSet
        {
            .imageMemoryBudget = base.image + Math.min(followed.image, derived.image)
        }
    }
}
