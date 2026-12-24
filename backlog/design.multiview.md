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

### design.multiview.009 — Finish the Folder Tree as a pane form

- Evidence: the tree lists files, drives the pane that follows it, lets folders be dragged and
  every pane can add another. Starting a folder drag has only run headless; the choice to list
  files is not kept between sessions, and turning a file view into a tree does not select its file.
- Next: check the drag on a desktop, keep the choice and select the file.
- Done when: the form changes of the [pane design](../docs/design/multiview/panes.md) keep the
  selection, and a folder dragged from the tree lands on a pane on a real desktop.
- Related: design.multiview.010

### design.multiview.010 — Finish the common pane bar

- Evidence: every pane has the bar and the Tree, Folder, File selector. A narrow pane hides View
  As, Contents and Information instead of moving them into the path menu; the tree has no bottom
  action to show files; a folder with nothing chosen has no card in the File form.
- Next: build the three as the [pane design](../docs/design/multiview/panes.md) states.
- Done when: the bar table and the narrow rules of the pane design hold in every form.
- Related: design.multiview.009, design.multiview.011

### design.multiview.011 — Show which pane each pane follows

- Evidence: each following pane stores its source and keeps it through swap, close and change of
  form. Only the link button's tooltip names that source, and the divider shows nothing.
- Next: name the source in the bar and put a glyph on the divider that cuts or restores the link.
- Done when: the link rules of the [pane design](../docs/design/multiview/panes.md) can be read
  and changed on screen.
- Related: design.multiview.010

### design.multiview.012 — Name the result of a drop before it happens

- Next: show the centre and edge zones over the hovered pane, and add tabs, pane names, tree rows
  and breadcrumb segments as drag sources.
- Done when: every drop in the table of the [pane design](../docs/design/multiview/panes.md) shows
  its result under the pointer and produces it.
- Related: design.multiview.009
