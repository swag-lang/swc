# Multiview

These entries track how Swag Scope matches the [Multiview specification](../docs/design/multiview/README.md).
Related entries track the behavior behind the design.

## Entries

### design.multiview.007 — Meet the linked media grid’s half-frame drift target

- Tags: #optim #concurrency #rendering #video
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

- Tags: #feature #ui
- Evidence: `ViewerWorkspace.openScene` activates comparison only for two paths. Three files can
  share a layout, but their changes have no aligned reading rows or common navigation. Meld
  supports side-by-side comparisons of two or three texts. [Meld comparison guide](https://github.com/GNOME/meld/blob/main/help/C/file-mode.page).
- Next: use the existing pairwise alignments against the selected baseline to define aligned rows
  for three read-only panes and distinguish changes unique to each revision.
- Done when: two revisions can be compared with their baseline in one scene, shared scroll and
  change navigation keep all three panes aligned, and inserts on either side leave a visible gap
  in the other panes. The two-file comparison keeps its existing behavior.
- Related: app.scope.diff.001

### design.multiview.009 — Check the pane drags on a real desktop

- Tags: #validate #ui #linux #windows
- Evidence: folders drag from the listing, the tree, breadcrumb segments and tabs, and the hovered
  pane names what releasing does. Starting those drags has only run headless.
- Next: drag each source onto each zone on Windows and on Linux.
- Done when: every drop in the table of the [pane design](../docs/design/multiview/panes.md)
  shows its result under the pointer and produces it on a real desktop.
