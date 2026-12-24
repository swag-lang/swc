# Website asset sources

Website asset source and its subject-specific generator live here. The entry point that rebuilds
the help pages is `python tools/tool.py docs`.

| Tool | Produces |
| --- | --- |
| `python tools/tool.py docs` | Runs `swcs doc` over the `bin/std` and `bin/reference` workspaces |
| `brand.swgs` | The mark, the icons, and the favicons, cut from one geometric definition |
| `syntax/` | The page captured into `bin/help/imgs/syntax.png`, colored by the compiler itself |

Run the brand generator from the repository root with `swcs run -f tools/help/brand.swgs` after setup.

A tool here owns its subject and nothing else. `brand.swgs` owns the geometry of the mark;
rasterizing it, writing SVG, and encoding an icon are general problems, so they live in
`Pixel` where any program can reach them. When a tool starts growing a helper that is not
about its own subject, move the helper into `bin/std` instead.

Before changing the brand geometry, read
[design-swag-identity](../../.agents/skills/design-swag-identity/SKILL.md).
