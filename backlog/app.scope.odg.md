# Swag Scope ODG Viewer Backlog

Reading and inspecting OpenDocument Drawings.

### app.scope.odg.001 — Preserve Draw group transforms and connector geometry

- Evidence: unbounded groups with absolute child bounds and nested translations work. Supported
  straight connectors retain placement, while bounded groups, rotated/scaled shapes and curved or
  multi-segment connectors can fall back to simplified reading. [LibreOffice Draw glue points](https://help.libreoffice.org/latest/en-US/text/simpress/guide/gluepoints.html)
  document the authored attachment semantics.
- Next: compare grouped ODG and FODG fixtures for bounds, transform order and connector endpoints;
  then render paths and additional custom geometry in source stacking order.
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
