# Shader test fixtures

Test fixtures live under `fixtures/<extension>/`; file names use lowercase kebab case. Every
fixture was written for this repository and uses its license.

- `comp/fill.comp` is a compute shader with a storage buffer at set 0, binding 0, a 12-byte
  push-constant block and a 64-wide workgroup.
- `frag/resources.frag` declares one resource of each common kind: a combined image sampler, an
  array of four sampled images, a sampler, a uniform block, a storage image, a storage buffer,
  a runtime-sized array of sampled images, and a push-constant block that starts at byte 16.
- `spv/<key>.spv` are those two shaders precompiled for Vulkan 1.3, named by their precompiled
  key. Regenerate them after changing a source, then update the keys in `helpers/helpers.swg`:

  ```sh
  python3 tools/shaders.py compile --output bin/std/modules/shader/src/tests/fixtures/spv \
      bin/std/modules/shader/src/tests/fixtures/comp/fill.comp \
      bin/std/modules/shader/src/tests/fixtures/frag/resources.frag
  ```

`cases/integration/compiler.swg` (tag `integration.shader.compiler`) needs shaderc:
`libshaderc.so.1` (package `libshaderc1`) on Linux, `shaderc_shared.dll` from the Vulkan SDK on
Windows.
