# Bundled Shaderc

The two ZIP files contain static x86-64 archives with the Scope symbol adapter and
Shaderc, glslang and SPIRV-Tools. `archives.json` records the SHA-256 of each extracted
archive. The repository launcher verifies and extracts the matching archive into the
workspace output cache before linking Scope. No Vulkan SDK is required to build or
run the shader compiler.

The archives were built from [Shaderc](https://github.com/google/shaderc) commit
`159cccb8c9cd6df56050da7c9c8b205c51c878ed` with the dependency revisions in its
`DEPS` file. Windows uses MSVC 14.50, Release and `/MT`. Linux uses GCC 14, Release
and position-independent code. The adapter source is
`tools/apps/swagscope/shaderc-adapter.cpp`.

To rebuild the archives, check out that revision and run `python utils/git-sync-deps`
in the Shaderc checkout. Configure CMake with `CMAKE_BUILD_TYPE=Release`,
`SHADERC_SKIP_TESTS=ON`, `SHADERC_SKIP_EXAMPLES=ON`, `SHADERC_SKIP_EXECUTABLES=ON`,
`SHADERC_SKIP_INSTALL=ON` and `SHADERC_ENABLE_SHARED_CRT=OFF`. For this revision,
replace the `GLSLANG_ENABLE_INSTALL` assignment in `third_party/CMakeLists.txt`
with `set(GLSLANG_ENABLE_INSTALL OFF)` to avoid generating install exports.
On Windows, build `shaderc_combined`, compile the adapter against
`libshaderc/include` with `/O2 /MT /std:c++17`, then combine the adapter
object and the library using `lib.exe`.

On Linux, use `CMAKE_POSITION_INDEPENDENT_CODE=ON` and `SHADERC_ENABLE_HLSL=OFF`.
Scope supplies GLSL to Shaderc. Add `-ffunction-sections -fdata-sections` to
the C and C++ flags so the prelink can discard code and data unreachable from
the adapter. Use `-fcf-protection=full -fstack-protector-strong`,
`-fstack-clash-protection` and `-D_FORTIFY_SOURCE=3` for the library and adapter.
Build `shaderc_combined` and compile the adapter
against `libshaderc/include` with `-O2 -fPIC -std=c++17` and the section and
hardening flags above. Use GNU binutils to prelink the archive, with paths to
the built objects and the linker script in this checkout.

```sh
ld -r --gc-sections --force-group-allocation --undefined=scope_shaderc_symbol \
  -T tools/apps/swagscope/shaderc-linux.ld -o scope-shaderc.o \
  shaderc-adapter.o libshaderc_combined.a
ar rcs scope_shaderc.a scope-shaderc.o
```

Update the matching ZIP file and manifest hash together.

The accompanying license texts cover the bundled projects. Include them in
redistributions of Scope.
