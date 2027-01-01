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

// One part of the outstanding reads is for the demand outside the camera.
private const VirtualTextureOffscreenShare = 16_u32

// Pages that a service publishes before the copy rate of the device is known.
private const MinVirtualTextureUploads = 4_u32

impl Renderer
{
    // Services the missing virtual base-color pages of a view between draws.
    //
    // Pass the zero handle for the default view. This consumes the same completed feedback as
    // [[Prism.Renderer.takeVirtualBaseColorFeedback]]. Reads run on a worker and camera demand
    // takes priority over offscreen demand, which holds a sixteenth of the outstanding requests. Their
    // number follows the processors of the machine, and is 32 at least. A call publishes the pages that the
    // device copies in its part of a frame, four at least across all views, only when the atlas can be overwritten safely. Vulkan queues copies behind the atlas's
    // earlier users. Devices without queue ordering defer writes while readers are in flight.
    //
    // Call on the renderer's thread between draws in a native executable. For automatic service at
    // admission, enable [[Prism.RenderSettings.virtualTextureStreaming]] in the view. Repeated
    // calls advance already issued reads even when there is no new feedback. A view reset,
    // camera discontinuity or pack change retires obsolete requests. Unreadable pages keep
    // their coarse fallback until the pack is mounted again.
    mtd streamVirtualBaseColorPages(view: RenderViewHandle = {})->VirtualBaseColorStreaming fail
    {
        if not .canStreamVirtualBaseColor() or (view.isValid() and not .stateOf(view))
        {
            return {}
        }

        return try .serviceVirtualTextureViews([view])
    }
}

internal impl Renderer
{
    mtd const canStreamVirtualBaseColor()->bool
    {
        if .virtualTextureMounts.isEmpty() or Swag.jit()
        {
            return false
        }

        let features = .device.features()
        return features.fragmentStores or features.compute
    }

    mtd admitVirtualBaseColorPages(views: [..] const RenderView, frames: [..] const CameraFrame) fail
    {
        if not .canStreamVirtualBaseColor()
        {
            return
        }

        var active: Array!{RenderViewHandle}
        for ref view, index in views where view.settings.virtualTextureStreaming
        {
            let state = view.view.isValid() ? .stateOf(view.view) : ref .viewState
            if state
            {
                state.virtualTextureFeedback.observe(virtualTextureDemandView(view, ref frames[index]))
                active.add(view.view)
            }
        }

        if not active.isEmpty()
        {
            discard try .serviceVirtualTextureViews(active.toSlice())
        }
    }

    // Shares one publication allowance across every view in this admission.
    private mtd serviceVirtualTextureViews(views: [..] const RenderViewHandle)->VirtualBaseColorStreaming fail
    {
        if not .virtualTextureLoader
        {
            let loader = Memory.new!{Streaming.Loader}()
            deref loader = Streaming.Loader.create({maxReadsInFlight: StreamingScheduler.readsInFlight(), maxDecodesInFlight: Hardware.processorShare(2, 4),
                                                    submitOnWorker: true}, "Prism VT Read")
            .virtualTextureLoader = loader
        }

        var result: VirtualBaseColorStreaming
        let loader: *Streaming.Loader = .virtualTextureLoader
        let renderer = me
        let viewLimit = Math.max(.virtualTextureReadLimit() / views.count, 1)
        discard try loader.tryBatch(func|renderer, loader, views, viewLimit, ref result|() fail
        {
            var delivered: Array!{Streaming.Request}
            loader.pump(ref delivered)
            try renderer.publishVirtualTextureLoads(loader, ref result)
            for view in views
            {
                let state = view.isValid() ? renderer.stateOf(view) : ref renderer.viewState
                if state
                {
                    var feedback = try renderer.takeVirtualBaseColorFeedback(view)
                    try renderer.requestVirtualTextureLoads(loader, view, state.virtualTextureFeedback.epoch,
                                                           feedback.requests.toSlice(), ref result, viewLimit)
                }
            }
        })
        result.outstanding = cast(u32, .virtualTextureLoads.count)
        return result
    }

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
        var written: Array!{*VirtualTextureMount}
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
                        for prior in written where mount.atlas.sharesFinePages(ref prior.atlas)
                        {
                            published += 1
                        }

                        .noteVirtualTextureUsers(ref mount.atlas)
                        let data    = loader.data(load.request)
                        let uploads = Math.max(.streamCopyBytes / Math.max(data.count, 1), MinVirtualTextureUploads)
                        if result.published >= uploads or published == mount.atlas.fineLayers() or
                           not try .publishVirtualTexturePage(mount, request, data)
                        {
                            index += 1
                            continue
                        }

                        written.add(mount)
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
                                  demands: [..] VirtualBaseColorDemand, result: *VirtualBaseColorStreaming,
                                  viewLimit = Swag.U64.Max) fail
    {
        Slice.sort(demands, ref compareVirtualTextureDemands)
        let limit     = .virtualTextureReadLimit()
        var offscreen = 0_u32
        var viewLoads = 0_u64
        for load in .virtualTextureLoads
        {
            offscreen += load.demand.offscreen ? 1 : 0
            viewLoads += sameVirtualTextureView(load.view, view) ? 1 : 0
        }

        for demand in demands
        {
            if .virtualTextureLoads.count >= limit or viewLoads >= viewLimit
            {
                break
            }

            let mount = (unwrap .virtualTextureMounts.tryFind(demand.material)).value
            if not mount.atlas.fineLayers() or mount.atlas.isResident(demand.page)
            {
                continue
            }

            let id = mount.first + mount.atlas.feedbackOffset(demand.page)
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

            if demand.offscreen and offscreen >= Math.max(limit / VirtualTextureOffscreenShare, 1)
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
            viewLoads += 1
        }
    }

    private mtd const virtualTextureReadLimit()->u32 => .virtualTextureReads ? .virtualTextureReads : StreamingScheduler.readsInFlight()

    private mtd const findVirtualTextureLoad(id: u32, view: RenderViewHandle)->u64
    {
        for load, index in .virtualTextureLoads where load.id == id and sameVirtualTextureView(load.view, view)
        {
            return index
        }

        return .virtualTextureLoads.count
    }

    private mtd publishVirtualTexturePage(mount: *VirtualTextureMount, demand: VirtualBaseColorDemand, bytes: [..] const u8)->bool fail
    {
        let before = mount.atlas.revision()
        var eviction: Streaming.VirtualTextureEviction
        defer
        {
            .markVirtualTexturePageUpdate(mount, before, eviction)
        }
        return try mount.atlas.publishPage(demand.page, bytes, ref eviction)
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

private func sameVirtualTextureView(left, right: RenderViewHandle)->bool
    => left.slot == right.slot and left.generation == right.generation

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
