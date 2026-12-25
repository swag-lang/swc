# Swag Scope JSON Viewer Backlog

This backlog covers structural reading of JSON, JSON Lines and related input dialects.

### app.scope.json.001 — Navigate JSON by path and read large files and JSON Lines

- Tags: #feature #memory #ui
- Evidence: the Code viewer can fold strict UTF-8 JSON, jump from a row to its source and copy
  literal values and JSON Pointers for inputs up to 1 MiB and 8,192 values. Existing text search
  does not address the tree. Repeated keys remain separate rows with the same pointer. Invalid
  and larger documents remain readable as source, and JSON Lines has no structural view.
  jless searches the tree, and jq exposes streamed paths and errors for large inputs.
  [MDN CSS Grid data](https://github.com/mdn/browser-compat-data/blob/main/css/properties/grid.json),
  [jless](https://github.com/PaulJuliusMartinez/jless#readme), [jq](https://jqlang.org/manual/v1.8/).
- Next: make the tree filter keys and values and accept a JSON Pointer to reveal a row. Report
  ambiguous pointers, then page the index for large JSON and independently framed JSON Lines.
- Done when: path jumps and search preserve the exact source ranges and distinguish repeated
  keys. Malformed input publishes safe partial results with precise damage, and large arrays
  and JSON Lines remain pageable.
- Related: app.scope.text.004, app.scope.viewers.004, app.scope.viewers.006

### app.scope.json.002 — Distinguish JSONC, JSON5 and JSON text sequences

- Tags: #feature #conformance
- Evidence: the Code lexer groups `.json`, `.jsonc` and `.json5` as `.Json`; it provides no semantic
  distinction, and there is no record-separator route for JSON text sequences. [jq](https://jqlang.org/manual/v1.8/)
  distinguishes JSON text sequences from its normal whitespace-delimited input.
- Next: layer explicit dialect modes and the record framing of RFC 7464 over the strict index.
- Done when: comments, trailing commas and JSON5 spellings are accepted only in the dialects that
  define them, source ranges remain exact, and an invalid sequence record can be skipped with a
  local diagnostic while subsequent records remain available.
- Related: app.scope.json.001

### app.scope.json.003 — Validate against an explicitly chosen local JSON Schema

- Tags: #feature #conformance #security #ui
- Evidence: the current Code route has no schema association or diagnostics. A syntax-valid value
  can still violate types, required properties or reference constraints from a published schema.
  [JSON Schema 2020-12](https://json-schema.org/draft/2020-12) defines validation vocabularies and reference
  resolution alongside JSON parsing.
- Next: let the user associate one local schema with the indexed document and validate visible
  subtrees against a named supported vocabulary and a bounded reference graph.
- Done when: diagnostics jump to offending JSON Pointers and exact ranges, supported vocabulary
  and unresolved references are explicit, and schema selection cannot initiate network requests.
- Related: app.scope.json.001, app.scope.config.003

### app.scope.json.004 — Project matching paths and compare JSON structurally

- Tags: #feature #ui
- Evidence: local comparison treats JSON as text. It cannot navigate path-aligned changes or
  ignore object key ordering. [jq](https://jqlang.org/manual/v1.8/) can enumerate matching paths
  and project selected values independently of source layout.
- Next: expose a bounded read-only path query and use the indexed node identities for an optional
  comparison alongside textual diff.
- Done when: users can locate matching paths and copy source or values, compare objects by key and
  arrays by a declared policy, and jump to both source ranges for each change. Duplicate keys and
  lossy comparisons are reported explicitly.
- Related: app.scope.json.001, app.scope.viewers.004
