# Swag Scope PPTX Viewer Backlog

Reading and inspecting static PowerPoint presentations. This viewer target is based on the reading and slide-show capabilities documented by [PowerPoint for the web](https://support.microsoft.com/en-us/powerpoint/how-certain-features-behave-in-web-based-powerpoint) and the presentation content supported by [LibreOffice Impress](https://help.libreoffice.org/latest/en-US/text/simpress/main0503.html); it does not imply editing parity.

### app.scope.pptx.002 — Complete PPTX group transforms and remaining slide geometry

- Evidence: nested unrotated groups work with uniform scaling. Rotated group transforms, custom
  geometry, unsupported graphic frames and SmartArt remain simplified.
- Next: add rotated-group and additional preset-geometry fixtures, preserving authored bounds
  and readable fallback for other shapes. Use the existing grouped and connector controls.
- Done when: common grouped drawings and connectors preserve authored placement and appearance,
  and unsupported geometry stays readable and is identified.
- Related: app.scope.pptx.008

### app.scope.pptx.004 — Finish inherited PPTX typography and text effects

- Evidence: the Apache POI subtitle renders `#BFBFBF` in Scope and `#8B8B8B` in Impress.
  Remaining gaps include paragraph/run cascades, arbitrary theme-font faces, text direction,
  gradient or pattern fills, and additional automatic numbering schemes.
- Next: isolate inherited tint, paragraph defaults and theme metrics, then test additional
  numbering and text direction in source decks. Keep the existing autofit case as a control.
- Done when: inherited text hierarchy, fonts and supported numbering/effects appear correctly
  in slide and reading views and unsupported effects are named.
- Related: app.scope.pptx.002

### app.scope.pptx.005 — Load large presentations on demand

- Evidence: the viewer creates visible slide previews on demand, but `Presentation.load` decodes every slide before the first slide is shown. Large decks therefore pay the full parsing cost up front.
- Next: separate slide order/metadata discovery from slide decoding and load the selected slide plus preview window on demand.
- Done when: opening slide 1 does not decode later slide XML, navigation loads the selected slide without duplicate decoding, and memory remains bounded by the current slide and preview window.

### app.scope.pptx.006 — Add a full-screen reading mode

- Evidence: SwagScope provides an outline, slide gallery in the outline, previous/next controls, Page Up/Down, Home/End, notes, and text mode. It has no full-screen slide-show mode.
- Next: add a full-screen read-only mode with keyboard navigation, Escape to return, and the current notes/navigation behavior preserved.
- Done when: a reader can start at the selected slide, advance and go back through the deck in full screen, and exit without losing the selected slide.
- Related: app.scope.pptx.005

### app.scope.pptx.008 — Report remaining PPTX omissions and assess static WMF preview

- Evidence: “Graph Data” in `viewer.chap2-data.pptx` reports two omitted WMF previews. The
  “Euclidean Distance” slide reports an omitted OLE coordinate plot while retaining its tables.
  These fixtures can distinguish a named local omission from generic slide simplification.
- Next: inventory other omitted visible constructs and expose concise per-slide details. Add a
  bounded inert WMF path if feasible, keeping actions, playback and macros inert.
- Done when: each simplified slide identifies its omitted visible content and the viewer states
  its static-reading limits.
- Related: app.scope.pptx.002, app.scope.pptx.006

### app.scope.pptx.009 — Handle legacy PPTX table merges and additional style families

- Evidence: legacy continuation-cell `hMerge` remains unsupported; the current fallback keeps
  text and marks the slide simplified.
- Next: add a fixture that distinguishes `hMerge` from covered span forms. Recover valid legacy
  merges and compare additional authored table-style families with Impress.
- Done when: supported merges and table effects retain authored structure and unsupported
  variants keep readable text and are named.
- Related: app.scope.pptx.008

### app.scope.pptx.010 — Render remaining chart families and authored colors

- Evidence: cached bar, column, line, standard area, and positive single-series pie charts render. Direct RGB series colors are preserved for cached bar, column, line, and area series. Scatter, combo, stacked/smoothed chart variants, workbook-backed data, theme-based chart colors, and point-level formatting remain unsupported or simplified.
- Next: add a common cached scatter family and preserve theme-based chart colors with bounded fixtures and visual tests.
- Done when: the next common chart family and its authored colors render with bounded parsing, while unsupported chart forms retain readable values and are reported as simplified.
- Related: app.scope.pptx.008
