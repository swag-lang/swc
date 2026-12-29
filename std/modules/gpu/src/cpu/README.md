# Prism.CpuDevice

A software implementation of `Prism.IDevice` on top of SoftGpu. It runs without a GPU and gives
the same bytes on every host, with any number of threads, so Prism can have image goldens.

## Use

    let device = try CpuDevice.open()      // or CpuDevice.openTest() in tests
    defer CpuDevice.close(device)
    let gpu: IDevice = device

`CpuDeviceOptions` selects the shader cache directories shared with the Vulkan device (same cook
keys), and whether shaders missing from every tier are compiled. With `checkShaders`, `submit` fails
with a `ShaderFaultError` when a shader did something undefined, and shaders run several times slower.
Tests that verify shaders turn it on; a golden draws with it off.

## Behaviour

- Submissions run synchronously on one queue; tickets are complete on return; barriers are no-ops.
- Ticket polling and waiting validate that the device issued the ticket.
- Handles carry a generation, so a stale handle fails.
- Timestamps are a deterministic counter (1000 ns per write); pipeline statistics read zero.
- `asyncCompute`, `transferQueue` are false; those entry points fail. So is `meshShaders`, unless
  `CpuDeviceOptions.meshShaders` turns mesh pipelines on: the option is off by default because the
  renderer takes another path when the device reports them.
- `rayQuery` is false unless `CpuDeviceOptions.rayQuery` asks for it. The renderer then traces with
  acceleration structures, in other shaders than those the other goldens draw. A build runs with its
  command list and walks its geometry on the calling thread; an update refits the last build.
- Conventions follow the Vulkan device: clip depth -1..1, row zero of a target is clip y = -1,
  front-face swap, sample counts 1 or 4, split passes.

## Files

These files name SoftGpu types: `textures.swg` (Image.Texture and Sampler), `shaders.swg`
(Spirv.Module and the traits of the fragment stage), `bindings.swg` (Spirv.IBindings),
`acceleration.swg` (Ray.BottomLevel and TopLevel, built with the hierarchy builder of the traced
scene), `execute.swg` (Raster, the attachments over textures, the fragment runner) and `mesh.swg` (the
mesh pipelines and their draws).
`texel.swg` is the float/texel codec (nearest-even rounding, table-driven sRGB, no `pow`).
`idevice.swg` is the `IDevice` implementation, `device.swg` the options, the records and the slot tables.

## Tests

`tests/cases/functional/cpudevice.*.swg` draw and dispatch, and render the cube fixture through the
renderer; `tests/cases/golden/cpurender.swg` holds the first golden (`tests/goldens/cpu/cube.png`),
and `tests/cases/golden/cpu.raytracing.swg` those of the traced passes with ray queries.
Set `PRISM_CPU_TEST_CACHE` to a writable directory to keep cooked shaders between runs.
