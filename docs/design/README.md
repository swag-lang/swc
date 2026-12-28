# Design campaigns

Each folder holds a design specification and its reference images. Remaining work lives
in the corresponding domain file in the backlog.

| Folder | Campaign |
| --- | --- |
| [silence/](silence/README.md) | Silence, the GUI charter: themes, controls, dialogs and the three standard applications. Its migration entries are in [design.silence.md](../../backlog/design.silence.md). |
| [multiview/](multiview/README.md) | Swag Scope with several files: scenes in tabs, split views, comparison and synchronized grids. Its entries are in [design.multiview.md](../../backlog/design.multiview.md). |
| [compiler/](compiler/README.md) | The compiler written in Swag: layers, contracts and the choices behind them. Its entries are in [std.compiler.md](../../backlog/std.compiler.md). |
| [gpu/](gpu/README.md) | The GPU layer shared by Pixel, GUI and Prism. |
| [softgpu/](softgpu/README.md) | A software GPU for headless rendering. Its entries are in [std.softgpu.md](../../backlog/std.softgpu.md). |
| [safety/](safety/README.md) | Strict safety: memory, threads, deadlocks and values proven one function at a time, with its [measures](safety/measures.md) and its migration. Its entries are in [design.safety.md](../../backlog/design.safety.md). |
| [shaders/](shaders/README.md) | Shaders written in Swag, compiled to SPIR-V by `swc`, which Prism contains. |

[scope-containers.md](scope-containers.md) lists the container formats that Swag Scope navigates.

Campaign entries follow the numbering and append rules in the [backlog index](../../backlog/README.md#entry-format).
A campaign follows Silence. Where a campaign's picture and the Silence charter disagree, the
charter wins until the campaign changes it in the charter itself.
