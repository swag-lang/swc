# Silence migration

Every entry moves part of the GUI toolkit or a standard application to the charter in
[README.md](README.md). Examples under `bin/examples/` keep conventional windows and are outside
the Silence application migration. The order is the
dependency order: themes and controls, window chrome and shared components, property grid and
dialogs, then each application, then the written rules.


## Entries

### design.silence.006 — Fit file-box rows and columns to the dialog

- Evidence: the current box leaves a tall empty list for few rows. Narrow widths can show an
  avoidable horizontal scrollbar. Folder mode still uses the generic filter/path placeholder,
  and the recent-places glyph in the charter picture is undecided.
- Next: fit list height within bounds, fit columns to the list width, give folder mode its own
  placeholder, and decide the recent-places control.
- Done when: the `dialogs.file.*` goldens match their pictures in both themes.

### design.silence.007 — Close the remaining Scope charter golden differences

- Next: persist film position and offer Resume / Start from Beginning. Align film time labels,
  timeline chapters and mixed-board film dimensions with the pictures. Give music the compact
  transport and handle embedded artwork. Draw waveform cells, use the font's own face for “Aa”,
  and match the mixed-board title weight.
- Next: match photo tooltip and taken-date metadata, the archive member preview/date/actions,
  the PDF reading line and position thread, the text column menu, and the remaining framed
  window snapshots. Rework the file panel to match the margin treatment.
- Next: match table row pitch, HTML colored code cards/current section/address alignment, and
  the font styles, glyph names, sample field and size labels. Tint the hex structure tag bytes
  and align its reading line and inspector fields. Expose binary report parts in the reading
  line and lens, check section colors, and extend the report page to ELF and Mach-O.
- Done when: the corresponding Scope goldens match the whole-screen charter pictures.

### design.silence.017 — All examples use Swag-drawn windows

- Decision: examples are teaching programs, not Silence applications. Every top-level example
  window uses Swag-rendered title and border chrome, with Encre and Papier where applicable.
  GUI examples with multiple pages or palettes keep navigation and theme selection visible.
- Evidence: the GUI examples use `Gui.Surface` and draw their chrome through `SurfaceWnd`; Pixel
  and OpenGL examples still call `Core.Env.createWindow`, which delegates the title and border to
  the operating system.
- Next: move the low-level rendering examples into a host that keeps their renderer-specific
  content while drawing and handling window chrome through the GUI toolkit.
- Done when: every example window has a Swag-drawn title and border, remains resizable and
  closable, and its full-screen layout is reviewed in the applicable themes.
- Out of scope: a Silence application strip, lens-only navigation, or Silence component showcase
  in an example.


### design.silence.018 — The charter and the code disagree on measures and leftovers

- Evidence, found while the skills were rewritten on the charter:
  - Floating shadow: the charter says `0 30px 80px` at 45–60 % (Encre) and 12–16 % (Papier); the
    code blurs 64 at offset 24, about 27 % and 10 % (`FloatingShadowDarkShare`, `LightShare`).
  - Scroll bar: 6 px under Window chrome, 8 px under Controls; `scrollBar_Size` is 8.
  - The lens foot does not list `Tab`.
  - Section label: the charter says 10.5, `sectionLabel_FontSize` is 10.
  - `dialog.swg` still documents a faint `Esc` hint at the bottom left it no longer paints.
  - Band leftovers: `informationBar_Bk`, `commandBar_Bk`, `toolBar_Bk` (all the ground), the
    window styles `.InformationBar`, `.InformationPanel`, `.CommandBar`, `.ToolBar`, the metrics
    `menuBar_*`, `iconBar_*`, `panel_GutterSize`; `action_IconSize` 20 gives a 36 cell where the
    charter says 32 with a 16 glyph.
  - The documentation page deepens Voltage on paper (`--swag-active: #7e8000`), against the rule
    that Voltage is never deepened.
- Next: decide each line with the charter owner — fix the charter or the code — and delete the
  band leftovers once nothing paints them.
- Done when: every measure the charter states is the one the code uses, and no band style,
  color or metric remains.
