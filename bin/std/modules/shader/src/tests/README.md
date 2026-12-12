# Shader test fixtures

Test fixtures live under `fixtures/<extension>/`; file names use lowercase kebab case. Every
fixture was written for this repository and uses its license.

- `comp/fill.comp` is a compute shader with a storage buffer at set 0, binding 0, a 12-byte
  push-constant block and a 64-wide workgroup.
- `frag/resources.frag` declares one resource of each common kind: a combined image sampler, an
  array of four sampled images, a sampler, a uniform block, a storage image, a storage buffer,
  a runtime-sized array of sampled images, and a push-constant block that starts at byte 16.
- `spv/fill.spv` and `spv/resources.spv` are those two shaders compiled for Vulkan 1.3, the input
  of the reflection and remap tests. Regenerate them after changing a source:

  ```sh
  cd bin/std/modules/shader/src/tests/fixtures
  glslangValidator -V --target-env vulkan1.3 -o spv/fill.spv comp/fill.comp
  glslangValidator -V --target-env vulkan1.3 -o spv/resources.spv frag/resources.frag
  ```

`cases/integration/compiler.swg` (tag `integration.shader.compiler`) needs shaderc:
`libshaderc.so.1` (package `libshaderc1`) on Linux, `shaderc_shared.dll` from the Vulkan SDK on
Windows.
