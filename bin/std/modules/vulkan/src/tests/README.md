# Vulkan test fixtures

Test fixtures live under `fixtures/<extension>/`; file names use lowercase kebab case. Every
fixture was written for this repository and uses its license.

- `comp/fill.comp` writes `index * scale + bias` into a storage buffer. It uses a 12-byte
  push-constant block and a 64-wide workgroup.
- `frag/resources.frag` declares sampler and image resources, uniform and storage buffers, a
  runtime-sized array of sampled images, and a push-constant block at byte 16.
- `spv/fill.spv` and `spv/resources.spv` are Vulkan 1.3 binaries used by the compute, shader
  reflection and remap tests. Regenerate them after changing the corresponding source:

  ```sh
  cd bin/std/modules/vulkan/src/tests/fixtures
  glslangValidator -V --target-env vulkan1.3 -o spv/fill.spv comp/fill.comp
  glslangValidator -V --target-env vulkan1.3 -o spv/resources.spv frag/resources.frag
  ```

`cases/functional/layout.swg` is generated with the bindings by `tools/std/vulkan/generate-bindings.py`: it
checks the size, alignment and field offsets of every structure against the C rules.

The integration cases carry the tag `integration.renderer.vulkan` and run only when selected:

```sh
python3 tools/tool.py linux-tests std --compiler <swc> --build-cfg release --module vulkan \
    --test-tag integration.renderer.vulkan --output-dir <new directory>
```

They need a Vulkan 1.3 loader and driver, the Khronos validation layer
(`vulkan-validationlayers`), whose errors fail the test, and shaderc (`libshaderc1`) for the
triangle compiled at run time. `tools/linux-tests.py` selects the Mesa CPU driver, lavapipe,
through `VK_DRIVER_FILES` when the caller sets neither `VK_DRIVER_FILES` nor
`VK_ICD_FILENAMES`.

The `integration.shader.compiler` cases in `cases/integration/shader.compiler.swg` need
shaderc and can run without a Vulkan driver or validation layer.
