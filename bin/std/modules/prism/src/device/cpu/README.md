# Prism.CpuDevice

A software implementation of `Prism.IDevice` on top of SoftGpu. It runs without a GPU, in one
thread, and gives the same bytes on every host, so Prism can have image goldens.

## Use

    let device = try CpuDevice.open()      // or CpuDevice.openTest() in tests
    defer CpuDevice.close(device)
    let gpu: IDevice = device

`CpuDeviceOptions` selects the shader cache directories shared with the Vulkan device (same cook
keys), and whether shaders missing from every tier are compiled with shaderc.

## Behaviour

- Submissions run synchronously on one queue; tickets are complete on return; barriers are no-ops.
- Handles carry a generation, so a stale handle fails.
- Timestamps are a deterministic counter (1000 ns per write); pipeline statistics read zero.
- `rayQuery`, `meshShaders`, `asyncCompute`, `transferQueue` are false; those entry points fail.
- Conventions follow the Vulkan device: clip depth -1..1, row zero of a target is clip y = -1,
  front-face swap, sample counts 1 or 4, split passes.

## Files and integration

Only four files name SoftGpu types: `textures.swg`, `shaders.swg`, `bindings.swg`, `execute.swg`.
`bin/std/modules/softgpu/src/tempstubs/device.swg` holds temporary stand-ins (`TEMP stub`) for
Image, Spirv and Raster; delete it when the real modules land and fix those four files.
`texel.swg` is the float/texel codec (nearest-even rounding, table-driven sRGB, no `pow`).
`idevice.swg` is the `IDevice` implementation, `device.swg` the records and slot tables.
