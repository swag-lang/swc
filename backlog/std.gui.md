# GUI Backlog

This backlog covers `std/gui`, measured against the desktop toolkits it competes with:
Qt, GTK4, Avalonia, Slint, Flutter, and — for the "we render every pixel ourselves" family —
Dear ImGui and egui.

Evidence, investigations, and intended outcomes owned by `std/modules/gui` stay together here.
Compiler issues belong in [std.compiler.md](std.compiler.md). Language changes belong in
[language.design.md](language.design.md). [README.md](README.md) has the whole layout.


## Entries

Operating-system integrations, including native accessibility and input methods, live in
[platform.portability.md](platform.portability.md).

### std.gui.001 — Clipboard data cannot represent virtual files

- Tags: #feature #ui #api
- Evidence: `Clipboard.setFiles` publishes paths. The drag service models file descriptors and
  deferred contents, which the clipboard has no corresponding ownership API for.
- Related: platform.portability.068
- Next: expose virtual-file descriptors and deferred contents through clipboard ownership
  independently of drag interaction.
- Done when: a clipboard owner publishes virtual-file names, metadata, and deferred contents through
  the typed-value API, and another GUI consumer retrieves them after the copy action without
  initiating a drag.

### std.gui.004 — Add another shipped GUI translation

- Tags: #feature #ui #i18n
- Evidence: the default English GUI string table and its French resource are shipped.
  The registry supports additional languages, and its embedded-translation validation has a
  complete-key mode.
- Next: add one independently reviewed GUI translation and enable complete-key validation for
  that resource. Use `Core.Globalization` for locale-specific dates and plural selection.
- Done when: one additional language loads and updates live controls, missing keys fail resource
  validation, and representative date and plural strings follow the selected language.

### std.gui.011 — Route simultaneous mouse, touch and pen pointers

- Tags: #feature #ui #api
- Evidence: `MouseEvent` has a position, delta and one button. It carries no contact identity,
  device kind, pressure, tilt or contact area, so it cannot represent simultaneous contacts.
- Next: add a platform-neutral `PointerEvent` for identity, kind, contact, position, buttons,
  pressure, tilt and contact bounds, then route and bubble it through the headless host.
- Done when: two simultaneous contacts retain distinct identities through routing and bubbling,
  and existing mouse-only controls continue to receive their ordinary events.
- Related: std.gui.012, std.gui.013, std.gui.020, std.gui.023, platform.portability.054

### std.gui.012 — Pointer capture is application-wide rather than per pointer

- Tags: #feature #ui #api
- Related: std.gui.011, std.gui.013, platform.portability.054
- Next: add capture per pointer with cancellation and a rule suppressing duplicate compatibility
  mouse events.
- Done when: two active pointers can hold independent capture owners, cancellation releases only the
  affected owner, and compatibility mouse messages do not trigger a second action in mixed-device
  tests.

### std.gui.013 — Gesture recognizers have no claim arbitration

- Tags: #feature #design #ui
- Related: std.gui.011, std.gui.012, std.gui.014, std.gui.016, std.gui.017, std.gui.018, std.gui.019
- Next: define claim arbitration between child controls and scrolling parents for one raw pointer
  sequence.
- Done when: a child recognizer and scrolling parent receive one pointer sequence under an explicit
  winner/cancellation rule, and tests prove only the winner performs the action.

### std.gui.014 — No tap recognizer

- Tags: #feature #ui
- Related: std.gui.013, std.gui.015
- Next: recognize taps using documented platform-appropriate movement and duration thresholds.
- Done when: a touch sequence within documented movement and duration thresholds emits one tap,
  while movement, cancellation, and a second pointer prevent a false tap in headless tests.

### std.gui.015 — No double-tap recognizer

- Tags: #feature #ui
- Related: std.gui.013, std.gui.014
- Next: compose qualifying taps into double tap without delaying single tap unless a control
  requests arbitration.
- Done when: two qualifying taps within the configured interval and distance emit one double tap,
  and a single tap is delayed only for controls that request double-tap arbitration.

### std.gui.016 — No long-press recognizer

- Tags: #feature #ui
- Related: std.gui.013
- Next: recognize long press with movement cancellation and an explicit context-menu interaction.
- Done when: a stationary held contact emits one long press and its requested context action, while
  release, movement, cancellation, or a competing gesture prevents it.

### std.gui.017 — No pan recognizer

- Tags: #feature #ui
- Related: std.gui.013, std.gui.021, std.gui.071
- Next: recognize single- and multi-pointer pan with capture transfer and velocity reporting.
- Done when: single- and multi-pointer movement emit pan deltas and bounded velocity, transfer
  capture according to the claim rule, and stop on cancellation in headless tests.

### std.gui.018 — No pinch recognizer

- Tags: #feature #ui
- Related: std.gui.013, std.gui.019
- Next: report pinch scale around the contact centroid independently of rotation.
- Done when: two contacts report scale around their centroid with stable start, update, and end
  phases, while rotation remains separately observable and contact loss ends the pinch.

### std.gui.019 — No rotate recognizer

- Tags: #feature #ui
- Related: std.gui.013, std.gui.018
- Next: report rotation independently of pinch while sharing gesture arbitration.
- Done when: two contacts report signed rotation around their centroid independently of pinch scale,
  and gesture arbitration prevents duplicate actions in headless tests.

### std.gui.020 — No touch-sized input profile

- Tags: #feature #ui #a11y
- Related: std.gui.013, std.gui.021, std.gui.022
- Next: add a touch input profile that expands effective hit targets without enlarging the painted
  glyphs.
- Done when: a touch input profile expands effective hit targets for the slider, scroll bar, and
  representative small controls without enlarging their painted glyphs, with headless boundary
  tests.

### std.gui.021 — Touch scrolling has no inertia

- Tags: #feature #ui
- Related: std.gui.017
- Next: drive kinetic scrolling from the animation scheduler with deterministic deceleration and
  reduced-motion behavior.
- Done when: a pan release continues scrolling with bounded deterministic deceleration, stops at
  content bounds or cancellation, and follows reduced-motion policy in scheduler-driven tests.

### std.gui.022 — Nested scroll views do not chain touch motion

- Tags: #feature #ui
- Related: std.gui.013, std.gui.017, std.gui.021
- Next: transfer unconsumed pan motion at a boundary to the nearest eligible scrollable ancestor.
- Done when: at a scroll boundary, unconsumed pan distance transfers once to the nearest eligible
  ancestor without losing or duplicating motion, with nested-view headless tests.

### std.gui.023 — Pen pressure is not modeled end to end

- Tags: #feature #ui #api
- Related: std.gui.011, std.gui.024
- Next: carry pen identity and pressure through native and headless input routing to a Swag Capture
  drawing tool.
- Done when: native and headless pen events carry identity and pressure through GUI routing to a
  Swag Capture drawing tool, and varying pressure changes the recorded stroke in a deterministic
  test.

### std.gui.024 — No palm rejection during a pen stroke

- Tags: #feature #ui
- Related: std.gui.012, std.gui.013, std.gui.023
- Next: define and test suppression of competing touch contacts while a pen owns a drawing gesture.
- Done when: an explicit palm-rejection rule suppresses competing touch contacts while a pen owns a
  drawing gesture and restores ordinary touch behavior after pen release, with mixed-device headless
  tests.

### std.gui.026 — Docking has no tab-reorder or landing-preview interaction
- Tags: #feature #ui
- Next: add tab reorder and edge/stack docking with an exact landing overlay while preserving pane
  ownership and focus.
- Done when: tab reorder and edge or stack docking show an accurate landing rectangle and transfer
  pane identity, commands, and focus without destroying the view, with interaction tests.

### std.gui.027 — Docked panes cannot float and redock

- Tags: #feature #ui
- Related: std.gui.026, std.gui.028
- Next: move panes into floating surfaces and redock them with stable identity, focus, and
  DPI-correct geometry.
- Done when: a pane floats into its own surface and redocks with unchanged identity and focus;
  geometry remains usable when monitor scale or topology changes.

### std.gui.028 — Docking layouts cannot be persisted

- Tags: #feature #ui #api
- Related: platform.portability.084, std.gui.027
- Next: serialize stable pane IDs, splits, active tabs, and floating rectangles with constrained
  restore and missing-pane handling.
- Done when: a dock layout round-trips stable pane IDs, splits, active tabs, and floating
  rectangles, and restore ignores missing panes while constraining rectangles to available monitors
  in tests.

### std.gui.029 — No multi-document host
- Tags: #feature #ui #api
- Next: add a tab-stack `DocumentHost` with active/dirty state, close veto/save, reorder, and
  command routing, using Capture as the first consumer.
- Done when: DocumentHost tracks active and dirty documents, close veto/save, close-others, reorder,
  and command routing, while tests cover lazy pages and focus independently of docking.

### std.gui.030 — Accept application-defined print layouts

- Tags: #feature #rendering #api #pdf
- Evidence: shared printing paginates text, PDF files, and still images through the internal
  `Gui.Print.Layout`. A viewer that already owns its own document model needs a way to supply
  pages without extending the GUI module's list of input formats.
- Next: expose a page source that can paginate for a physical printable area and paint a
  requested page through the same preview, PDF export, and printer paths.
- Done when: an application-defined page source can render and print a selected range with
  the same bounds, order, and errors as the built-in sources.
- Related: std.pixel.005, platform.portability.086, app.scope.viewers.002

### std.gui.032 — Cancellation waits for a blocking spooler call

- Tags: #bug #robustness #concurrency #linux #windows
- Evidence: the print dialog checks for cancellation between rendering and submission steps.
  Windows driver setup and CUPS discovery, media lookup, and upload can still keep the dialog
  open after Cancel until the operating-system call returns.
- Next: exercise stalled discovery and media lookup separately from upload. Use bounded native
  requests where possible and propagate cancellation into the Windows driver or streamed CUPS job.
- Done when: cancellation is prompt during both queue lookup and submission, and leaves no
  partial job behind.
- Related: platform.portability.086

### std.gui.035 — Data-driven UI resource for `std/gui`

- Tags: #feature #design #ui #api
- Evidence: a UI described by a data string pays off only if callers never need the controls
  back. The removed `FormCtrl` showed the opposite: every consumer recovered typed pointers by
  string identifier, so `FormLayoutCtrl` builders that return the concrete control replaced
  it. `Core.File.TweakFile` already parses text onto struct fields through reflection, and
  `ThemeStyle.addStyleSheetColors` is the existing string-resource precedent in `std/gui`.
- Next: prototype the compile-time half first. Parse a small UI resource in a `#run` block
  modeled on `TweakFile`, and check whether the parsed tree can emit typed member declarations
  for a window struct through `#code` or generated source. Evaluate an editor only if typed
  accessors can be generated.
- Done when: A bounded compile-time resource prototype either generates typed window members
  consumed without runtime string lookup, or demonstrates why that route fails and retires the
  resource proposal before editor work.

### std.gui.040 — A check box does not line up with the fields of the form it stands in

- Tags: #bug #design #ui
- Evidence: `CheckButton` and `RadioButton` place their marker in a `ThemeMetrics.btnCheck_Size`
  (24) cell. The atlas draws the shape inset inside that cell (`check_bk` is a 22-unit square
  at 5,5 of a 32-unit tile in `theme/widgets.svg`), so the ink starts about 3.75 logical pixels
  inside the given rectangle. A check box under a column of edit boxes therefore reads as
  indented, which shows in the Swag Vault open-vault card. Other atlas glyphs carry the same
  inset vertically.
- Next: decide who owns the difference. Either the tiles fill their cell and `btnCheck_Size`
  becomes the ink size, which changes the drawn box everywhere, or the widgets read the inset
  from the theme (`ThemeImageRect`) and place the cell so the ink lands on their rectangle.
  The second keeps the drawn size and is the smaller change.
- Done when: Check and radio marker ink aligns with the field column in the Swag Vault form and
  representative GUI layouts across shipped palettes and scales, without changing hit bounds
  or clipping the atlas tile.

### std.gui.042 — Text outside a framed field is still centered on its line box, so its height follows the face

- Tags: #design #ui #rendering #i18n #font
- Evidence: `EditBox`, `ComboBox` and `PopupListCtrl` center a single line on its capitals
  through `StringVertAlignment.OpticalCenter` (`Pixel.Font.opticalLineTop`, `drawstring.swg`).
  Labels, menu rows and list rows still center the line box, so their capitals sit where each
  face's internal leading puts them, and two families side by side disagree. Offsets measured
  before the theme switched to Inter and Roboto Mono no longer apply.
- Next: measure the cap-center offset of the current faces under line-box centering, then
  decide whether labels, menus and list rows follow the framed fields. If they do,
  `Gui.opticalTop` (`module.init.swg`) becomes plain centering and every golden that holds
  text moves by its face's offset. Pin the decision with a headless test that sets one field
  of each family side by side and asserts their capitals share a center.
- Done when: A headless side-by-side case measures the cap centers of framed fields, labels,
  menus, and list rows across shipped font families; the chosen placement rule is documented
  and the resulting goldens pin the decision.

### std.gui.045 — Verify the gui10 first-frame palette report

- Tags: #bug #validate #investigate #ui
- Evidence: `--light --palettes` selects the neutral Light variant of `gui10`, whose system-blue
  accent is expected. The report of a selector changing on first pointer motion needs a frame
  capture with the Encre variant selected.
- Next: run `python tools/tool.py examples dm run gui10 --run-arg=--swagdark --run-arg=--palettes`.
  Compare the first frame and the first pointer-triggered paint for selector, caption and ground.
- Done when: a reproducible mismatch has a regression and fix, or matching frames retire the lead.

### std.gui.049 — One dirty rectangle couples distant changes on a surface

- Tags: #optim #design #rendering
- Evidence: invalidations are unioned into one `dirtyRect`, which
  `Surface.paintToRenderTarget` (`surface.swg`) uses as the clip for the hierarchy and the
  chrome. A video picture and a distant timeline therefore grow a small update to most of the
  window. Earlier traces put adapter work above CPU recording cost. They are not a current
  frame budget.
- Next: compare a bounded list of dirty rectangles with dirty-subtree clips on separated
  animated widgets. Include overlapping effects, antialiasing, and shadow extents, so that
  smaller clips cannot leave stale pixels or repaint overlaps incorrectly.
- Done when: distant local changes stay local under a bounded invalidation policy, or the
  single rectangle is kept for a measured reason, with paint/golden tests for the decision.
- Related: std.gui.054

### std.gui.054 — Measure wheel-to-display latency under CPU contention

- Tags: #optim #validate #investigate #ui
- Evidence: slow scrolling was reported on a long Markdown file in Swag Scope while
  the CPU was busy. The native path records to a Vulkan target and presents on the window thread. Earlier swap and layered bitmap probes did not measure wheel-to-display latency.
- Next: timestamp wheel input, dispatch, frame recording and visible presentation under
  repeatable contention and compare with Typora on the same document, display and refresh rate.
- Done when: the current backend has an input-to-display budget for ordinary and tail latency
  under matched contention, and any remaining delay is attributed to its stage.
- Related: std.gui.049, std.gui.056, std.gui.057, platform.portability.066

### std.gui.056 — Measure physical Vulkan window resize latency and choose a budget

- Tags: #optim #validate #gpu #ui #windows
- Evidence: the Windows presenter shares Vulkan color buffers and fence timelines with DirectComposition.
  Input-to-present latency on physical adapters and multi-monitor drags still need measurement.
- Next: measure border dragging and discrete maximize/full-screen transitions across physical
  monitors with current window-thread ownership. Compare candidate backends only at equivalent
  presentation work and verify alpha and buffer lifetime before changing thread ownership.
- Done when: ordinary resize has a measured latency budget, and the chosen backend preserves
  responsiveness and its ownership contract during geometry changes.
- Related: std.gui.054, std.gui.057, platform.portability.066

### std.gui.057 — Validate complete frames across physical displays and distinguish device resets

- Tags: #test #validate #robustness #gpu #rendering #windows
- Evidence: desktop captures at 12–30 fps can miss a single-refresh artifact. The physical Windows
  device-reset integration asserts recovery, while golden failures can still report a reset as
  a pixel mismatch. Intel Arc resets also affected the DisplayLink driver.
- Next: have `HeadlessHost` identify renderer resets after each render. Capture discrete placement
  and physical border dragging at verified display cadence across DPI and adapter boundaries,
  targeting the known Scope window and starting with normal/full-screen/normal. Separate stale
  swaps from clipped desktop frames.
- Done when: captures show complete old and new frames only, reset failures are identified,
  and physical drags meet the sustained presentation budget from std.gui.056.
- Related: std.gui.054, std.gui.056

### std.gui.059 — Pack the widgets vector atlas more tightly

- Tags: #optim #refactor #memory #ui
- Next: inventory occupied and unused regions in `widgets.svg`, then pack the unique tiles and
  update their `ThemeImageRects` coordinates from one reviewed layout.
- Done when: the atlas has no avoidable gaps, every tile coordinate resolves to its intended
  shape, and GUI rendering goldens pass at the supported scales.
- Evidence: the current 352 × 352 atlas contains substantial unused space between tile groups.

### std.gui.060 — Measure and reduce time to the first usable application frame

- Tags: #optim #ui #startup
- Evidence: the previous warm Release Capture comparison reached a visible window in 324 ms
  and a `WM_NULL` response in 340 ms. Neither milestone establishes the 325 ms target for a usable
  document frame. `FrameTrace` starts after initial show and discards its first 20 painted frames.
- Next: measure process creation to the first presented document frame for warm and cold runs.
  Attribute selected-document restoration, atlas work and duplicate presentation separately,
  using the same profile and compiler for each comparison. Preserve small-glyph coverage when
  changing raster caching.
- Done when: the normal path meets its measured usable-frame target with both palettes, mixed
  DPI and SVG overrides. Include explicit files, large libraries and unreadable saved selections.
- Related: std.gui.054, std.gui.057, std.gui.059

### std.gui.063 — Copied files have not been pasted into a Linux file manager

- Tags: #validate #ui #linux
- Evidence: the Linux `text/uri-list` of `Clipboard.setFiles` builds, and the isolated X11
  clipboard integration test reads it from an independent client and back through
  `Clipboard.getFiles`. GNOME Files pastes copied files from `x-special/gnome-copied-files`
  (`copy` then one URI per line), which the clipboard does not offer, and may take a bare URI list
  as text.
- Next: copy a capture from Swag Capture and paste it in GNOME Files and Dolphin; offer
  `x-special/gnome-copied-files` beside `text/uri-list` if GNOME pastes text.
- Done when: a file copied by Swag Capture pastes as a file in GNOME Files and Dolphin.
- Related: platform.portability.101

### std.gui.065 — Wake the Linux GUI loop for queued events and due timers

- Tags: #optim #concurrency #api #linux
- Evidence: `nativeFrameWaitMicroseconds` waits at most 16 ms even when no surface is dirty, no
  animation runs and no timer is due, because an event posted from a worker has no way to wake
  the loop. Each idle frame still polls the keyboard (`Keyboard.update` on X11: four requests and
  a pass over every key and keycode). An idle Swag Capture window under Xvfb costs about 6 % of a
  core once pointer buttons stopped rebuilding the keyboard state.
- Next: give `postEvent` from another thread a wake (an eventfd polled beside the X connection on
  Linux), then wait for input, a posted event or the next timer.
- Done when: an idle application blocks until input, a posted event or a timer, with a test that a
  worker's posted event is still delivered promptly.

### std.gui.066 — The headless host draws Korean and Arabic as missing glyphs

- Tags: #bug #test #rendering #i18n #font
- Evidence: a test run has no installed fonts, and `Gui.Testing.HeadlessHost` falls back to the
  two subsets compiled in from `gui/src/testing/fonts`: three Japanese ideographs and one emoji.
  Swag Scope's `comprehensive.txt` fixture also carries a Korean and an Arabic word, which the
  `viewer.dark`, `search.dark`, `menus.search.options`, `menus.text.options` and `menus.text.zoom`
  goldens now record as missing-glyph boxes. A machine's own fonts used to draw them, differently
  on each machine.
- Next: subset U+D55C, U+AD6D, U+C5B4 from the Korean face of Noto Sans CJK and the letters of
  the Arabic word from Noto Sans Arabic with the fontTools recipe in
  `gui/tests/datas/fonts/README.md`, add both to the host's fallback faces with their
  licences, and record those five goldens again.
- Done when: every script of the shared text fixtures draws its own glyphs in a test run, from
  faces the repository carries.

### std.gui.067 — The shipped theme rasters differ from the Linux rasterizer

- Tags: #bug #test #investigate #rendering #linux #image
- Evidence: `theme.rasters.swg` rasterizes `theme/widgets.svg` and `theme/icons.svg` and compares
  the result with the shipped PNG derivatives. On a Linux DevMode test build the widget rasters
  differ by up to 64 levels (rows 180 to 309 at scale 1) and the 20 and 28 pixel icon rasters by up
  to 8, while the 16, 24, 32, 40 and 48 pixel icon rasters match. Regenerating the 20 pixel set on
  Linux moved the search arrows of `viewer.hex.search-inspector` by 4 levels, so the shipped files
  are what the Windows goldens were recorded from, and the two hosts rasterize differently.
- Next: rasterize the same glyphs on Windows and Linux, find the operation that diverges (sample
  count, coverage accumulation, or fused arithmetic), and make both produce the shipped pixels.
- Done when: `theme.rasters.swg` passes on both platforms with the same shipped rasters.

### std.gui.070 — Preserve identity across updates to virtual list models

- Tags: #feature #memory #ui #api
- Evidence: `ListCtrl` supplies transient virtual rows by visible index and keeps no virtual
  row objects. `setVirtualCount` clears the current selection and focus, and `sort` skips virtual
  rows. A refreshed or sorted file collection cannot reuse the retained row identity contract.
  [Qt item models](https://github.com/qt/qtbase/blob/dev/src/corelib/itemmodels/qabstractitemmodel.cpp).
- Next: let a virtual provider map stable identities to visible indexes and publish bounded
  insert, remove and reorder notifications.
- Done when: a large virtual list preserves selection, focus and scroll anchors across targeted
  edits and reordering, drops deleted identities and materializes only requested rows.

### std.gui.071 — Route high-resolution scroll deltas on both axes

- Tags: #feature #ui
- Evidence: `sendMouseWheelEvent` sets only a vertical integer delta. Windows divides
  `WM_MOUSEWHEEL` by `WHEEL_DELTA`; X11 translates buttons 4 and 5 to one vertical notch.
  `ScrollWnd` synthesizes horizontal scrolling from Shift. Qt distinguishes pixel deltas,
  angular deltas, axes, phases and inversion. [Qt wheel events](https://github.com/qt/qtbase/blob/dev/src/gui/kernel/qevent.cpp).
- Next: carry two-axis pixel or angular deltas and their available phase through the existing
  event path. Preserve sub-notch fractions and use the native horizontal input where supported.
- Done when: high-resolution devices scroll in small steps and diagonals without losing native
  motion; ordinary wheel, Shift-wheel and nested scrolling retain predictable behavior.
- Related: std.gui.021, std.gui.022, std.gui.054

### std.gui.072 — Exchange rich document fragments with a plain-text fallback

- Tags: #feature #ui #api #html
- Evidence: public clipboard helpers handle plain text, images, files and Swag typed payloads.
  `Markdown.View` copies only rendered text. The module has no interoperable HTML fragment helper
  for rich documents. [Qt MIME clipboard data](https://github.com/qt/qtbase/blob/dev/src/corelib/kernel/qmimedata.cpp).
- Next: publish bounded HTML fragments beside plain text using the native clipboard formats,
  then use the helper for a rendered selection that already has meaningful inline structure.
- Done when: a document selection pastes with supported formatting into an independent editor
  and as readable Unicode into a text editor, retaining links and whitespace safely.
- Related: app.scope.markdown.004

### std.gui.073 — Move and delete text at grapheme boundaries

- Tags: #bug #ui #i18n
- Evidence: EditBox uses `Utf8.decodeRune` and `decodeLastRune` for cursor movement, and RichEdit
  documents deletion by rune. Combining accents and emoji sequences can therefore be separated by
  a normal cursor key or delete. Qt's text cursor honors grapheme boundaries.
  [Qt text cursor](https://github.com/qt/qtbase/blob/dev/src/gui/text/qtextcursor.cpp).
- Next: use the common boundary iterator from std.core.060 in EditBox and RichEdit and align
  mouse caret, keyboard selection and deletion with the same offsets.
- Done when: combining marks, emoji modifiers, family emoji, regional indicators and mixed
  ordinary text move and delete as graphemes, with exact owned-text offsets and undo coverage.
- Related: std.core.060, platform.portability.049

### std.gui.076 — Stop the loop of `Wnd.destroyNow` in release

- Tags: #bug #crash #robustness #api
- Evidence: in release, `Wnd.destroyNow` loops for ever on a window that waits to be destroyed, where devmode asserts.
- Next: reduce it to a test, then make both configurations report the misuse the same way.
- Done when: a test covers the call, and no configuration loops.

### std.gui.077 — Own background loads and the hosted MCP pump

- Tags: #refactor #dedup #concurrency #api
- Next: move the background operation of Scope (`api/lifecycle.swg`) into Gui, and the MCP pump with
  its two commands into a Lens host; migrate Scope, Capture and Vault.
- Done when: applications declare their work and commands without rewriting submission, collection
  or the pump.
- Evidence: Capture and Vault rewrite the job plumbing, and the Capture and Scope MCP files
  duplicate the pump.

### std.gui.078 — Bound the memory of a modal loop that stays open

- Tags: #perf #robustness #ui
- Evidence: the frames of a modal loop release nothing, since the event that opened the loop can still read what closes. A dialog that
  stays open for hours, and opens and closes others, keeps all their windows, timers, themes and sent events until the
  outer frame. It was the same when the releases tested `inModalLoop`.
  Time alone adds nothing where no event is posted: 36,000 frames of the recording pill of Swag Capture, which waits with
  `Application.runModalFrame`, keep no object.
- Next: measure a dialog that stays open while timers and tasks post events. The events are the first candidates: each belongs to the frame that sent it.
- Done when: a test keeps a dialog open for many frames with a bounded number of objects that wait for their release.

### std.gui.079 — Keep the command identifier while a shortcut runs its command

- Tags: #bug #crash #robustness
- Evidence: `Application.routeUnhandledKey` takes the identifier that `Wnd.keyShortcut` returns and
  gives it to `Wnd.sendCommandEvent`. For a customized shortcut, this text is storage of
  `Application.shortcutOverrides`. A handler that calls `updateShortcuts` releases it, and
  `CommandEvent.id` then shows released memory for the rest of the dispatch.
- Next: write the test. Customize the shortcut of a command with an identifier of 32 characters,
  send the chord through `routeUnhandledKey`, and let `hookOnEvent` call `updateShortcuts({})` when
  the `CommandEvent` arrives, then add 64 texts of 32 characters to a list. `event.id` has changed:
  it has other bytes in place of the first ones. Then copy the identifier before the dispatch.
- Done when: this test passes in `release` and in `devmode`.

### std.gui.080 — Let a handler change a menu that asks for its state

- Tags: #bug #crash #robustness
- Evidence: `MenuCtrl.updateState` walks `.items` and sends a state event for each item. A handler
  that changes the menu releases the item, and the loop writes the answer in it.
- Next: write the test. Put four items in a menu, let `hookOnEvent` call `clear` and then `addItem`
  on the menu at its first state event, and call `updateState`. It stops with `value is null` in
  `release`, and in `devmode` the check of borrowed storage names the call of
  `sendComputeCommandStateEvent`. Then keep the identifier apart, and find the item again after
  each event.
- Done when: this test passes in both configurations, and the new items also get their state.

### std.gui.081 — Let the closures that windows keep pass strict safety

- Tags: #safety #robustness
- Evidence: a stored closure captures only what outlives it (decision 20 of [strict safety](../docs/design/safety/README.md)). With every source
  of `gui` strict, 72 places ask for something. An object that a closure captured, and that ends first, is reached after its end.
- Evidence: 46 closures capture a window, the application or another object, and stay in a field:
  - `hookOnEvent` of a child, with the window that owns it: `FileBrowserCtrl`, `ToolDock`, `HtmlView`, `Lens.View`, `Markdown.View`,
    `PdfView`, `PropertiesCtrl` and its items, `EditBox`, `PasswordEdit`, the page navigation of `printdlg.workflow.swg`, the field of
    `shortcuteditor.swg`, and `HeadlessHost`.
  - `sigClosed` of a popup: `ComboBox` and `Tab`. `popupLayout`, `iconPainter` and `validateResult`: the property grid, `FileDlg` and the
    print dialogs.
  - `run` of a row or of a command: `AppearanceButton`, `Lens.View` and `Lens` automation.
  - The completion of an animation, in `animation.swg`, and the posted calls of `application.swg` and `Wnd`.
  - The tiles of `ImageView`, which capture a drawing, a reader or an image, and the reader and the writer of `application.swg`.
- Evidence: 26 fields without `Swag.View` take a closure that the function received: the tracks of `animation.swg`, the rows of `OptionSheet`,
  the sources of `Lens`, `DragContent.producer`, `Application.retiredPdfWorkers`, `Application.wnd`, the render of `ImageView`, and
  `paint/image.swg`.
- Next: the 46 wait for the sweep and the group of `ends released`, the second half of decision 20. One that ends with neither takes a number that
  finds its object again. The 26 take a clause that names the closure, or the mark on the field, with the migration of their sources.
- Done when: `sema` has no `strict_err_stored_capture` in `gui` with every source strict.

### std.gui.083 — An application runs animation completions after the globals of the program are dropped

- Tags: #bug #robustness
- Evidence: on Windows, 2026-12-28, `examples/gui11` faulted at exit in every Release run. `Application.opDrop` calls
  `animator.cancelAll()`, which ran the completion of the animation still in flight, and that completion read a global
  array that had already been dropped. The stack was `Application.opDrop`, `Animator.finishAt`, `gui11.onEntranceEnded`,
  `Wnd.invalidatePresentation`, `Wnd.surfaceRect`. The example now ignores a cancelled completion.
- Next: decide what an application promises to the callbacks it holds when it drops: run none of them, or run them before
  the globals of the program are dropped.
- Done when: a completion that reads a global is safe when the program ends in the middle of its animation, with a test.

### std.gui.084 — Edit text that is wrapped

- Tags: #bug #robustness
- Evidence: `RichEditCtrl` keeps display lines, so a cursor and an undo record of a document with `WordWrap` name a place that the next
  layout moves. Backspace at the start of a continuation removes nothing, and undoing an edit made before the text was wrapped again
  can insert in the wrong line or read past it. Every user of `WordWrap` in the repository also sets `ReadOnly`.
- Next: keep logical positions in the undo records, convert them with `cursorFromLogicalPosition`, and let the deletions cross the
  boundary of a continuation.
- Done when: random edits of a wrapped document, with their undo and redo, give the same text as those of an unwrapped one.
