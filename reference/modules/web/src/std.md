# Standard library

The standard workspace lives under `std` beside the compiler. Its modules
are built from the same revision as `swc`, and their generated API pages link
back to the maintained declarations and comments in
[`std/modules`](https://github.com/swag-lang/swc/tree/master/std/modules).

Import a standard module from `module.swg` or a script setup section:

```swag
#import("core", location: "swag@std")
```

`swag@std` is the standard library beside the compiler that runs the build.
`SWAG_PATH` answers instead for a compiler installed without one, and points to
that library's directory.

## Application libraries

| Module | Namespace | Purpose |
|---|---|---|
| [std.core](std.core.html) | `Core` | Collections, strings, files, paths, serialization, math, time, concurrency, diagnostics, input, and host services |
| [std.pixel](std.pixel.html) | `Pixel` | Images, codecs, transforms, vector drawing, text layout, brushes, paths, and OpenGL rendering |
| [std.gui](std.gui.html) | `Gui`, `Pdf` | Native desktop applications, surfaces, controls, layouts, events, themes, dialogs, document engines, and actions |
| [std.audio](std.audio.html) | `Audio` | WAV loading, decoding, streaming, voices, buses, codecs, and process-wide playback |
| [std.video](std.video.html) | `Video` | Streamed video reading and writing, frame by frame: MP4, Matroska, AVI and other containers, with decoders such as H.264, HEVC, AV1 and VP9 |
| [std.truetype](std.truetype.html) | `TrueType` | TrueType parsing, metrics, outlines, rasterization, kerning, and distance fields |
| [std.screen](std.screen.html) | `Screen` | Live desktop pixel capture of an area, independent of GUI event handling |
| [std.net](std.net.html) | `Net` | Blocking TCP and UDP, DNS resolution, bounded HTTP requests and servers, WebSockets, and URL helpers |
| [std.prism](std.prism.html) | `Prism` | Real-time 3D rendering: scene model, importers, renderer, and a Vulkan device layer |
| [std.compiler](std.compiler.html) | `Compiler` | The Swag language as a library: tokens, syntax tree, diagnostics, and the compiler behind `swc` |

These modules expose Swag-owned abstractions and task-oriented guides in
addition to symbol reference entries. Follow their ownership and lifetime
rules: containers and images own storage, while slices, string views, glyph
slots, and several drawing inputs borrow it.

## Native bindings

| Module | Namespace | Upstream surface |
|---|---|---|
| [std.win32](std.win32.html) | `Win32`, `Win32.Gdi32`, `Win32.Gdiplus`, `Win32.XInput` | Windows SDK, GDI, GDI+, and XInput declarations |
| [std.linux](std.linux.html) | `Linux` | Raw GNU/Linux x86-64 bindings and EGL declarations used by the host backends |

The OpenGL and Vulkan bindings are not modules of their own: they ship with the code that
uses them, as `Pixel.Ogl` in `std.pixel` and `Prism.Vulkan` in `std.prism`.

Binding pages are searchable declaration indices, not replacements for the
upstream Microsoft or Khronos specifications. The Windows APIs share one page,
with their upstream-specific namespaces intact. Names, flags, structures, and
native functions retain their upstream contracts.

## Platform and build model

The standard workspace targets x86-64 on Windows and Linux. Portable modules keep
operating-system code in narrow host leaves, so the same source builds on both. High-level modules pull
their dependencies transitively: for example, `gui` imports `pixel`, and
`pixel` imports `core` and `truetype`, and carries its OpenGL bindings. Import the module your code uses
directly; do not depend on a transitive import remaining part of another
module's implementation.

A program that imports a module compiles it from its sources into its own file, so there is
no library to install beside it. A build of the standard workspace writes under `std/.output`.
