# Standard library

The standard workspace lives under `bin/std` beside the compiler. Its modules
are built from the same revision as `swc`, and their generated API pages link
back to the maintained declarations and comments in
[`bin/std/modules`](https://github.com/swag-lang/swc/tree/master/bin/std/modules).

Import a standard module from `module.swg` or a script setup section:

```swag
#import("core", location: "swag@std")
```

`swag@std` is the standard library beside the compiler that runs the build.
`SWAG_PATH` answers instead for a compiler installed without one, and points to
that library's `bin` directory.

## Application libraries

| Module | Namespace | Purpose |
|---|---|---|
| [std.core](std.core.html) | `Core` | Collections, strings, files, paths, serialization, math, time, concurrency, diagnostics, input, and host services |
| [std.assets](std.assets.html) | `Assets` | Resource streaming by priority in batched I/O, cooked packs read by byte range, and asset cooking by content into shared tiers |
| [std.pixel](std.pixel.html) | `Pixel` | Images, codecs, transforms, vector drawing, text layout, brushes, paths, and OpenGL rendering |
| [std.gui](std.gui.html) | `Gui`, `Pdf` | Native desktop applications, surfaces, controls, layouts, events, themes, dialogs, document engines, and actions |
| [std.audio](std.audio.html) | `Audio` | WAV loading, decoding, streaming, voices, buses, codecs, and process-wide playback |
| [std.video](std.video.html) | `Video` | Streamed video reading and writing, frame by frame, with YUV4MPEG2 and Motion JPEG AVI codecs |
| [std.truetype](std.truetype.html) | `TrueType` | TrueType parsing, metrics, outlines, rasterization, kerning, and distance fields |
| [std.screen](std.screen.html) | `Screen` | Live desktop pixel capture of an area, independent of GUI event handling |
| [std.net](std.net.html) | `Net` | Blocking TCP and UDP, DNS resolution, bounded HTTP requests and servers, WebSockets, and URL helpers |

These modules expose Swag-owned abstractions and task-oriented guides in
addition to symbol reference entries. Follow their ownership and lifetime
rules: containers and images own storage, while slices, string views, glyph
slots, and several drawing inputs borrow it.

## Native bindings

| Module | Namespace | Upstream surface |
|---|---|---|
| [std.ogl](std.ogl.html) | `Ogl` | OpenGL declarations and Windows context integration |
| [std.win32](std.win32.html) | `Win32`, `Win32.Gdi32`, `Win32.Gdiplus`, `Win32.XInput` | Windows SDK, GDI, GDI+, and XInput declarations |
| [std.linux](std.linux.html) | `Linux` | Raw GNU/Linux x86-64 bindings and EGL declarations used by the host backends |

Binding pages are searchable declaration indices, not replacements for the
upstream Microsoft or Khronos specifications. The Windows APIs share one page,
with their upstream-specific namespaces intact. Names, flags, structures, and
native functions retain their upstream contracts.

## Platform and build model

The standard workspace targets x86-64 on Windows and Linux. Portable modules keep
operating-system code in narrow host leaves, so the same source builds on both. High-level modules pull
their dependencies transitively: for example, `gui` imports `pixel`, and
`pixel` imports `core`, `ogl`, and `truetype`. Import the module your code uses
directly; do not depend on a transitive import remaining part of another
module's implementation.

Standard modules build as shared libraries unless their setup selects an export
binding. Workspace output and exported APIs are grouped by backend kind, build
configuration, and architecture under `bin/std/.output`.
