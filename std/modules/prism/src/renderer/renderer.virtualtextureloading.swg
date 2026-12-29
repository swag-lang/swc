#global public

using Core

// Work issued by one service of virtual base-color feedback.
struct VirtualBaseColorStreaming
{
    public
    {
        requested:   u32 // Page requests issued from the selected view.
        published:   u32 // New page mappings published across all views.
        failed:      u32 // Page requests that failed and will use a coarser mip.
        outstanding: u32 // Live page requests still waiting for bytes or an atlas layer.
    }
}

internal struct VirtualTexturePageLoad
{
    request:   Streaming.Request
    demand:    VirtualBaseColorDemand
    priority:  f32
    view:      RenderViewHandle
    viewEpoch: u64
    id:        u32
}

private const VirtualTextureReadLimit = 32_u32
private const VirtualTextureOffscreenReadLimit = 2_u32
private const VirtualTextureUploadLimit = 4_u32

impl Renderer
{
    // Services the missing virtual base-color pages of a view between draws.
    //
    // Pass the zero handle for the default view. This consumes the same completed feedback as
    // [[Prism.Renderer.takeVirtualBaseColorFeedback]]. Reads run on a worker and camera demand
    // takes priority over offscreen demand. One renderer holds at most 32 outstanding requests,
    // including two offscreen requests. A call publishes up to four pages, across all views,
    // only when the atlas can be overwritten safely. Busy GPU or loader work is deferred.
    //
    // Call on the renderer's thread between draws in a native executable. Repeated
    // calls advance already issued reads even when there is no new feedback. A view reset,
    // camera discontinuity or pack change retires obsolete requests. Unreadable pages keep
    // their coarse fallback until the pack is mounted again.
    mtd streamVirtualBaseColorPages(view: RenderViewHandle = {})->VirtualBaseColorStreaming fail
    {
        if .virtualTextureMounts.isEmpty() or not .device.features().fragmentStores or Swag.jit()
        {
            return {}
        }

        let state = view.isValid() ? .stateOf(view) : ref .viewState
        if not state
        {
            return {}
        }

        if not .virtualTextureLoader
        {
            let loader = Memory.new!{Streaming.Loader}()
            deref loader = Streaming.Loader.create({maxReadsInFlight: 4, maxDecodesInFlight: 2,
                                                    stagingBudget: 8 * 1024 * 1024, submitOnWorker: true}, "Prism VT Read")
            .virtualTextureLoader = loader
        }

        var result: VirtualBaseColorStreaming
        let loader: *Streaming.Loader = .virtualTextureLoader
        let renderer = me
        let epoch = state.virtualTextureFeedback.epoch
        discard try loader.tryBatch(func|renderer, loader, view, epoch, ref result|() fail
        {
            var delivered: Array!{Streaming.Request}
            loader.pump(ref delivered)
            try renderer.publishVirtualTextureLoads(loader, ref result)
            var feedback = try renderer.takeVirtualBaseColorFeedback(view)
            try renderer.requestVirtualTextureLoads(loader, view, epoch, feedback.requests.toSlice(), ref result)
        })
        result.outstanding = cast(u32, .virtualTextureLoads.count)
        return result
    }
}

internal impl Renderer
{
    mtd stopVirtualTextureLoads()
    {
        if let loader = .virtualTextureLoader
        {
            Memory.delete(loader)
            .virtualTextureLoader = null
        }

        .virtualTextureLoads.clear()
    }

    mtd publishVirtualTextureLoads(loader: *Streaming.Loader, result: *VirtualBaseColorStreaming) fail
    {
        .virtualTextureLoads.sort(ref compareVirtualTextureLoads)
        var materials: Array!{u32}
        var index = 0_u64
        while index < .virtualTextureLoads.count
        {
            let load = .virtualTextureLoads[index]
            let view = load.view.isValid() ? .stateOf(load.view) : ref .viewState
            if view and view.virtualTextureFeedback.epoch == load.viewEpoch
            {
                let request = load.demand
                let mount = (unwrap .virtualTextureMounts.tryFind(request.material)).value
                switch loader.state(load.request)
                {
                case .Failed:
                    .markVirtualTextureReadFailed(mount, load.id)
                    result.failed += 1

                case .Ready:
                    if not mount.atlas.isResident(request.page)
                    {
                        var published = 0_u32
                        for material in materials where material == request.material
                        {
                            published += 1
                        }

                        .noteVirtualTextureUsers(ref mount.atlas)
                        if result.published == VirtualTextureUploadLimit or published == mount.atlas.fineLayers() or
                           not try .publishVirtualTexturePage(mount, request, loader.data(load.request))
                        {
                            index += 1
                            continue
                        }

                        materials.add(request.material)
                        result.published += 1
                    }

                default:
                    index += 1
                    continue
                }
            }

            loader.release(load.request)
            .virtualTextureLoads.removeAtOrdered(index)
        }
    }

    mtd requestVirtualTextureLoads(loader: *Streaming.Loader, view: RenderViewHandle, epoch: u64,
                                  demands: [..] VirtualBaseColorDemand, result: *VirtualBaseColorStreaming) fail
    {
        Slice.sort(demands, ref compareVirtualTextureDemands)
        var offscreen = 0_u32
        for load in .virtualTextureLoads where load.demand.offscreen
        {
            offscreen += 1
        }

        for demand in demands
        {
            if .virtualTextureLoads.count == VirtualTextureReadLimit
            {
                break
            }

            let mount = (unwrap .virtualTextureMounts.tryFind(demand.material)).value
            if not mount.atlas.fineLayers() or mount.atlas.isResident(demand.page)
            {
                continue
            }

            let id = mount.atlas.feedbackId(demand.page)
            if mount.failed.count and mount.failed[id - mount.first]
            {
                continue
            }

            let priority = virtualTexturePriority(demand)
            let existing = .findVirtualTextureLoad(id, view)
            if existing < .virtualTextureLoads.count
            {
                let load = ref .virtualTextureLoads[existing]
                if priority > load.priority
                {
                    offscreen -= load.demand.offscreen and not demand.offscreen ? 1 : 0
                    load.demand = demand
                    load.priority = priority
                    loader.setPriority(load.request, priority)
                }

                continue
            }

            if demand.offscreen and offscreen >= VirtualTextureOffscreenReadLimit
            {
                continue
            }

            let name = Cook.VirtualTexture.resourceName(demand.page)
            let bytes = try mount.atlas.resourceSize(name.toString(), demand.page)
            if not bytes
            {
                .markVirtualTextureReadFailed(mount, id)
                result.failed += 1
                continue
            }

            let request = loader.request({source: ref mount.source, resource: name.toString(), size: bytes,
                                          priority, key: id, profileStage: "Read virtual texture page", profileType: .Texture})
            .virtualTextureLoads.add({request, demand, priority, view, epoch, id})
            offscreen += demand.offscreen ? 1 : 0
            result.requested += 1
        }
    }

    private mtd const findVirtualTextureLoad(id: u32, view: RenderViewHandle)->u64
    {
        for load, index in .virtualTextureLoads where load.id == id and load.view.slot == view.slot and load.view.generation == view.generation
        {
            return index
        }

        return .virtualTextureLoads.count
    }

    private mtd publishVirtualTexturePage(mount: *VirtualTextureMount, demand: VirtualBaseColorDemand, bytes: [..] const u8)->bool fail
    {
        let before = mount.atlas.revision()
        defer
        {
            if mount.atlas.revision() != before
            {
                .markVirtualBaseColorChanged(demand.material)
            }
        }

        return try mount.atlas.publishPage(demand.page, bytes)
    }

    private mtd markVirtualTextureReadFailed(mount: *VirtualTextureMount, id: u32)
    {
        if not mount.failed.count
        {
            mount.failed.resize(mount.atlas.feedbackPageCount())
        }

        mount.failed[id - mount.first] = true
    }
}

private func virtualTexturePriority(demand: VirtualBaseColorDemand)->f32
    => (demand.offscreen ? 0 : 64) + Math.log2(cast(f32, Math.max(demand.samples, 1)))

private func compareVirtualTextureDemands(left, right: VirtualBaseColorDemand)->s32
{
    if left.offscreen != right.offscreen
    {
        return left.offscreen ? 1 : -1
    }

    if left.samples != right.samples
    {
        return right.samples <=> left.samples
    }

    return right.page.mip <=> left.page.mip
}

private func compareVirtualTextureLoads(left, right: VirtualTexturePageLoad)->s32
{
    let priority = compareVirtualTextureDemands(left.demand, right.demand)
    return priority ? priority : left.id <=> right.id
}
