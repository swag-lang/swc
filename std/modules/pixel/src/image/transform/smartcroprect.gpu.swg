#global #[Swag.StrictSafety]

using Core

private struct EntropyHistogramPush
{
    source:       Gpu.Canvas.ConstElements!{u32}
    counts:       Gpu.Canvas.Elements!{u32}
    width:        u32
    length:       u32
    breadth:      u32
    step:         u32
    tail:         u32
    rounds:       u32
    fullRounds:   u32
    across:       u32
    candidates:   u32
}

#[Swag.Shader.Compute(64)]
private func smartCropHistograms(push: EntropyHistogramPush)
{
    let at = Swag.Shader.globalInvocationId()
    if at.y >= push.candidates
    {
        return
    }

    let fullRows = 2 * push.fullRounds
    let full     = at.y < fullRows
    let strip    = full ? push.step : push.tail
    if at.x >= strip * push.breadth
    {
        return
    }

    let row     = full ? at.y : at.y - fullRows
    let rounds  = full ? push.fullRounds : push.rounds
    let trimmed = (row % rounds) * push.step
    let start   = row < rounds ? trimmed : push.length - trimmed - strip
    let line    = start + at.x / push.breadth
    let cross   = at.x % push.breadth
    let index   = push.across != 0 ? cross * push.width + line : line * push.width + cross
    let bin     = entropyColorBin(push.source[index])
    discard Swag.Shader.atomicAdd(ref push.counts[at.y * 256 + bin], 1)
}

private func fullEntropyRounds(plan: EntropyCropPlan)->s32
{
    return plan.tail == plan.step ? plan.rounds : plan.rounds - 1
}

// Rows hold full-thickness strips first, then any final shorter strips, with the
// candidates from the start preceding the candidates from the end in each group.
internal func entropyStripHistogramsOn(sample: *const Image, plan: EntropyCropPlan, device: Gpu.IDevice,
                                       trace: maybe *Gpu.ComputeDispatchTrace = null)->Array!{u32} fail
    where waits
{
    let fullRounds = fullEntropyRounds(plan)
    let candidates = 2 * (fullRounds + (plan.tail == plan.step ? 0 : plan.rounds))
    var words: Array!{u32}
    words.resize(plan.width * plan.height)
    for y in plan.height
    {
        for x in plan.width
        {
            words[y * plan.width + x] = sample.pixelColor(x, y).argb
        }
    }

    let params = EntropyHistogramPush{width: cast(u32, plan.width), length: cast(u32, plan.length),
                                      breadth: cast(u32, plan.breadth), step: cast(u32, plan.step),
                                      tail: cast(u32, plan.tail), rounds: cast(u32, plan.rounds),
                                      fullRounds: cast(u32, fullRounds), across: plan.across ? 1 : 0,
                                      candidates: cast(u32, candidates)}
    let bind = func|params|(source: Gpu.Canvas.ConstElements!{u32}, counts: Gpu.Canvas.Elements!{u32})->EntropyHistogramPush
    {
        var push = params
        push.source = source
        push.counts = counts
        return push
    }
    var compute: Gpu.ComputeContext
    try compute.open(device, trace)
    defer compute.close()
    var counts: Array!{u32}
    counts.resize(candidates * 256)
    try compute.dispatchTransform(Swag.Shader.of!{EntropyHistogramPush, .Compute}(smartCropHistograms), words.toSlice(),
                                  counts.toSlice(), bind, cast(u32, plan.step * plan.breadth), cast(u32, candidates))
    return #move counts
}

internal impl Image
{
    mtd const smartEntropyCropGpu(window: SmartCropWindow, plan: EntropyCropPlan, device: Gpu.IDevice,
                                 trace: maybe *Gpu.ComputeDispatchTrace = null)->Math.Rectangle fail
        where waits
    {
        if plan.rounds == 0
        {
            return window.place(window.center())
        }

        let sample = .resized(plan.width, plan.height, .Bilinear)
        let counts = try entropyStripHistogramsOn(ref sample, plan, device, trace)
        let fullRounds = fullEntropyRounds(plan)
        let rowsView = counts.toSlice()
        let score = func|rowsView, plan, fullRounds|(trimmed, strip: s32, fromEnd: bool)->f32
        {
            let full = strip == plan.step
            let rows = full ? fullRounds : plan.rounds
            let base = full ? 0 : 2 * fullRounds
            let slot = base + (fromEnd ? rows : 0) + trimmed / plan.step
            return entropyHistogramScore(rowsView[slot * 256 until (slot + 1) * 256], strip * plan.breadth)
        }
        let position = entropyCropPosition(plan, score)
        return window.place(window.entropyCenter(plan.across, position))
    }
}

public impl Image
{
    // Returns a cover rectangle and the placement used for its search.
    //
    // Cpu and Auto use the eager implementation. On Gpu, Entropy computes exact strip histograms
    // on the device. Resizing, color conversion, entropy scores, and the greedy tie rules run on
    // the host. Center, None, full-size covers, and zero sampled trim need no device.
    // Attention requires Cpu or Auto when it needs analysis. A supplied GPU device must be a
    // hardware compute device. The optional trace describes only the histogram dispatch.
    mtd const smartCropRect(aspect: f32, mode: SmartCropMode, placement: Swag.ComputePlacement,
                            device: maybe *Gpu.VulkanDevice = null, trace: maybe *Gpu.ComputeDispatchTrace = null)
        ->{rect: Math.Rectangle, placement: Swag.ComputePlacement} fail
        where waits
        where ends trace
    {
        if let report = trace
        {
            deref report = {}
        }
        if not .isValid() or not Math.isFinite(aspect) or aspect <= 0
        {
            fail ImageProcessingError{"Smart crop needs a valid image and a finite positive aspect ratio"}
        }
        if placement != .Gpu or mode == .Center or mode == .None
        {
            return {.smartCropRect(aspect, mode), .Cpu}
        }

        let window = .smartCropWindow(aspect)
        if not window.needsCrop()
        {
            return {window.place(window.center()), .Cpu}
        }
        if mode != .Entropy
        {
            fail ImageProcessingError{"GPU smart crop supports the Entropy mode for content analysis"}
        }

        let plan = planEntropyCrop(.width, .height, window)
        if plan.rounds == 0
        {
            return {window.place(window.center()), .Cpu}
        }

        if let borrowed = device
        {
            if not borrowed.hasHardwareCompute()
            {
                fail ImageProcessingError{"Smart crop needs a hardware compute device"}
            }
            return {try .smartEntropyCropGpu(window, plan, borrowed, trace), .Gpu}
        }
        let owned = try Gpu.VulkanDevice.open({requireHardwareCompute: true})
        defer Gpu.VulkanDevice.close(owned)
        return {try .smartEntropyCropGpu(window, plan, owned, trace), .Gpu}
    }
}
