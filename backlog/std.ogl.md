# OpenGL Backlog

This backlog covers the OpenGL binding and context dispatch, `Pixel.Ogl`, which lives in `std/pixel`
under `src/device/ogl/api/` (it began as the `std/ogl` module and was merged into Pixel with its
backend). Renderer behavior belongs in
[std.pixel.md](std.pixel.md), and host integration in [platform.portability.md](platform.portability.md).

### std.ogl.001 — Bind extension dispatch to the current context

- Tags: #bug #refactor #design #concurrency #gpu #api
- Evidence: `tools/std/ogl/generate-extensions.py` generates one module variable and one wrapper
  per extension function (it replaced a compile-time `meta.swg`, whose wrappers a caller in the
  same module could not link). `glInitExtensions` overwrites those variables for the calling
  context and wrappers unwrap the result. A second context can replace the first context's dispatch, and callers cannot ask the
  binding which required commands are unavailable. [glad multi-context example](https://github.com/Dav1dde/glad/tree/glad2/example/c)
- Next: make resolved commands and advertised capabilities belong to an explicit context dispatch
  object, then migrate Pixel's hardware renderer to a checked required-command set.
- Done when: alternating and concurrently current Windows and Linux contexts retain their own
  dispatch, missing optional calls are detectable before invocation, and a missing required
  command reports its name and context capability.
- Related: platform.portability.050, platform.portability.066

### std.ogl.002 — Verify advertised bindings against the Khronos registry

- Tags: #feature #test #conformance #gpu
- Evidence: a command-name comparison against the OpenGL 4.6 registry found declarations for
  655 of 657 core commands. `glMapNamedBuffer` and `glMapNamedBufferRange` are missing. The
  compatibility profile has additional gaps, including packed texture coordinates and bounded
  imaging reads. The comparison did not cover types or callbacks.
  [Khronos OpenGL registry](https://github.com/KhronosGroup/OpenGL-Registry/blob/6af574a14089ccfee87efe230ebcdd8742859813/xml/gl.xml)
- Next: inventory the declared desktop profiles and extension families from a pinned registry
  snapshot, then compare their commands, enums and signatures to the published Swag declarations.
- Done when: a repeatable comparison identifies missing or mismatched bindings by profile and
  extension, and representative pointer-width and callback signatures are checked on both hosts.
- Related: platform.portability.105
