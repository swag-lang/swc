# Multiview

Every entry brings part of Swag Scope to the design in [README.md](README.md). The functional
work it depends on keeps its own entries, named under Related; an entry here is done when the
application matches its pictures. The order is the dependency order: the scene model, tabs,
layouts, comparison, then media played together.

## Entries

### design.multiview.002 — Resolve the active scene tab’s visual treatment

- Evidence: scene tabs use a raised active chip. The campaign mockup still calls for a 2 px Arc
  underline with a 180 ms transition.
- Next: reconcile the design with the shipped tab treatment and decide whether to adopt the
  underline or update the reference to the chip.
- Done when: the tab reference and its Encre golden describe the same treatment and the one-scene
  presentation still uses its file title.
- Related: app.scope.viewers.003

### design.multiview.003 — Reconcile the documented multi-file opening routes

- Evidence: the README describes Ctrl+O as creating a new scene. In an existing tiled scene,
  the functional route test verifies that Ctrl+O replaces the active cell.
- Next: review the opening-route table against Explorer, lens, command-line and drop behavior.
  Decide which destinations each combination should choose and cover any missing route.
- Done when: every documented route opens or replaces its declared destination, leaving the
  other cells' state and input intact.

### design.multiview.007 — Meet the linked media grid’s half-frame drift target

- Evidence: nine 1920 × 1080 H.264 streams at 24 fps under Xvfb/Mesa on four CPUs reached
  frame 102 or later in four 4.3 s runs. Maximum displayed skew was 0, 9, 7 and 8 frames.
  Behind reports delayed followers, but software decoding still reconstructs source-size images.
- Next: isolate source decode cost, ready-frame delay and presentation skew on the same workload.
  Measure the decode budget and verify leader-rate stepping with mixed frame rates. Track hardware
  decoding in app.scope.video.013 and chapter ticks in app.scope.video.004.
- Done when: nine linked 1080p streams present within half a frame, mixed rates follow the leader's
  frame step, and an overloaded follower reports Behind without shifting the scene clock.
- Related: app.scope.video.004, app.scope.video.009, app.scope.video.013, app.scope.audio.005
