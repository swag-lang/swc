# Build Swag from source

`swcs`, the Swag compiler, is written in Swag, with no LLVM inside. Its last published release builds the
current sources, so you need no C or C++ compiler. The same commands work on Windows and Linux, on x86-64.
You need [Git](https://git-scm.com) and Python 3.9 or later. Use `python` on Windows and `python3` on Linux.

## Build `swcs`

Clone the repository, then run this from its root, and again after a change of the compiler:

```text
python tools/tool.py swcs
```

The first run downloads the release and checks its content. The release builds the sources, then the result
builds them again until two results in a row are identical. The last one is installed in
`tools/compiler/swcs/.output/release`, and one with internal validation in `tools/compiler/swcs/.output/devmode`.

## Register the checkout

Run this once on Windows:

```text
python tools/tool.py setup
```

On Linux, this command changes your Bash or Zsh profile:

```text
python3 tools/tool.py setup --install
```

Open a new terminal afterward, then verify the result:

```text
swcs help
swcs new module hello
swcs run -w hello -m hello
```

`swcs` finds the runtime and the standard library of the checkout that holds it. With more than one checkout,
run each one's tools with its own compiler. For WSL and packaging, see `tools/README.md` in the repository.

## Validate your build

`python tools/tool.py swcs check` runs the internal tests of `swcs`, and `python tools/tool.py tests` runs the
default campaign. The repository's
[agent guide](https://github.com/swag-lang/swc/blob/master/AGENTS.md) states which validation fits
which kind of change.

## Regenerate the website

Regenerate the complete documentation site with:

```text
python tools/tool.py docs
```

Open `bin/help/index.html` to browse the
generated standard-library and runtime APIs, language reference, and editorial pages.
Edit the sources under `bin/reference`, `bin/runtime`, `bin/std`, or `bin/examples`.
For a focused rebuild, pass `--workspace std` or `--workspace reference`, optionally
with `--workspace-module <name>`.
