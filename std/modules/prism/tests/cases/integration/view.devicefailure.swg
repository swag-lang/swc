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

// A borrowed view reports a lost device while polling its host's graphics timeline.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let loader = expect Loader.fromResolver(ref resolveViewInstance)
    let device = expect openObservedVulkanDevice({validation: true, cacheDirectory: testShaderDirectory()}, null, loader: ref loader)
    defer closeTestDevice(device)
    let view = expect View.openBorrowed(device)
    defer View.close(view)
    defer g_ViewPollResult = .VK_SUCCESS

    let gpu: IDevice = device
    var commands: Gpu.CommandList
    let lists: [1] *const Gpu.CommandList = [ref commands]
    g_ViewPollResult = .VK_TIMEOUT
    g_ViewCompleted  = device.graphicsCompleted()
    let completed = expect gpu.submit({lists: lists})
    let pending = expect gpu.submit({lists: lists})
    Swag.require(completed.value > device.graphicsCompleted())
    g_ViewCompleted = completed.value
    Swag.require(not (expect view.drawBorrowedRequest()))
    Swag.require(device.graphicsCompleted() == completed.value and pending.value > completed.value)
    let report = ViewSubmission{status: .Submitted, tickets: [pending, {}, {}], serial: 1}
    Swag.require(not (expect report.pollReady(gpu)))

    g_ViewPollResult = .VK_ERROR_DEVICE_LOST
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

    var pollError: Swag.Error
    discard catch report.pollReady(gpu) into pollError
    if pollError.value() is ResultError as native
    {
        Swag.require(native.result == .VK_ERROR_DEVICE_LOST)
    }
    else
    {
        Swag.require(false, "the submission report did not report device loss while polling")
    }
}
