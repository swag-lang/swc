#global private

using Core, Gpu.Vulkan

var g_ViewDeviceResolver: maybe DeviceResolver
var g_ViewCounter:        maybe PFN_vkGetSemaphoreCounterValue
var g_ViewWait:           maybe PFN_vkWaitSemaphores
var g_ViewPollResult:     VkResult = .VK_SUCCESS
var g_ViewCompleted:      u64

#[Swag.CallingConvention(.C)]
func readViewCounter(device: VkDevice, semaphore: VkSemaphore, value: maybe *u64)->VkResult
{
    if g_ViewPollResult == .VK_TIMEOUT
    {
        deref unwrap value = g_ViewCompleted
        return .VK_SUCCESS
    }

    if g_ViewPollResult == .VK_ERROR_DEVICE_LOST
    {
        return .VK_ERROR_DEVICE_LOST
    }

    return (unwrap g_ViewCounter)(device, semaphore, value)
}

#[Swag.CallingConvention(.C)]
func pollViewSemaphore(device: VkDevice, info: maybe *const VkSemaphoreWaitInfo, timeout: u64)->VkResult
{
    if timeout == 0 and g_ViewPollResult != .VK_SUCCESS
    {
        return g_ViewPollResult
    }

    return (unwrap g_ViewWait)(device, info, timeout)
}

#[Swag.CallingConvention(.C)]
func resolveViewDevice(device: VkDevice, name: [*] const u8)->maybe *const void
{
    let address = (unwrap g_ViewDeviceResolver)(device, name)
    switch cast(string, cast(const cstring, name))
    {
    case "vkGetSemaphoreCounterValue":
        g_ViewCounter = cast(PFN_vkGetSemaphoreCounterValue, unwrap address)
        return cast(*const void, ref readViewCounter)
    case "vkWaitSemaphores":
        g_ViewWait = cast(PFN_vkWaitSemaphores, unwrap address)
        return cast(*const void, ref pollViewSemaphore)
    }

    return address
}

#[Swag.CallingConvention(.C)]
func resolveViewInstance(instance: VkInstance, name: [*] const u8)->maybe *const void
{
    let address = (expect Loader.process()).resolveInstance(instance, name)
    if cast(string, cast(const cstring, name)) == "vkGetDeviceProcAddr"
    {
        g_ViewDeviceResolver = cast(DeviceResolver, unwrap address)
        return cast(*const void, ref resolveViewDevice)
    }

    return address
}

struct LossPollingProxy
{
    using base: DeviceProxy
    polling:    Gpu.ISubmissionTicketPolling
}

impl IDevice for LossPollingProxy {}

impl Gpu.ISubmissionTicketPolling for LossPollingProxy
{
    mtd impl pollSubmissionTicket(ticket: SubmitTicket)->bool fail => try .polling.pollSubmissionTicket(ticket)
}

func startLossCapture(view: *View)
{
    discard expect view.snapshot.start(ref view.hud, 0)
    Threading.waitUntil("device loss capture armed", func|view|()->bool => view.profileStatus().phase == .Recording)
}

func checkLossCapture(view: *View, first, last: u64)
{
    discard view.snapshot.stop()
    view.snapshot.wait()
    let profile  = view.profileStatus()
    Swag.require(profile.phase == .Complete, profile.error)
    let timeline = expect File.readAllText(profile.timeline)
    let metadata = expect File.readAllText(Path.combine(profile.directory, "capture.json"))
    let count    = Format.toString("\"device_lost_requests\":%}", last - first + 1)
    let range    = Format.toString("{\"frame_request\":%,\"last_frame_request\":%}", first, last)
    Swag.require(Utf8.contains(timeline, "\"cat\":\"request_device_lost\"") and Utf8.contains(timeline, range.toString()))
    Swag.require(Utf8.contains(metadata, count.toString()))
}

// A borrowed view and its readback report loss on the host's graphics timeline. A replacement
// device rejects their old submission.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let loader = expect Loader.fromResolver(ref resolveViewInstance)
    let device = expect openObservedVulkanDevice({validation: true, cacheDirectory: testShaderDirectory()}, null, loader: ref loader)
    defer closeTestDevice(device)
    let view = expect View.openBorrowed(device)
    defer View.close(view)
    defer g_ViewPollResult = .VK_SUCCESS
    Swag.require(view.deviceLossReportPath().isEmpty())

    let gpu:       IDevice = device
    var proxy              = LossPollingProxy{base: {device: gpu}, polling: expect cast(Gpu.ISubmissionTicketPolling, gpu)}
    var basic              = DeviceProxy{device: gpu}
    let forwarded: IDevice = ref proxy
    let fallback:  IDevice = ref basic
    Swag.require(forwarded is Gpu.ISubmissionTicketPolling and not (fallback is Gpu.ISubmissionTicketPolling))
    let target = expect gpu.createTarget({width: 4, height: 4})
    defer gpu.destroyTarget(target)
    let readback = expect gpu.createBuffer({size: 4 * 4 * 4, usage: .CopyDest, memory: .Readback}, [])
    defer gpu.destroyBuffer(readback)
    var commands: Gpu.CommandList
    commands.beginPass(target, {})
    commands.endPass()
    expect gpu.wait(expect submitList(gpu, ref commands))
    commands.clear()
    let lists: [1] *const Gpu.CommandList = [ref commands]
    g_ViewPollResult = .VK_TIMEOUT
    g_ViewCompleted  = device.graphicsCompleted()
    let completed = expect gpu.submit({lists: lists})
    let pending = expect gpu.copyTargetToBuffer(target, readback, 0)
    Swag.require(completed.value > device.graphicsCompleted())
    g_ViewCompleted = completed.value
    Swag.require(not (expect view.drawBorrowedRequest()))
    Swag.require(device.graphicsCompleted() == completed.value and pending.value > completed.value)
    let report     = ViewSubmission{status: .Submitted, tickets: [pending, {}, {}], serial: 1}
    let readyFrame = ViewSubmission{status: .Submitted, tickets: [completed, {}, {}], serial: 1}
    for backend in [gpu, forwarded, fallback]
    {
        Swag.require(expect readyFrame.pollReady(backend))
        Swag.require(not (expect report.pollReady(backend)))
    }

    // A previous frame can still be displayed while the next frame and a pick are queued.
    view.serial      = 1
    view.frameSerial = 1
    startLossCapture(view)
    discard view.request({}, 4, 4, {})
    let frame = view.request({}, 4, 4, {})
    let pick  = view.requestPick(2, 2, 1)
    var result: ViewPick
    Swag.require(not view.takePick(pick, ref result) and not view.status().deviceLost)

    g_ViewPollResult = .VK_ERROR_DEVICE_LOST
    let beforeLoss = Time.monotonicTicks()
    var error: Swag.Error
    discard catch view.drawBorrowedRequest() into error
    if error.value() is ResultError as native
    {
        Swag.require(native.result == .VK_ERROR_DEVICE_LOST)
    }
    else
    {
        Swag.require(false, "the borrowed view did not report device loss while polling")
    }

    let status  = view.status()
    let archive = view.deviceLossReportPath()
    Swag.require(not archive.isEmpty() and archive == device.deviceLossReportPath())
    Swag.check(status.completedFrame == frame and status.deviceLost and not status.failure.isEmpty())
    Swag.check(not status.deviceLossFrame and status.deviceLossObservedAt >= beforeLoss and
               status.deviceLossObservedAt <= Time.monotonicTicks())
    Swag.check(not status.completedTiming.requestedAt and not status.completedTiming.publishedAt)
    Swag.check(view.takePick(pick, ref result) and not result.available and result.frameRequest == 1)
    let laterFrame = view.request({}, 4, 4, {})
    checkLossCapture(view, frame, laterFrame)
    let laterPick  = view.requestPick(2, 2, 1)
    let retiredStatus = view.status()
    Swag.check(retiredStatus.completedFrame == laterFrame and retiredStatus.deviceLost and not view.hasRequest())
    Swag.check(not retiredStatus.deviceLossFrame and retiredStatus.deviceLossObservedAt == status.deviceLossObservedAt)
    Swag.check(view.takePick(laterPick, ref result) and not result.available and result.frameRequest == 1)

    // A later poll can see a pending driver response, even after another observer saw the loss.
    g_ViewPollResult = .VK_TIMEOUT
    for backend in [gpu, forwarded]
    {
        var pollError: Swag.Error
        discard catch report.pollReady(backend) into pollError
        let cause = pollError.value()
        Swag.require(cause and Gpu.isDeviceLoss(cause), "polling hid the terminal device loss")
    }

    Swag.require(not (expect report.pollReady(fallback)))
    for backend in [gpu, forwarded, fallback]
    {
        Swag.require(expect readyFrame.pollReady(backend))
        expect readyFrame.waitForUses(backend)
        var waitError: Swag.Error
        catch report.waitForUses(backend) into waitError
        let cause = waitError.value()
        Swag.require(cause and Gpu.isDeviceLoss(cause), "waiting hid the terminal device loss")
    }

    let replacement = openTestDevice()
    defer closeTestDevice(replacement)
    let next: IDevice = replacement
    Swag.check(replacement.deviceLossReportPath().isEmpty() and view.deviceLossReportPath() == archive)
    requireError(try report.pollReady(next), Errors.BadParameterError)
    requireError(try report.waitForUses(next), Errors.BadParameterError)
    expect next.wait(expect next.submit({lists: lists}))
}

var g_ViewSubmit:      maybe PFN_vkQueueSubmit2
var g_ViewSubmitCount: u32

#[Swag.CallingConvention(.C)]
func failSecondViewSubmit(queue: VkQueue, count: u32, infos: maybe [*] const VkSubmitInfo2, fence: VkFence)->VkResult
{
    g_ViewSubmitCount += 1
    if g_ViewSubmitCount == 2
    {
        return .VK_ERROR_DEVICE_LOST
    }

    return (unwrap g_ViewSubmit)(queue, count, infos, fence)
}

// A loss after an accepted submission retires the rendering request in the same owner step.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let view = expect View.openBorrowed(device)
    defer View.close(view)
    view.setProfiling(false)
    view.setRenderSettings(cpuRenderSettings())

    var scene = screenCube()
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    view.setScene(#move scene)
    let first = view.request(camera, 32, 24, {})
    Swag.require(expect view.drawBorrowedRequest(), view.frameFailure())
    expect gpu.wait(device.graphicsTicket())
    Swag.require(not (expect view.drawBorrowedRequest()))
    let displayed = view.takeBorrowedFrame()
    Swag.require(displayed.serial == first and displayed.lease.isValid())
    defer Swag.require(view.releaseBorrowedFrame(displayed.lease))
    view.setPresentedFrame(first)

    startLossCapture(view)
    let before = device.graphicsTicket()
    let posted = Time.monotonicTicks()
    let failed = view.request(camera, 32, 24, {})
    var error: Swag.Error
    scope
    {
        g_ViewSubmitCount = 0
        let submit = Gpu.Diagnostics.exchangeQueueSubmitEntry(device, ref failSecondViewSubmit)
        g_ViewSubmit = submit
        defer discard Gpu.Diagnostics.exchangeQueueSubmitEntry(device, submit)
        discard catch view.drawBorrowedRequest() into error
    }

    Swag.require(g_ViewSubmitCount == 2 and device.graphicsTicket().value > before.value)
    let cause = error.value()
    Swag.require(cause and Gpu.isDeviceLoss(cause), "the owner step hid the loss from the failing submission")
    let terminal = view.status()
    Swag.require(terminal.requestedFrame == failed and terminal.completedFrame == failed and terminal.deviceLost)
    Swag.require(terminal.failure.contains("vkQueueSubmit2") and terminal.failure.contains("VK_ERROR_DEVICE_LOST"))
    let archive     = view.deviceLossReportPath()
    let report      = expect File.readAllText(archive)
    let correlation = Format.toString("frame request %", failed)
    let last = device.graphicsTicket().value
    let accepted = Format.toString("\nqueue 0 value % lists ", last)
    let failedAttempt = Format.toString("\nqueue 0 value % failed attempt VkResult.VK_ERROR_DEVICE_LOST lists ", last + 1)
    let queueState = Format.toString("queue 0 family % submitted % last known complete ", device.queueFamily(.Graphics), last)
    Swag.require(Utf8.contains(report, accepted.toString()) and Utf8.contains(report, queueState.toString()),
                 "the report did not preserve the last accepted ticket")
    let attempt = Utf8.indexOf(report, failedAttempt.toString())
    Swag.require(attempt != Swag.U64.Max, "the driver failure looked like an accepted ticket")
    let end = Utf8.indexOf(report, "\n", attempt + 1)
    Swag.require(end != Swag.U64.Max and Utf8.contains(report[attempt + 1 until end], correlation.toString()),
                 "the failed attempt did not identify its view request")
    Swag.require(terminal.completedTiming.requestedAt >= posted and
                 terminal.completedTiming.publishedAt >= terminal.completedTiming.requestedAt)
    Swag.require(terminal.deviceLossFrame == failed and terminal.deviceLossObservedAt >= terminal.completedTiming.publishedAt)
    Swag.require(not view.takeBorrowedFrame().lease.isValid())

    let retired = view.request(camera, 32, 24, {})
    let latest  = view.status()
    Swag.require(latest.completedFrame == retired and not view.hasRequest())
    Swag.require(latest.failure == terminal.failure and not latest.completedTiming.publishedAt)
    Swag.require(latest.deviceLossFrame == failed and latest.deviceLossObservedAt == terminal.deviceLossObservedAt)
    Swag.require(view.deviceLossReportPath() == archive)
    checkLossCapture(view, retired, retired)
}

struct OwnedDeviceLossOverlay {}

impl IRenderOverlay for OwnedDeviceLossOverlay
{
    mtd impl declare(_: IDevice, _: *const OverlayContext, _: *OverlayGraph) fail
    {
        try Gpu.Vulkan.check(.VK_ERROR_DEVICE_LOST, "injected loss while declaring an owned frame")
    }

    mtd impl release(_: IDevice) {}
}

// Both overlapped rendering and synchronous picking retire an owned view on device loss.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    for picking in [false, true]
    {
        var overlay: OwnedDeviceLossOverlay
        let overlays: [1] IRenderOverlay = [ref overlay]
        let view = expect View.open(shaderFallbacks: false)
        defer View.close(view)
        view.setProfiling(false)
        view.setRenderSettings(cpuRenderSettings())
        view.setOverlays(overlays)

        let failed = view.request({}, 24, 16, {}, picking)
        Threading.waitUntil("the owned frame publishes its submission failure", func|view, failed|()->bool
                            => view.status().completedFrame == failed)
        let status = view.status()
        Swag.require(status.deviceLost and status.failure.contains("injected loss while declaring an owned frame"))
        Swag.require(status.completedTiming.requestedAt and status.completedTiming.publishedAt >= status.completedTiming.requestedAt)
        Swag.require(status.deviceLossFrame == failed and status.deviceLossObservedAt >= status.completedTiming.publishedAt)

        let later = view.request({}, 24, 16, {})
        let retired = view.status()
        Swag.require(retired.completedFrame == later and not retired.completedTiming.publishedAt and not view.hasRequest(),
                     "the owned view accepted another frame after its render job reported device loss")
        Swag.require(retired.failure == status.failure and view.takeFrame().pixels.isEmpty())
        Swag.require(retired.deviceLossFrame == failed and retired.deviceLossObservedAt == status.deviceLossObservedAt)
    }
}
