# Swag Scope RTF Viewer Backlog

Reading and inspecting Rich Text Format documents.

### app.scope.rtf.001 — RTF reading omits advanced layout and encoded text variants

- Evidence: named styles, page geometry, complex tables, fields and code pages beyond
  Windows-1252 are incomplete. Unsupported style references, pictures and embedded objects
  currently have explicit fallbacks.
- Next: compare a non-Windows-1252 RTF and a paginated RTF, starting with correct character
  decoding. Extend named paragraph and character styles, page geometry and complex tables.
  Keep fields inert and retain the linked-resource policy.
- Done when: freely licensed fixtures retain reading order and common visual structure,
  unsupported content remains explicit, and decoding stays native Swag.
