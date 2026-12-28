# Present a window

Open a device with [[Gpu.VulkanDevice.openForWindow]] for the first native window. A
[[Gpu.VulkanWindow]] borrows that device and its native window. Open one output for each window
and close it before either dependency. Use the same thread for the output and its window.

Each [[Gpu.VulkanWindow.beginFrame]] appends the first transition to a command list and returns
the color texture, extent and format in [[Gpu.WindowFrame]]. An empty frame means the output
cannot draw immediately. Append a pass for the returned texture, then call
[[Gpu.VulkanWindow.present]] to submit the list. Call [[Gpu.VulkanWindow.cancelFrame]] when the
acquired frame will be abandoned. The frame texture is borrowed until present or cancel.

On Linux, the output requires an XCB drawable and uses a Vulkan swapchain. On Windows, the
texture is a shared D3D11 composition buffer on the same adapter. DirectComposition presents it
with the native frame, shadow and optional premultiplied transparency. This path requires
Windows 11 build 22000, a WDDM 2.0 driver, and Vulkan support for importing the texture and fence.

## Startup errors

[[Gpu.VulkanStartupError]] identifies an unavailable loader or driver, a missing device, a Vulkan
version older than 1.3, or a required feature the adapter lacks. Window applications can report
this error at their startup entry point. An application can still open [[Gpu.CpuDevice]] explicitly.
