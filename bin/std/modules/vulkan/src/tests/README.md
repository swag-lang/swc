# Vulkan test fixtures

Test fixtures live under `fixtures/<extension>/`; file names use lowercase kebab case. Every
fixture was written for this repository and uses its license.

- `comp/fill.comp` is the compute shader of `cases/integration/compute.swg`: it writes
  `index * scale + bias` into a storage buffer, with the count, scale and bias as push constants.
- `spv/<key>.spv` is that shader precompiled for Vulkan 1.3 by the offline path of the shader
  toolchain, named by its precompiled key. Regenerate it after changing the source:

  ```sh
  python3 tools/shaders.py compile --output bin/std/modules/vulkan/src/tests/fixtures/spv \
      bin/std/modules/vulkan/src/tests/fixtures/comp/fill.comp
  ```

`cases/functional/layout.swg` is generated with the bindings by `tools/vulkan-bindings.py`: it
checks the size, alignment and field offsets of every structure against the C rules.

The integration cases carry the tag `integration.renderer.vulkan` and run only when selected:

```sh
python3 tools/linux-tests.py std --compiler <swc> --build-cfg release --module vulkan \
    --test-tag integration.renderer.vulkan --output-dir <new directory>
```

They need a Vulkan 1.3 loader and driver, the Khronos validation layer
(`vulkan-validationlayers`), whose errors fail the test, and shaderc (`libshaderc1`) for the
triangle compiled at run time. `tools/linux-tests.py` selects the Mesa CPU driver, lavapipe,
through `VK_DRIVER_FILES` when the caller sets neither `VK_DRIVER_FILES` nor
`VK_ICD_FILENAMES`.
