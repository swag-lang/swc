# Swag Scope ODG Viewer Backlog

Reading and inspecting OpenDocument Drawings.

### app.scope.odg.001 — Preserve Draw group transforms and connector geometry

- Evidence: unbounded groups with absolute child bounds and nested translations work. Supported
  straight connectors retain placement, while bounded groups, rotated/scaled shapes and curved or
  multi-segment connectors can fall back to simplified reading. [LibreOffice Draw glue points](https://help.libreoffice.org/latest/en-US/text/simpress/guide/gluepoints.html)
  document the authored attachment semantics. The ODG Atlas map of France has 13 `draw:path`
  regions. Draw renders their outlines and fills. Scope replaces all 13 with omission labels.
  [Published ODG Atlas map](https://github.com/gaborjager/odg-atlas/blob/89b185e49abed4d087ebf3884d12917c60bfcce5/output/regions-france.odg).
- Next: render the atlas paths with their view boxes, winding, fills and strokes in stacking
  order. Compare grouped ODG and FODG drawings for transform order and connector endpoints.
- Done when: valid nested and transformed geometry lands at its authored bounds, connectors use
  their correct points and unsupported transforms preserve readable labels and localized notices.
- Related: app.scope.odp.001, app.scope.viewers.009

### app.scope.odg.002 — Preserve per-page canvas, backgrounds and vector paint

- Evidence: the shared fitted panel uses a single presentation size; Draw marks a later page with
  a different master size as simplified. Solid fills and strokes work, while bitmap backgrounds,
  gradients, captions, advanced line styles and shadows remain limited.
- Next: bind each page's width/height to its master layout and add an ODG/FODG pair with mixed
  page sizes, bitmap background, inherited gradient, dash, join and cap.
- Done when: fit, thumbnails and export use the selected page's dimensions; inherited fills,
  strokes and background remain recognizable, and unsupported treatments have local labels.
- Related: app.scope.odg.001, app.scope.odp.003

### app.scope.odg.003 — Inspect drawing pages, layers and shape descriptions

- Evidence: the reader keeps page names and filters authored invisible layers before presenting
  the fitted page. It offers page text and a thumbnail outline, but has no read-only layer or
  shape browser. [LibreOffice Draw Guide](https://books.libreoffice.org/en/DG75/DG75-DrawGuide.pdf).
- Next: preserve bounded layer metadata, object names and alternative descriptions alongside
  their drawing geometry; expose a page-scoped inspector with opt-in hidden-layer reveal.
- Done when: the authored visibility is the default, each inspected object reveals its shape or
  omission marker, and toggling a layer leaves stored visibility and document bytes intact.
- Related: app.scope.viewers.006, app.scope.viewers.007

### app.scope.odg.004 — Open Draw pages containing grouped vector picture alternatives

- Evidence: the published tensor-network drawing opens as one diagram page in Draw. Scope
  reports a damaged OpenDocument structure and leaves the Archive alternative. The package
  contains nested groups, positioned labels and SVG/raster picture alternatives.
  [Editable tensor-network diagrams](https://github.com/Raul-rx7/Editable-Tensor-Networks-Figures/blob/22fc3b30a66289853295026eeb6860e652b59d41/EG_TN_Prototypes.odg).
- Next: identify the first rejected drawing element or package part. Preserve the supported
  groups and visible picture alternative and report a local omission if an individual
  representation cannot be decoded.
- Done when: the page opens with readable titles and supported diagrams, alternatives occupy
  their authored slots once, and malformed test packages still have a precise failure.
- Related: app.scope.odg.001, app.scope.viewers.009
