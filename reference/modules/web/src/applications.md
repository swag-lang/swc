# Built with Swag

A language earns trust by what has been built with it. Swag's standard library and
its desktop applications are written in Swag, and the compiler you build builds
all of them. When something is slow, broken or awkward, the people who feel it are the
same people who fix the compiler.

The applications are products, not samples. They share one GUI toolkit, one renderer,
one design language and one test discipline, and each is a native executable.

## Swag Scope

A fast, universal file viewer. Open a file and read it: no editor chrome, no
installer for each format, and no network needed to read a document.

Scope registers 29 file viewers: HTML, source code, Markdown, plain text, notebooks, subtitles,
images, video, PDF, sound, fonts, MIDI, traces, 3D models, tables, EPUB, comic books, DOCX, XLSX,
PPTX, ODT, ODS, ODP, ODG, RTF, archives, shortcuts, hexadecimal and structured binary data. Every decoder is implemented
in Swag, so there is no separately installed codec, renderer or helper binary. Opening
and scrolling stay bounded in memory, and unsupported content is reported where it
occurs rather than dropped.

Open a folder instead and Scope explores it, with thumbnails, filters, archive
navigation and optional online lookups for film posters and album covers.

## Swag Capture

The universal capture, as Scope is the universal viewer. One gesture aims at a screen,
a window, an area, or an area anchored to a window. One key chooses what to keep, and
one editor annotates the result. Pictures, short animations and screen video work today, and a video can
record the microphone and the system sound on Windows. Sound alone and scrolled pages are next.

A capture is a timeline, and a picture is a timeline of zero length. Recordings of
several hours are a design requirement: recorded media is appended to a file while the
recording runs, so memory does not grow with the duration.

## Swag Vault

Encrypted container files that mount as drives, through WinFsp on Windows and libfuse3 on
Linux. A container holds four key slots that wrap one master key, so more than one
password can open it, and it can hold a hidden volume that leaves no entry in the outer
filesystem. Keys derive from passwords and optional key files with
Argon2id, and records are sealed with ChaCha20-Poly1305. The container format is
specified in full in the repository.

## One design, on purpose

The applications follow a charter called Silence: the work comes first, details appear
when asked for, every command lives in one searchable lens opened with `Ctrl Space`, and
one accent is on screen at a time. The toolkit ships two themes, Encre (dark) and Papier
(light), and every control is judged in both.

That discipline is also the proof that the GUI toolkit is a real one. The
[`gui`](std.gui.html) module is what the applications are made of.

## Examples to run today

Not everything needs an installer. The repository's
[`examples`](https://github.com/swag-lang/swc/tree/master/examples) tree runs
straight from the compiler:

- **Scripts** are single files you start with `swc file.swgs`: 2048, chess, Pac-Man,
  Pong, Snake, Space Invaders, Minesweeper, Flappy Bird, Conway's Game of Life, a
  Mandelbrot explorer, a Verlet physics sandbox, a pendulum, a calculator and more.
- **Module examples** show the GUI toolkit (`gui1` to `gui11`) and the vector renderer
  (`pixel1` to `pixel8`), with its OpenGL backend. `web1` shows web pages, without their scripts
  or forms, by joining the HTML view to the HTTP client.
- **Advent of Code** solutions for every year from 2015 to 2024 exercise the language
  on algorithmic work.

For example, from the repository root:

```text
swc examples/scripts/snake.swgs
```

The [Flappy Bird walkthrough](flappy.html) reads one complete script from imports to
audio, line by line. Another script shows
[six scenes drawn by GPU shaders](https://github.com/swag-lang/swc/blob/master/examples/scripts/shaders.swgs),
written in Swag in the same file.

## Build the applications

The [latest release](https://github.com/swag-lang/swc/releases/latest) has each application for Windows and Linux.
Their sources are in the `apps` workspace and build with the repository's tools. See
[Build Swag from source](how-to-build-swag.html) for the compiler, then:

```text
python tools/tool.py apps build swagscope -bc release
python tools/tool.py apps run swagscope
```

On Linux, use `python3 tools/tool.py apps build swagscope -bc release` and
`python3 tools/tool.py apps run swagscope`.
