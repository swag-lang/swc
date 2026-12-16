# SoftGpu and the Prism CPU device

Goal: render Prism scenes on the CPU, bit-identically on Windows and Linux, so Prism can have
real image goldens (backlog std.prism.008). Prism's shaders (about 97 GLSL 4.50 files) are
compiled to SPIR-V by shaderc as today and executed by an interpreter written in Swag.

## Layers

```
Prism.Renderer / View        unchanged, sees only Prism.IDevice
Prism.CpuDevice              src/device/cpu/ in module prism: IDevice on top of SoftGpu
SoftGpu (module softgpu)     no dependency on Prism, only on core
  SoftGpu.Det                reproducible math (sin, exp, pow ... , fma, half conversion)
  SoftGpu.Image              texture storage, formats, samplers, sampling, storage-image access
  SoftGpu.Spirv              SPIR-V parser, decoded IR and interpreter
  SoftGpu.Raster             primitive setup, rasterization, quads, early/late depth, blending
```

`softgpu` imports only `core`. `prism` imports `softgpu`. Nothing in `softgpu` names Prism, Vulkan
or shaderc: the caller hands it SPIR-V words.

## Determinism rules (every layer)

1. Only IEEE 754 binary32 add, subtract, multiply, divide, sqrt, comparisons and conversions
   computed by the Swag compiler's own code. Never call the C runtime or an OS function for
   `sin`, `cos`, `exp`, `log`, `pow`, `atan`, `tanh`... : use `SoftGpu.Det`.
2. No fused multiply-add unless the SPIR-V says `OpExtInst Fma` (then `Det.fma`, exact). Verified: the Release
   preset DOES contract `a * b + c` (also `c - a * b` and `t = a * b; t + c`) and assumes no NaN/Inf; it cannot be
   overridden from `module.swg`. Write every sum of products as `Swag.mulAdd(a, b, c)` (product rounded first, same
   bits in every configuration) and classify NaN/Inf on the bits, never with float compares. Pinned by
   `tests/cases/functional/det.compiler.swg`.
3. Fixed iteration and accumulation order. No threads that change results: parallelism may only
   split work whose results are independent (tiles, workgroups without cross-group atomics),
   and the merged result must equal the sequential one. Start sequential.
4. Denormals are preserved. NaN payloads and signs are not part of the contract; avoid depending on them.
5. Never read uninitialized memory: zero-fill every allocation.
6. Every test that checks pixels also states the expected values as bytes or hashes, never as
   "close to" what a GPU gave.

## Cross-agent contract (names and shapes; the owning agent writes the code)

Signatures are in Swag terms. The owner may add members and helpers but must keep these names,
fields and meanings, because other agents code against them in parallel. If a contract must
change, change this file in the same commit and say so in the commit message.

### SoftGpu.Det (math)

Pure `func`s on `f32` (and `Vector2/3/4`-free: component-wise loops are done by the caller):
`sin cos tan asin acos atan atan2 sinh cosh tanh asinh acosh atanh exp exp2 log log2 pow sqrt
inverseSqrt floor ceil trunc round roundEven fract fma modf frexp ldexp`, `f32 -> half bits` with
round-to-nearest-even (`floatToHalf`) and `halfToFloat`, `packHalf2x16 unpackHalf2x16 packUnorm4x8
unpackUnorm4x8 packSnorm4x8 unpackSnorm4x8 packUnorm2x16 unpackUnorm2x16 packSnorm2x16
unpackSnorm2x16`, `r11g11b10` pack/unpack, `findMsb findLsb`, integer helpers needed by
GLSL.std.450 (`sabs ssign sclamp uclamp smin umin smax umax bitCount bitReverse`).
Accuracy target: within 2 ulp of the correctly rounded result for the shader range, identical
bits on every host. Document the measured maximum error per function.

### SoftGpu.Image

```
enum Format { ... }   // one member per Prism.TextureFormat (see src/device/device.swg), plus
                      // Rgba8Snorm? no: only what Prism needs; compressed BC/ETC2/ASTC are decoded at upload
struct Texture        // owned; created by Texture.create(desc)
{
    format, dimension (Texture2D, Cube, Texture3D, Array2D), width, height, depth,
    layers (array layers; 6 per cube), levels, samples (1,2,4,8) }
mtd Texture.upload(level, layer, bytes: [..] const u8)      // Prism byte layout of the format
mtd Texture.readBytes(level, layer)->[..] const u8
mtd Texture.fetchFloat(x, y, z, level, layer, sample)->Math.Vector4      // decoded, sRGB decoded for *Srgb
mtd Texture.fetchUint(x, y, z, level, layer, sample)->[4] u32
mtd Texture.storeFloat(...), storeUint(...)                // rounding to the format: nearest-even
mtd Texture.generateMip / resolve(samples -> 1)            // average, in fixed order
struct Sampler { addressU, addressV, addressW, magFilter, minFilter, mipFilter, maxAnisotropy,
                 compare (always LessEqual), lodBias, minLod, maxLod, borderColor }
func Sampling.sample(texture: *const Texture, sampler: *const Sampler, request: SampleRequest)->Math.Vector4
struct SampleRequest  // coord (up to 3 floats + layer + cube direction), lod mode
                      // {Implicit(dPdx, dPdy of the coordinates in texel space), ExplicitLod(lod),
                      //  ExplicitGrad(dPdx, dPdy)}, optional depth reference, constant offset
func Sampling.size(texture, level)->[4] u32 ; levels(texture) ; samples(texture) ; queryLod(...)
```
Filtering, mip LOD selection (including anisotropy), cube face selection, wrap modes, sRGB
decode and shadow compare are specified by the Vulkan 1.3 specification; every float operation
must use only rule-1 operations. Use a fixed rounding for the 8-bit fixed-point filter weights
(no GPU emulation of weight precision is required).

### SoftGpu.Spirv

```
struct Module                            // parsed, validated, decoded for fast execution
func Module.parse(words: [..] const u32)->Module fail
struct EntryPoint { name, stage (Vertex, Fragment, Compute), localSize [3]u32, interface variables }
interface IBindings                      // supplied by the device; resolves resources by descriptor slot
{
    mtd buffer(set: u32, binding: u32, index: u32)->[..] u8             // bytes of a storage/uniform buffer range
    mtd texture(set: u32, binding: u32, index: u32)->*Texture           // sampled or storage image
    mtd sampler(set: u32, binding: u32, index: u32)->*Sampler
    mtd pushConstants()->[..] const u8
}
struct ComputeRun / VertexRun / FragmentRun   // see below
mtd Module.runCompute(entry, bindings, groupCounts: [3] u32)                // all groups, fixed order
mtd Module.runVertex(entry, bindings, inputs: attribute values by location, ...)->outputs by location + position + pointsize
mtd Module.runFragmentQuad(entry, bindings, quad: *FragmentQuad)->per-lane outputs by location + depth + discard + sample mask
```
Invocation model: one interpreter state per invocation with its own program counter. Invocations
of a workgroup (compute) or a 2x2 quad (fragment) advance together between synchronization
points: `OpControlBarrier`, `OpMemoryBarrier` are no-ops once all invocations arrived,
`OpDPdx/OpDPdy/OpFwidth` (and the Fine/Coarse forms) and implicit-LOD image operations need the
four lanes of the quad at the same instruction, and `OpKill`/`OpTerminateInvocation` make a lane
a helper that keeps executing. Memory: storage buffers are byte-addressed through
`IBindings.buffer`; Workgroup, Private, Function, Input, Output and PushConstant are interpreter-owned.
Atomics are plain read-modify-write (execution is sequential per workgroup).
Required: everything SPIR-V 1.0 to 1.6 Shader capability set the shaders use, structured control
flow, `OpExtInst GLSL.std.450` through `SoftGpu.Det`, `OpImage*`/`OpSampledImage`, runtime arrays and
descriptor-indexed resource arrays (`NonUniform`), `OpArrayLength`, scalar/vector/matrix/struct/array
composites, `OpPhi`, `OpSwitch`, function calls. Later and only if a shader needs it: ray queries,
mesh/task stages, subgroup operations. Unsupported opcodes fail module parsing with the opcode name,
never at run time.

### SoftGpu.Raster

Implemented in `src/raster/`. The device wraps its textures in `IAttachment` and drives draws with
already vertex-shaded vertices; the SPIR-V interpreter implements `IFragmentRunner`.

```
struct RasterState         // topology, cull, frontFace, clipDepth, depthClamp, viewport, scissor, lineWidth,
                           // samples (1, 2, 4, 8), sampleShading, alphaToCoverage, depth test/write/compare/bias,
                           // stencil front/back, blend[4] (factors, ops, write mask), blendConstants,
                           // varyingCount + flat/noperspective/centroid masks, and what the fragment shader does
                           // (shaderWritesDepth, shaderMayDiscard, earlyFragmentTests)
struct VertexOutput        // position: Vector4, pointSize, varyings[16]: Vector4
interface IAttachment      // width height samples formatClass loadFloat/storeFloat loadUint/storeUint
                           // loadDepth/storeDepth loadStencil/storeStencil
struct Attachments         // colors[4] (maybe IAttachment), colorCount, depth (maybe IAttachment)
struct FragmentQuad        // lanes[4]: active, fragCoord, frontFacing, sampleMaskIn, varyings[16]; x, y, primitiveId, sampleId
struct FragmentResult      // lanes[4]: discarded, writesDepth, depth, sampleMask, colors[4], colorsUint[4]
interface IFragmentRunner { mtd shade(quad: *FragmentQuad, result: *FragmentResult) }
func Raster.draw(state, vertices, attachments, runner) fail
func Raster.drawIndexed(state, vertices, indices: [..] const u32, attachments, runner) fail
func Raster.clearColor / clearColorUint / clearDepth / clearStencil / resolveColor / resolveDepth
```

Rules: top-left fill rule, 8 fractional bits of subpixel precision (window positions snap to 1/256 pixel),
perspective-correct interpolation with `noperspective`, `flat` (provoking vertex: the first of a list
triangle, vertex `i` of strip triangle `i`, vertex `i + 1` of fan triangle `i`) and `centroid` qualifiers,
edge functions in 64-bit integers, clipping against `w`, near, far and a guard band (`+-16384` pixels,
larger primitives are clipped geometrically), quads of 2x2 with helper lanes that carry extrapolated
varyings, Vulkan standard sample positions for 1, 2, 4 and 8 samples. Facing and culling follow the Vulkan
signed-area definition (y down). Early depth and stencil tests run when the shader neither writes depth,
discards nor writes a sample mask (or forces them with `earlyFragmentTests`), late tests otherwise.
The output merger blends in float with a fixed operation order, applies write masks, and leaves the
conversion to the format (round to nearest even, sRGB encoding) to `IAttachment.storeFloat`.

Every float sum of products uses `Swag.mulAdd`: the release preset enables fused multiply-add
(`backend.math.fma`) and a module cannot turn it off, so a plain `a * b + c` would round differently
from devmode. Any other SoftGpu layer must do the same.

### Prism.CpuDevice

`Prism.CpuDevice.open(options)->*CpuDevice fail` implements all of `Prism.IDevice` synchronously:
`submit` executes the lists immediately on the calling thread (or deterministic tasks), tickets
are complete on return, barriers are no-ops, queries return deterministic counters. It reports
`features()` honestly: no `rayQuery`, no `meshShaders`, `storageTextures` yes once supported.
Shaders are compiled with the existing `Vulkan.Shader.Compiler` (shaderc) from the same GLSL and
the same prelude as the Vulkan device; descriptor `set`/`binding` numbers come from the SPIR-V.
A baked SPIR-V cache can be added later so that goldens need no shaderc on the test host.
`Prism.openDevice`-style helper for tests: `Prism.CpuDevice.openTest()`.

## Validation oracle

The Vulkan device on lavapipe (`VK_DRIVER_FILES=/usr/share/vulkan/icd.d/lvp_icd.json`) is only a
development oracle: compare images and buffers of the same scene to find bugs, never as a
golden. Agents may use `glslangValidator`, `spirv-dis` and `spirv-val` (installed on the build host)
to produce small SPIR-V fixtures; commit the `.spv` and its `.glsl` source under the module's
`tests/fixtures/`, and the exact command in the fixture README.

## Milestone

Render one fixture scene of Prism (for example `bin/std/modules/prism/tests/fixtures/glb/*.glb`)
with `Prism.CpuDevice` through the ordinary `Renderer`, twice, and get identical bytes; then
compare against the lavapipe image for sanity; then record it as a golden.
