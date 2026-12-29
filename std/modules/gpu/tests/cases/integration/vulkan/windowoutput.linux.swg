#global if #os == Swag.TargetOs.Linux
#global private

using Core, Core.Math, Linux

func windowXcbSymbol!{T}(library: *void, name: string)->T
{
    let symbol = dlsym(library, name.buffer)
    Swag.require(symbol != null)
    return cast(T, symbol)
}

struct WindowProbe
{
    drawable: Env.XcbDrawable
    image:    xcb_get_image_fn
    reply:    xcb_get_image_reply_fn
    data:     xcb_get_image_data_fn
    length:   xcb_get_image_data_length_fn
}

impl WindowProbe
{
    mtd const matches(x, y: s16, color: u32)->bool
    {
        let connection = unwrap .drawable.connection
        let image      = .image(connection, 2, .drawable.window, x, y, 1, 1, 0xFFFFFFFF)
        let reply      = .reply(connection, image, null)
        if not reply
        {
            return false
        }

        defer free(reply)
        if (reply.depth != 24 and reply.depth != 32) or .length(reply) != 4
        {
            return false
        }

        let bytes = .data(reply)
        let pixel = cast(u32, bytes[2]) << 16 | cast(u32, bytes[1]) << 8 | cast(u32, bytes[0])
        return pixel == color
    }
}

func drawWindowColor(output: *VulkanWindow, probe: WindowProbe, width, height: u32, color: Vector4, rgb: u32)
{
    let deadline = Time.monotonicMilliseconds() + 3000
    var drawn    = false
    var commands: CommandList
    while Time.monotonicMilliseconds() < deadline
    {
        if not drawn
        {
            commands.clear()
            let frame = expect output.beginFrame(ref commands, width, height)
            if frame.color.texture.isValid()
            {
                if frame.width == width and frame.height == height
                {
                    commands.beginTexturePass(frame.color, color)
                    commands.endPass()
                    discard expect output.present(ref commands)
                    drawn = true
                }
                else
                {
                    expect output.cancelFrame()
                }
            }
        }

        if drawn and probe.matches(cast(s16, width - 2), cast(s16, height - 2), rgb)
        {
            return
        }

        Threading.Thread.sleep(Time.Duration.fromMilliseconds(2))
    }

    Swag.require(false, "XCB did not show the submitted window color")
}

#[Swag.TestTag("integration.renderer.vulkan.window")]
#test
{
    let library = dlopen("libxcb.so.1".buffer, RTLD_NOW | RTLD_LOCAL)
    Swag.require(library != null)
    defer discard dlclose(unwrap library)

    var window = expect Env.createWindow({identifier: "vulkan-output-test", title: "Vulkan window test", width: 64, height: 48})
    expect window.show()
    let drawable = expect window.xcbDrawable()
    let probe    = WindowProbe{drawable: drawable, image: windowXcbSymbol!{xcb_get_image_fn}(library, "xcb_get_image"),
                               reply: windowXcbSymbol!{xcb_get_image_reply_fn}(library, "xcb_get_image_reply"),
                               data: windowXcbSymbol!{xcb_get_image_data_fn}(library, "xcb_get_image_data"),
                               length: windowXcbSymbol!{xcb_get_image_data_length_fn}(library, "xcb_get_image_data_length")}

    requireError(try VulkanDevice.adaptersForWindow(Env.XcbDrawable{}), Errors.BadParameterError)
    let discovered = expect VulkanDevice.adaptersForWindow(drawable)
    let gpu = expect VulkanDevice.openForWindow(drawable, {validation: true, shaderFallbacks: false})
    defer VulkanDevice.close(gpu)
    var compatible = false
    for ref adapter in discovered
    {
        Swag.require(adapter.presentationChecked)
        if adapter.id == gpu.adapterId()
        {
            compatible = adapter.presentationRequirement.isEmpty()
        }
    }

    Swag.require(compatible, "discovery must accept the adapter used to open this window")
    let strictOptions = VulkanDeviceOptions{adapterId: gpu.adapterId(), requireHardwareCompute: true, compileShaders: false}
    let strict = expect VulkanDevice.adaptersForWindow(drawable, strictOptions)
    Swag.require(strict.count == discovered.count)
    for ref adapter, index in strict
    {
        let prior = ref discovered[index]
        Swag.require(adapter.id == prior.id and adapter.presentationChecked)
        if Gpu.isHardwareComputeAdapter(adapter.kind)
        {
            Swag.require(adapter.headlessRequirement == prior.headlessRequirement and
                         adapter.presentationRequirement == prior.presentationRequirement)
        }
        else
        {
            Swag.require(adapter.headlessRequirement == "an integrated or discrete GPU" and
                         adapter.presentationRequirement == "an integrated or discrete GPU")
        }
    }

    if not gpu.hasHardwareCompute()
    {
        requireError(try VulkanDevice.openForWindow(drawable, strictOptions), VulkanStartupError,
                     message: "Vulkan found no integrated or discrete GPU")
    }

    Swag.require(Slice.findLinear(gpu.enabledDeviceExtensions(), Gpu.Vulkan.VK_KHR_SWAPCHAIN_EXTENSION_NAME) != Swag.U64.Max)
    var output: VulkanWindow
    expect output.open(gpu, drawable)

    drawWindowColor(ref output, probe, 64, 48, {1, 0, 0, 1}, 0xFF0000)
    drawWindowColor(ref output, probe, 64, 48, {0, 0, 1, 1}, 0x0000FF)
    drawWindowColor(ref output, probe, 64, 48, {0, 1, 0, 1}, 0x00FF00)
    drawWindowColor(ref output, probe, 64, 48, {1, 0, 0, 1}, 0xFF0000)
    expect window.setClientSize(91, 73)
    drawWindowColor(ref output, probe, 91, 73, {0, 0, 1, 1}, 0x0000FF)
    drawWindowColor(ref output, probe, 91, 73, {0, 1, 0, 1}, 0x00FF00)

    output.close()
    expect window.close()
    Swag.require(gpu.stats().validationMessages == 0)
    Swag.require(gpu.stats().stateMismatches == 0)
}
