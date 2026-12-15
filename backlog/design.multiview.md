# Multiview

These entries track how Swag Scope matches the [Multiview specification](../docs/design/multiview/README.md).
Related entries track the behavior behind the design.

## Entries

### design.multiview.002 — Resolve the active scene tab’s visual treatment

- Evidence: scene tabs use a raised active chip. The campaign mockup still calls for a 2 px Arc
  underline with a 180 ms transition.
- Next: reconcile the design with the shipped tab treatment and decide whether to adopt the
  underline or update the reference to the chip.
- Done when: the tab reference and its Encre golden describe the same treatment and the one-scene
  presentation still uses its file title.
- Related: app.scope.viewers.003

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

### design.multiview.009 — Animate the arrival and departure of scene tabs

- Next: animate the tab entering or leaving and ease the remaining tabs into their new positions,
  including the transition between the single-scene caption and the tab strip.
- Done when: opening or closing a scene moves tabs smoothly into place, input follows the new
  layout immediately, and reduced motion applies the new layout instantly.
