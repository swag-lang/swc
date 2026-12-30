# Panes: form, place and link

How Swag Scope's Explorer and viewers combine in one tab. What is left to check is
design.multiview.009 in [the backlog](../../../backlog/design.multiview.md). Where it differs from
the [Multiview specification](README.md) on panes and linking, this page wins.

## Model

Every pane answers three questions, each with one control in the same place.

| Question | Control | Changes |
| --- | --- | --- |
| Which form? | A **Tree · Folder · File** selector at the top left | The form only; place, selection and links stay |
| Which place? | The breadcrumb | The folder, archive or document being read |
| Who drives it? | The link glyph that starts the bottom line | What the pane follows |

## The two bars

The top bar says where the reader is. The bottom line says what is being read.

| Bar | Content |
| --- | --- |
| Top, every pane | Form selector (with icons), path, pane menu, close |
| Top, File also | The file's kind glyph before its name, and the viewer chip: View As |
| Top, Folder also | Search and its filter chips |
| Top, File opened from a listing | Back to the listing, before the path |
| Bottom, state | The link of the pane, then count and selection, or the facts of the file: dimensions, encoding, position |
| Bottom, state of a tree | How many folders it lists |
| Bottom, own actions | Folder: Sort and View at the right end, and the contents of the chosen document. Viewers: their current controls, such as zoom, page, outline, contents and rotate |

- The file name and close cross leave the bottom line.
- Information, View As, History, Full Screen, Appearance and the linked-Explorer button leave the
  window caption. The caption keeps the mark, the command menu, the tabs, layouts, the window menu
  and the window buttons. Play and the links between media are in the layouts sheet.
- A private or File Store mark stands on the bottom line of each pane it applies to, which keeps
  that line in view.
- Every choice of View As says on a second line what reading the file that way gives.
- The menu of a Folder or Tree pane starts with Back, Forward and Parent Folder, then Pin, Choose
  Folder, the tree, Places and, for a tree, Files in Tree. The path always starts with the same quiet house icon.
  Its menu lists hidden ancestors (including the slash root), then Select Folder and Places.
  A separator precedes the view switch or the action to reveal a file, then the command to copy
  the current location or file path. Left Panel belongs to the pane menu.
- The pane menu holds Information, Find, Contents when the file has some, View As when the chip
  does not show, Outline when the file has one, and Add Pane, whose two columns hold the three
  forms, each glyph in its hue: tree in Arc, folder in the folder tint, file in Soft ink.
- In a tiled tab the header stays in place, including the menu and the cross. Moving the
  pointer between panes leaves the path and controls where they are. The focused pane carries a 3 × 16 px Arc mark in the leading margin of its header.
- Floating arrows that only step between files disappear. Media transports stay on the content.
- A pane narrower than 440 pixels, such as a cell of a grid of three, shows the selector as one
  icon with a menu, at rest too. A narrow pane shortens the
  path to `... > name`, and folds the chip into the pane menu.
- In a single pane over a film or in full screen, the top bar hides and returns with the viewer controls.

The breadcrumb gives each chevron a 16 px target and each level 2 px of horizontal padding
per side. In file panes, leave 72 px between the path and the actions, including the usual
8 px group gap. Fold whole parent folders first. The file alone may use half the gap.
In a narrow cell the name and overflow button keep priority for the first 96 px.

The form selector marks only the current button with the Arc selection ground and ring.
Its buttons show icons at every width, with names in tooltips and in the folded menu.
View As adds the viewer name only in panes at least 1000 pixels wide. Its tooltip always
names the current viewer. Below 340 pixels View As moves into the pane menu.

The cross removes its pane. Ctrl W closes the active document, keeping a linked reader
available for the next selection.

## Closing an empty pane

An empty cell offers a cross even before selection when a smaller layout can hold every open
document. Closing the cell packs the remaining documents in reading order, retaining the active
document and the links. A single column stays vertical. With one document left the pane fills
the tab.

## Changing form

| From \ to | Tree | Folder | File |
| --- | --- | --- | --- |
| Tree | | Lists the chosen folder, or the chosen file's folder with the file selected | Opens the chosen file, else shows the folder's card |
| Folder | Tree expanded to the folder, selection kept | | Opens the selection, else shows the folder's card |
| File | Tree expanded to the file | Its folder, the file selected and in view | |

A pane keeps its history, scroll and zoom for each form. Tree is no longer one of the Explorer's
view modes.

## Links

- A pane follows at most one other pane. A pane leads at most one listing and one reader; linking
  another of the same kind takes the place of the first.
- The link belongs to the panes, not to their positions. Swapping, maximizing or changing form
  keeps it.
- One glyph starts the bottom line of a pane, and nothing else in the window shows or changes a
  link. It is quiet, never accented. While the pane follows another, it is a chain: its tooltip
  names the source by its place ("the pane on the left"), never by the folder it shows, and a click
  cuts the link. While the pane could follow, the chain is struck
  through: a click restores the link to the pane it was cut from, else follows the only candidate,
  else offers the candidates. A pane that nothing can drive shows no glyph. No mark stands on the
  edge two panes share. A browsing pane drives, and a tree drives what is beside it.
- A selection runs down the chain, for example Tree, then Folder, then File.
- A following Folder lists a chosen folder, and shows a chosen file in its folder. A following File
  opens a chosen file, and shows the card of a folder chosen in a tree, with a way to list it. A
  folder entered in a Folder pane is listed there and leaves the follower its file. No click is
  silent.
- The tree shows files by default, and folders only while a Folder pane follows it. The reader's
  own choice wins.
- Closing a pane hands its followers to its own source.
- Opening or dropping something directly in a following pane keeps its link: the next choice in the
  source replaces it.

## Adding a pane

**Add Pane**, in every pane menu and in the layouts sheet, opens a menu of two columns, on the left
and on the right, each with a small sketch of the side and Tree, Folder and File.

## Drag and drop

Every row and thumbnail can be dragged, folders included, as can tree rows, breadcrumb segments
(the last one is the pane's name), tabs pulled out of the strip, and files from the system. The
hovered pane takes the file whole at once: a light Arc wash covers it, the content stays readable,
and a chip names the result. Its left and right edges, and its lower edge in a tab with one pane,
take a new pane instead. Each only carries a short mark, and is chosen by resting on it for 220 ms:
the wash then glides to the half the new pane takes. Released on an edge before that, the file opens
in the pane.

Over its own pane a row shows nothing but the mark of the edge it reaches, and the edge the drag
starts on stays quiet until the pointer has left it. A drag that crosses edges on its way to another
pane therefore moves nothing on screen.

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
