# Multiview

These entries track how Swag Scope matches the [Multiview specification](../docs/design/multiview/README.md).
Related entries track the behavior behind the design.

## Entries

### design.multiview.007 — Meet the linked media grid’s half-frame drift target

- Evidence: nine 1920 × 1080 H.264 streams at 24 fps under Xvfb/Mesa on four CPUs reached
  frame 102 or later in four 4.3 s runs with a worst displayed skew of nine frames.
  Behind reports delayed followers. Software decoding still reconstructs source-size images.
- Next: isolate source decode cost, ready-frame delay and presentation skew on the same workload.
  Measure the decode budget and verify leader-rate stepping with mixed frame rates. Track hardware
  decoding in app.scope.video.013 and chapter ticks in app.scope.video.004.
- Done when: nine linked 1080p streams present within half a frame, mixed rates follow the leader's
  frame step, and an overloaded follower reports Behind without shifting the scene clock.
- Related: app.scope.video.004, app.scope.video.009, app.scope.video.013, app.scope.audio.005

### design.multiview.008 — Compare a text baseline and two revisions in one scene

- Evidence: `ViewerWorkspace.openScene` activates comparison only for two paths. Three files can
  share a layout, but their changes have no aligned reading rows or common navigation. Meld
  supports side-by-side comparisons of two or three texts. [Meld comparison guide](https://github.com/GNOME/meld/blob/main/help/C/file-mode.page).
- Next: use the existing pairwise alignments against the selected baseline to define aligned rows
  for three read-only panes and distinguish changes unique to each revision.
- Done when: two revisions can be compared with their baseline in one scene, shared scroll and
  change navigation keep all three panes aligned, and inserts on either side leave a visible gap
  in the other panes. The two-file comparison keeps its existing behavior.
- Related: app.scope.diff.001

### design.multiview.009 — Remove the dead end between a Folder Tree and a file view

- Evidence: `ViewerCommands.OpenPlace` forwards a tree choice only through
  `openLinkedExplorerFolder`, which reaches an Explorer in the next cell. The tree lists no files,
  `isReaderEntry` keeps folders out of drags, and neither pane of Tree plus file offers the
  linked-pane glyph.
- Next: list files in the tree, let it drive a file view, make folders draggable and give every
  pane the add-pane button of the [pane design](../docs/design/multiview/panes.md).
- Done when: from Tree plus file, the tree opens files in the view, a folder can be dragged from
  Scope onto a pane, and a pane can be added on either side of any pane.
- Related: design.multiview.010

### design.multiview.010 — Give every pane the same top bar and form selector

- Next: move navigation, path, link and close into one top bar for Explorer and viewers, make Tree
  a pane form, remove the caption and glyph duplicates, and amend the Silence charter as the
  [pane design](../docs/design/multiview/panes.md) states.
- Done when: every pane switches between Tree, Folder and File without losing its place or
  selection, shows its path in its top bar, and keeps only state and its own actions at the bottom.
- Related: design.multiview.009, design.multiview.011

### design.multiview.011 — Let each pane choose which pane it follows

- Evidence: a tab holds one `linked` flag and finds targets by cell adjacency, so swapping panes
  rewires them and no pane shows its source.
- Next: store the source on the following pane and show it in the top bar and on the divider.
- Done when: the link rules of the [pane design](../docs/design/multiview/panes.md) hold after
  swapping, closing, maximizing and changing form.
- Related: design.multiview.010

### design.multiview.012 — Name the result of a drop before it happens

- Next: show the centre and edge zones over the hovered pane, and add tabs, pane names, tree rows
  and breadcrumb segments as drag sources.
- Done when: every drop in the table of the [pane design](../docs/design/multiview/panes.md) shows
  its result under the pointer and produces it.
- Related: design.multiview.009
