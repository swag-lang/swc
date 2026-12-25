# Swag Scope ODG Viewer Backlog

Reading and inspecting OpenDocument Drawings.

Reference product: [LibreOffice Draw Guide](https://books.libreoffice.org/en/DG75/DG75-DrawGuide.pdf). It is feature evidence for this viewer, not a code or runtime dependency.

### app.scope.odg.001 — Preserve Draw group transforms, curved paths and connectors

- Tags: #feature #conformance #rendering #office
- Evidence: unbounded groups with absolute child bounds work. The ODG
  Atlas map of France uses absolute linear contours, solid fills and strokes. Bézier curves,
  arcs, relative commands, open and self-crossing paths, partial ellipses and saved custom-shape
  formulas are drawn (`odg/outlines/shapes.fodg`). Rectangles, ellipses, custom shapes
  and frames carrying `draw:transform` with a rotation and a translation land where LibreOffice
  24.2 draws them (rotation about the page origin, then the translation). Rotated lines,
  sheared shapes and curved or multi-segment connectors are drawn, and bounds on a group are ignored
  as in Draw. Text in a sheared frame is not sheared. Captions, measures, 3D scenes and custom shapes
  without a saved path stay simplified. Draw and Impress 24.2 ignore a `draw:transform` on `draw:g`, so Scope draws
  group children at their own absolute coordinates.
  [Published ODG Atlas map](https://github.com/gaborjager/odg-atlas/blob/89b185e49abed4d087ebf3884d12917c60bfcce5/output/regions-france.odg) · [LibreOffice Draw glue points](https://help.libreoffice.org/latest/en-US/text/simpress/guide/gluepoints.html)
  The GRASS GIS project-structure diagram keeps its four vertical labels in the fitted canvas
  and preserves their words in the copyable text view; it has not been compared again since
  open paths are drawn.
  [Published GRASS GIS drawing](https://github.com/OSGeo/grass/blob/918b69a1a3197b61ecf280b5d109b0466ee8f7b7/doc/help_project_structure.odg).
- Next: compare the GRASS GIS diagram with Draw again, then draw captions and measure lines. Compare grouped ODG and FODG drawings for
  rotated lines and connector endpoints. Keep paint
  effects and layer inspection with their respective entries.
- Done when: nested and transformed geometry lands at its authored bounds, connectors use their
  attachment points, and unsupported transforms preserve readable labels and localized notices.
- Related: app.scope.odp.001, app.scope.viewers.009

### app.scope.odg.002 — Preserve per-page canvas, backgrounds and vector paint

- Tags: #bug #feature #conformance #rendering #office
- Evidence: the shared fitted panel uses a single presentation size; Draw marks a later page with
  a different master size as simplified. Solid fills, strokes, linear, axial, radial and ellipsoid
  gradients, square and rectangular gradients and hatches, including hatch page backgrounds,
  work as stepped polygons because HtmlView has no radial or repeating gradient, while bitmap
  backgrounds, captions, shadows and gradient or hatch transparency remain limited. Dashes, caps,
  markers and opacity follow any outline and share the Impress path.
- Next: bind each page's width/height to its master layout and add an ODG/FODG pair with mixed
  page sizes, bitmap background and inherited bitmap fill.
- Done when: fit, thumbnails and export use the selected page's dimensions; inherited fills,
  strokes and background remain recognizable, and unsupported treatments have local labels.
- Related: app.scope.odg.001, app.scope.odp.003

### app.scope.odg.003 — Inspect drawing pages, layers and shape descriptions

- Tags: #feature #ui #office
- Evidence: the reader keeps page names and filters authored invisible layers before presenting
  the fitted page. It offers page text and a thumbnail outline, but has no read-only layer or
  shape browser. [LibreOffice Draw Guide](https://books.libreoffice.org/en/DG75/DG75-DrawGuide.pdf).
- Next: preserve bounded layer metadata, object names and alternative descriptions alongside
  their drawing geometry; expose a page-scoped inspector with opt-in hidden-layer reveal.
- Done when: the authored visibility is the default, each inspected object reveals its shape or
  omission marker, and toggling a layer leaves stored visibility and document bytes intact.
- Related: app.scope.viewers.006, app.scope.viewers.007

### app.scope.odg.004 — Keep grouped vector picture alternatives in the fitted drawing

- Tags: #feature #conformance #rendering #image #office
- Evidence: Draw shows the published tensor-network labels and diagrams together on one canvas.
  Its picture frames contain paired SVG and low-resolution PNG representations. Scope's image
  reader selects the first usable raster alternative, and a simplified page switches to the
  reading view when any shape lacks supported geometry or styling.
  [Editable tensor-network diagrams](https://github.com/Raul-rx7/Editable-Tensor-Networks-Figures/blob/22fc3b30a66289853295026eeb6860e652b59d41/EG_TN_Prototypes.odg).
- Next: preserve passive SVG alternatives and their group placement, falling back to the
  embedded raster when needed. Keep supported shapes on the canvas with a local omission
  for a frame whose representations are unavailable.
- Done when: each pictured diagram occupies its authored slot once alongside its label, and
  the rest of the page stays fitted when one frame cannot be rendered.
- Related: app.scope.odg.001, app.scope.viewers.009
