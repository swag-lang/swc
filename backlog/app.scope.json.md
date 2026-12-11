# Swag Scope JSON Viewer Backlog

This backlog covers the planned read-only structural viewer for JSON, JSON Lines and related input dialects.

### app.scope.json.001 — JSON and JSON Lines have no semantic reader

- Evidence: `.json` opens in the Code viewer and `.jsonl` has no registered semantic surface, so
  objects and arrays cannot be explored as a tree, properties cannot be addressed by JSON Pointer,
  duplicate keys and malformed ranges are not summarized. [jless](https://github.com/PaulJuliusMartinez/jless#readme)
  supports collapsible structured navigation and regex search, and [jq](https://jqlang.org/manual/v1.8/)
  exposes streamed paths and errors for large inputs. In MDN's CSS Grid compatibility file,
  Scope colors nested JSON source, while jless can collapse the `support` map and show the
  remaining siblings in place. [Source](https://github.com/mdn/browser-compat-data/blob/main/css/properties/grid.json)
- Next: build a bounded JSON token/range index and a synchronized virtual tree/source view, starting
  with strict JSON and independently streamed JSON Lines.
- Done when: tree nodes retain exact source byte ranges and original number/string spelling;
  filter and JSON Pointer jump in both directions; malformed input publishes every safe partial
  result plus precise damage; huge arrays and JSON Lines remain paged; and search covers keys
  and values.
- Related: app.scope.text.004, app.scope.viewers.004, app.scope.viewers.006

### app.scope.json.002 — Distinguish JSONC, JSON5 and JSON text sequences

- Evidence: the Code lexer groups `.json`, `.jsonc` and `.json5` as `.Json`; it provides no semantic
  distinction, and there is no record-separator route for JSON text sequences. [jq](https://jqlang.org/manual/v1.8/)
  distinguishes JSON text sequences from its normal whitespace-delimited input.
- Next: layer explicit dialect modes and the record framing of RFC 7464 over the strict index.
- Done when: comments, trailing commas and JSON5 spellings are accepted only in the dialects that
  define them, source ranges remain exact, and an invalid sequence record can be skipped with a
  local diagnostic while subsequent records remain available.
- Related: app.scope.json.001

### app.scope.json.003 — Validate against an explicitly chosen local JSON Schema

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

- Evidence: local comparison treats JSON as text. It cannot navigate path-aligned changes or
  ignore object key ordering. [jq](https://jqlang.org/manual/v1.8/) can enumerate matching paths
  and project selected values independently of source layout.
- Next: expose a bounded read-only path query and use the indexed node identities for an optional
  comparison alongside textual diff.
- Done when: users can locate matching paths and copy source or values, compare objects by key and
  arrays by a declared policy, and jump to both source ranges for each change. Duplicate keys and
  lossy comparisons are reported explicitly.
- Related: app.scope.json.001, app.scope.viewers.004
