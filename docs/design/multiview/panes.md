# Panes: form, place and link

Validated design for how Swag Scope's Explorer and viewers combine in one tab. The code does not
match it yet; the remaining work is design.multiview.009 to 012 in
[the backlog](../../../backlog/design.multiview.md). Where it differs from the
[Multiview specification](README.md) on panes and linking, this page is the target.

## The problem

A Folder Tree beside a file view is a dead end. A tree click only reaches an Explorer in the next
cell, the tree lists no files, and neither pane offers the linked-pane glyph. A folder cannot be
dragged from Scope either.

## Model

Every pane answers three questions, each with one control in the same place.

| Question | Control | Changes |
| --- | --- | --- |
| Which form? | A **Tree · Folder · File** selector at the top left | The form only; place, selection and links stay |
| Which place? | The breadcrumb | The folder, archive or document being read |
| Who drives it? | The link to another pane | What the pane follows |

## The two bars

The top bar says where the reader is. The bottom line says what is being read.

| Bar | Content |
| --- | --- |
| Top, every pane | Form selector, back, forward, up, breadcrumb, link, search, add pane, close |
| Top, File also | Previous and next file, Contents when the file has some, View As, Information |
| Top, Folder also | Pin |
| Bottom, state | Count and selection, or the facts of the file: dimensions, encoding, position |
| Bottom, own actions | Tree: show files. Folder: sort, View, Extract All. Viewers: their current controls, such as zoom, page, outline and rotate |

- The file name, close cross, link glyph and file steps leave the bottom line.
- Information, View As and the linked-Explorer button leave the window caption. The caption keeps
  tabs, layouts, history, full screen and theme.
- Floating arrows that only step between files disappear. Media transports stay on the content.
- A narrow pane shows the selector as one icon with a menu, drops back and forward, shortens the
  path to `... > name`, and moves View As and Information into the path menu. Nothing that changes
  the form or adds a pane disappears.
- The top bar stays with a single pane. In full screen it hides and returns when the pointer
  reaches the top edge.

The top bar adds 44 px that [Silence](../silence/README.md) does not allow today. The charter is
amended together with the implementation.

## Changing form

| From \ to | Tree | Folder | File |
| --- | --- | --- | --- |
| Tree | | Lists the chosen folder, or the chosen file's folder with the file selected | Opens the chosen file, else shows the folder's card |
| Folder | Tree expanded to the folder, selection kept | | Opens the selection, else shows the folder's card |
| File | Tree expanded to the file | Its folder, the file selected and in view | |

A pane keeps its history, scroll and zoom for each form. Tree is no longer one of the Explorer's
view modes.

## Links

- A pane follows at most one other pane. Several panes may follow the same one.
- The link belongs to the panes, not to their positions. Swapping, maximizing or changing form
  keeps it.
- The follower's bar names its source, and a glyph on the divider cuts or restores the link.
- A selection runs down the chain, for example Tree, then Folder, then File.
- A following Folder lists a chosen folder, and shows a chosen file in its folder. A following File
  opens a chosen file, and shows a chosen folder's card with a way to list it. No click is silent.
- The tree shows files by default, and folders only while a Folder pane follows it. The reader's
  own choice wins.
- Closing a pane hands its followers to its own source.
- Opening or dropping something directly in a following pane cuts its link.

## Adding a pane

One button in every top bar offers Tree, Folder or File, on the left or on the right. It replaces
the Folder Tree glyph, the linked-pane glyph and the caption's columns button.

## Drag and drop

Every row and thumbnail can be dragged, folders included, as can tree rows, breadcrumb segments,
pane names, tabs and files from the system. The hovered pane shows zones that name their result:
open here, new pane on the left, new pane on the right, and new pane below for stacked layouts.

| Dropped at the centre | On Tree | On Folder | On File |
| --- | --- | --- | --- |
| Folder | Becomes the root | Lists it | Becomes a Folder listing it |
| Archive or document with contents | Shown in place | Lists its contents | Opens the file |
| File | Shown in place | Shown in its folder | Opens the file |

On an edge the drop creates an independent pane. On the tab strip it creates a tab. Copying or
moving files between folders is not part of this design.

## Exploring anything

A place is a folder, a volume, an archive, a document with contents or a File Store folder.
Alt+Down enters the contents, Alt+Up goes up, and the breadcrumb jumps. See
[containers](../scope-containers.md).

## Commands

Each operation is one named command, shared by the lens, the controls and MCP:
`scope.pane.add side: kind:`, `scope.pane.setKind kind:`, `scope.pane.follow source:` and
`scope.pane.open path: placement:`.
