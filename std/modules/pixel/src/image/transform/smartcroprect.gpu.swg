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

private const AttentionRowsPerGroup = 4
private groupshared var AttentionHorizontal: [AttentionCells] f32

private struct AttentionBlurPush
{
    source: Gpu.Canvas.ConstElements!{f32}
    scores: Gpu.Canvas.Elements!{f32}
    radius: s32
}

// Both separable passes fit in one workgroup with a shared 32 × 32 intermediate.
#[Swag.Shader.Compute(AttentionSide, AttentionRowsPerGroup), Swag.Shader.StrictFloat32]
private func smartCropAttentionBlur(push: AttentionBlurPush)
{
    let at = Swag.Shader.localInvocationId()
    let x = cast(s32, at.x)
    let row = cast(s32, at.y)
    for var y = row; y < AttentionSide; y += AttentionRowsPerGroup
    {
        let index = y * AttentionSide + x
        var value: f32
        for offset in Math.max(-push.radius, -x) to Math.min(push.radius, AttentionSide - 1 - x)
        {
            value += push.source[cast(u32, index + offset)] * push.source[AttentionCells + cast(u32, Math.abs(offset))]
        }
        AttentionHorizontal[index] = value
    }

    Swag.Shader.workgroupBarrier()

    for var y = row; y < AttentionSide; y += AttentionRowsPerGroup
    {
        let index = y * AttentionSide + x
        var value: f32
        for offset in Math.max(-push.radius, -y) to Math.min(push.radius, AttentionSide - 1 - y)
        {
            value += AttentionHorizontal[index + offset * AttentionSide] * push.source[AttentionCells + cast(u32, Math.abs(offset))]
        }
        push.scores[cast(u32, index)] = value
    }
}

internal func checkAttentionFloat(caps: Gpu.DeviceFeatures) fail
{
    if not (caps.float32Rte and caps.float32DenormPreserve and caps.float32SignedZeroInfNanPreserve)
    {
        fail ImageProcessingError{"GPU attention crop requires strict float32 controls"}
    }
}

// The caller checks the device's float controls before preparing the saliency map.
internal func attentionBlurGpu(input: *const AttentionBlurInput, device: Gpu.IDevice,
                               trace: maybe *Gpu.ComputeDispatchTrace = null)->[AttentionCells] f32 fail
    where waits
{
    let radius = input.radius
    let bind = func|radius|(source: Gpu.Canvas.ConstElements!{f32}, scores: Gpu.Canvas.Elements!{f32})->AttentionBlurPush
    {
        return {source, scores, radius}
    }
    var compute: Gpu.ComputeContext
    try compute.open(device, trace)
    defer compute.close()
    var scores: #returntype
    try compute.dispatchTransform(Swag.Shader.of!{AttentionBlurPush, .Compute}(smartCropAttentionBlur),
                                  input.values, scores, bind, AttentionSide, AttentionRowsPerGroup)
    return scores
}

internal impl Image
{
    mtd const smartAttentionCropGpu(window: SmartCropWindow, device: Gpu.IDevice,
                                   trace: maybe *Gpu.ComputeDispatchTrace = null)->Math.Rectangle fail
        where waits
    {
        try checkAttentionFloat(device.features())
        let input = .attentionBlurInput(window.width / window.sourceWidth, window.height / window.sourceHeight)
        let scores = try attentionBlurGpu(ref input, device, trace)
        return window.place(.attentionCropPeak(scores))
    }
}

private impl Image
{
    mtd const searchSmartCropGpu(window: SmartCropWindow, mode: SmartCropMode, plan: EntropyCropPlan, device: Gpu.IDevice,
                                 trace: maybe *Gpu.ComputeDispatchTrace)->Math.Rectangle fail
        where waits
    {
        if mode == .Attention
        {
            return try .smartAttentionCropGpu(window, device, trace)
        }
        return try .smartEntropyCropGpu(window, plan, device, trace)
    }
}

public impl Image
{
    // Returns a cover rectangle and the placement used for its search.
    //
    // Cpu and Auto use the eager implementation. On Gpu, Entropy computes exact strip histograms
    // on the device. Resizing, color conversion, entropy scores, and the greedy tie rules run on
    // the host. Center, None, full-size covers, and zero sampled trim need no device.
    // On Gpu, Attention runs the blur on a device with strict float32 controls. Its saliency map,
    // Gaussian weights and peak selection run on the host. A supplied device must be a hardware
    // compute device. The optional trace describes the histogram or blur dispatch.
    mtd const smartCropRect(aspect: f32, mode: SmartCropMode, placement: Swag.ComputePlacement,
                            device: maybe *Gpu.VulkanDevice = null, trace: maybe *Gpu.ComputeDispatchTrace = null)
        ->struct { rect: Math.Rectangle, placement: Swag.ComputePlacement } fail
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
        var plan: EntropyCropPlan
        if mode == .Entropy
        {
            plan = planEntropyCrop(.width, .height, window)
            if plan.rounds == 0
            {
                return {window.place(window.center()), .Cpu}
            }
        }

        if let borrowed = device
        {
            if not borrowed.hasHardwareCompute()
            {
                fail ImageProcessingError{"Smart crop needs a hardware compute device"}
            }
            return {try .searchSmartCropGpu(window, mode, plan, borrowed, trace), .Gpu}
        }
        let owned = try Gpu.VulkanDevice.open({requireHardwareCompute: true})
        defer Gpu.VulkanDevice.close(owned)
        return {try .searchSmartCropGpu(window, mode, plan, owned, trace), .Gpu}
    }
}
