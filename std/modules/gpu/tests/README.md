# GPU tests

Run `python3 tools/tool.py std test gpu -bc release` for the device and software GPU tests.
The cases tagged `integration.renderer.vulkan` also exercise a live Vulkan device and the
Khronos validation layer. Mesa lavapipe can run those cases on Linux.

## SoftGpu fixtures

The GLSL and SPIR-V fixtures of the software GPU are under `fixtures/spirv/`, documented in
`fixtures/spirv/README.md`. The compressed-block textures under `fixtures/dds/`, `fixtures/ktx/` and
`fixtures/astc/` are described in `fixtures/compressedblocks.md`.
