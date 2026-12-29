#global #[Swag.StrictSafety]
#global public

using Core

// A missing virtual base-color page seen by one view.
struct VirtualBaseColorDemand
{
    public
    {
        material: u32                       // Index of the uploaded scene material.
        page:     Cook.VirtualTexture.Coord // Requested page at the shader's mip level.
        samples:  u64                       // Samples that requested the page in the captured frames.
        offscreen: bool                     // True for requests from shadows and indirect shading.
    }
}

// Bounded, completed page feedback from a logical view.
struct VirtualBaseColorFeedback
{
    public
    {
        requests:          Array!{VirtualBaseColorDemand} // Distinct requests within each partition.
        cameraOverflow:    u64                           // Camera writes that could not enter their partition.
        offscreenOverflow: u64                           // Offscreen writes that could not enter their partition.
    }
}

internal struct VirtualTexturePageRange
{
    first, count, material: u32
}

internal func virtualTextureDemandView(view: *const RenderView, frame: *const CameraFrame)->StreamingDemandView
    => {view.camera, frame.outputProjection, frame.width, frame.height, frame.explicitCamera, view.view.generation}

impl Renderer
{
    // Takes completed feedback for a view without waiting for the GPU.
    //
    // Pass the zero handle for the renderer's default view. Feedback comes from the
    // opaque forward shading, visibility resolve and masked shadows on devices with fragment
    // stores, and from traced reflections in compute. Each view retains up to three outstanding
    // captures. Requests from an earlier view or mount generation are discarded. Submit any pages selected by
    // the caller through [[Prism.Renderer.requestVirtualBaseColorPage]], or leave feedback
    // available for [[Prism.Renderer.streamVirtualBaseColorPages]] to schedule worker reads.
    // Call this on the renderer's thread between draws.
    mtd takeVirtualBaseColorFeedback(view: RenderViewHandle = {})->VirtualBaseColorFeedback fail
    {
        let state = view.isValid() ? .stateOf(view) : ref .viewState
        if not state
        {
            return {}
        }

        var feedback: Streaming.VirtualTextureFeedbackBatch
        try state.virtualTextureFeedback.poll(.device, .virtualTextureEpoch, ref feedback)
        var result: #returntype
        result.cameraOverflow    = feedback.dropped[0]
        result.offscreenOverflow = feedback.dropped[1]

        var found: HashTable!{u64, u64}
        for entry in feedback.pages
        {
            let identity = (cast(u64, entry.partition) << 32) | entry.page
            if let prior = found.tryFind(identity)
            {
                result.requests[prior.value].samples += entry.hits
                continue
            }

            let range = .virtualTextureRange(entry.page)
            if let binding = .virtualTextureMounts.tryFind(range.material) where range.count
            {
                let coord = binding.value.atlas.feedbackCoord(entry.page - range.first)
                discard found.add(identity, result.requests.count)
                result.requests.add({range.material, coord, entry.hits, entry.partition != 0})
            }
        }

        return result
    }

    private mtd const virtualTextureRange(page: u32)->VirtualTexturePageRange
    {
        var low = 0_u64
        var high = .virtualTextureRanges.count
        while low < high
        {
            let mid = low + (high - low) / 2
            let range = .virtualTextureRanges[mid]
            if page < range.first
            {
                high = mid
            }
            else if page - range.first < range.count
            {
                return range
            }
            else
            {
                low = mid + 1
            }
        }

        return {}
    }
}
