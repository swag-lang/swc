# Swag Scope ODG Viewer Backlog

Reading and inspecting OpenDocument Drawings.

### app.scope.odg.001 — ODG reading omits common vector geometry and effects

- Evidence: `.odg` packages and `.fodg` flat XML open in the fitted canvas. Real LibreOffice
  fixtures retain page names, positioned text, rectangles, ellipses, circles, straight lines, filled freeform and regular polygons, standard custom triangles, diamonds,
  stars, octagons, parallelograms, trapezoids, crosses, common arrows, process/decision/terminator/off-page flowchart nodes, straight connectors, solid fills and strokes, raster pictures, screen-visible
  layers, static master objects, and unbounded groups with absolute child bounds. Nested translations are applied; unsupported geometry and style
  effects use a simplified reading layout with omission labels. Rotated or scaled groups and shapes, paths, advanced
  custom shapes, bitmap backgrounds, non-default stroke joins/caps, exact font metrics and
  multiple page sizes remain limited.
- Next: compare representative LibreOffice Draw files that use bounded, rotated or scaled groups, regular and
  custom shapes, gradients, page backgrounds, and captions. Implement the common static geometry
  families that can preserve authored bounds and appearance; keep text readable and omissions
  explicit for unsupported content.
- Done when: real Draw files retain the geometry and styles of common static drawings, unsupported
  content is clearly identified, package limits hold, and functional plus visual goldens cover both
  ODG packages and FODG flat XML.
- Related: app.scope.viewers.009
