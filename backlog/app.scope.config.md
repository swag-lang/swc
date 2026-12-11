# Swag Scope Configuration Viewer Backlog

This backlog covers planned structural inspection of configuration files: typed YAML and
TOML trees and section/key inspection for INI, properties, and environment files.

### app.scope.config.001 — YAML and TOML have no typed configuration reader

- Evidence: YAML and TOML open as colored code. YAML mappings, sequences, anchors, aliases, tags,
  block scalars, multi-document streams, and duplicate keys are not exposed; TOML tables, arrays of
  tables, dotted keys, dates, integers, and spelling diagnostics likewise remain flat text.
  [yq](https://github.com/mikefarah/yq#use-the--p--input-format-flag-to-specify-a-format-type)
  exposes both formats to path-based inspection. Scope displays ripgrep's Cargo manifest as
  syntax-colored source. `tomlq` resolves `package.edition.workspace` to a boolean and
  `workspace.members` to an array in the same file. [Source](https://github.com/BurntSushi/ripgrep/blob/master/Cargo.toml)
- Next: define format-specific parsers behind one synchronized path/tree/source contract, shipping
  TOML before the substantially larger and riskier YAML surface.
- Done when: nodes retain exact spelling and source ranges, paths are searchable and copyable,
  duplicate/conflicting keys and type damage are diagnosed, YAML alias expansion is cycle- and
  budget-safe, schemas are never fetched implicitly, and huge collections remain virtualized.

### app.scope.config.002 — INI, properties, and environment files lack a key/value inspection mode

- Evidence: `.ini`, `.cfg`, `.conf`, `.properties`, and `.env` files are colored as generic code or
  shown as text even though sections, keys, repeated assignments, comments, continuations, quoted
  values, and interpolation spellings carry the useful structure. Secret-looking values can also
  be copied or exposed during a presentation with no masking aid.
- Next: add a conservative key/value reader whose dialect is declared or detected and whose values
  remain exact source, with presentation-only masking disabled by default.
- Done when: sections and keys form a filterable outline, duplicates and malformed records link
  to source, dialect/encoding decisions are visible, masking never changes copy without an explicit
  choice, interpolation is displayed but never evaluated, and no environment variable or external
  file is read to resolve a value.

### app.scope.config.003 — Inspect configuration against explicit local schemas

- Evidence: Scope registers YAML and TOML with the Code lexer and has no schema association or
  configuration diagnostics. [Taplo](https://github.com/tamasfe/taplo/blob/master/crates/taplo-cli/src/commands/lint.rs)
  validates TOML syntax and optionally applies a JSON Schema.
- Next: add opt-in schema selection and a shared diagnostic model over the typed tree in
  app.scope.config.001. Keep URI resolution inside the chosen local schema set.
- Done when: the viewer can show the applied schema, jump from a type, required-property or enum
  diagnostic to the exact key/value range, and explain unresolved references without loading
  network resources or dropping valid parsed nodes.
- Related: app.scope.config.001, app.scope.json.003
