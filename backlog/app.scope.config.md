# Swag Scope Configuration Viewer Backlog

This backlog covers structural inspection of TOML, typed YAML, and section/key inspection for
INI, properties, and environment files.

### app.scope.config.001 — Complete TOML structure and add typed YAML inspection

- Tags: #feature #conformance #security
- Evidence: TOML Structure shows table and key paths, typed scalar and aggregate values, and
  their UTF-8 source spans. The uv 0.9.9 manifest contains a string `project.version`, a boolean
  `tool.maturin.strip`, and an array `project.keywords`. Arrays and inline tables are shown as
  whole values. Each array-of-tables element is a table of its own, and date/time values and
  multiline strings keep their spelling. Escaped keys, special float values and numeric
  bases other than decimal use the source view. YAML still opens as colored code.
  [uv manifest](https://github.com/astral-sh/uv/blob/0.9.9/pyproject.toml) · [yq format support](https://github.com/mikefarah/yq#use-the--p--input-format-flag-to-specify-a-format-type)
- Next: expose array and inline-table children, cover the remaining TOML syntax and produce
  source-linked diagnostics. Add YAML mappings, sequences, anchors, aliases, tags, block scalars
  and document boundaries through the same path and source contract.
- Done when: nodes retain exact spelling and source ranges, paths are searchable and copyable,
  duplicate/conflicting keys and type damage are diagnosed, YAML alias expansion is cycle- and
  budget-safe, schemas are never fetched implicitly, and huge collections remain virtualized.

### app.scope.config.002 — Extend the configuration outline beyond the supported INI and Java Properties syntax

- Tags: #feature #conformance #ui #i18n
- Evidence: bounded UTF-8 INI outlines retain literal values within explicit sections. Code
  also filters single-line UTF-8 Java Properties keys, selects their original byte ranges,
  and copies decoded or source values. Spring Boot's Gradle wrapper URL loses its authored
  backslash only in the decoded value. Maven's logger registry accepts whitespace-separated
  keys. Both match Java's Properties reader. Java Properties continuations, duplicate keys,
  legacy encodings and malformed records retain the Code source view. `.cfg`, `.conf` and
  `.env` still open as code or text.
  [Flask tox configuration](https://github.com/pallets/flask/blob/3.1.0/tox.ini) ·
  [Spring Boot wrapper](https://github.com/spring-projects/spring-boot/blob/v3.5.0/gradle/wrapper/gradle-wrapper.properties) ·
  [Maven logger registry](https://github.com/apache/maven/blob/maven-3.9.11/maven-embedder/src/main/resources/META-INF/maven/slf4j-configuration.properties)
- Next: support Java Properties continuations and explicit legacy encodings, add declared
  environment-file dialects, and support more INI variants. Make INI sections collapsible and
  identify the section of a repeated key in filtered results. Add presentation-only masking
  disabled by default.
- Done when: supported dialects have filterable key inspection, duplicates and malformed
  records link to source, and dialect and encoding decisions are visible. Inspection reads
  the selected source and displays interpolation literally. Masking affects presentation,
  with an explicit choice for copied values.

### app.scope.config.003 — Inspect configuration against explicit local schemas

- Tags: #feature #conformance #ui
- Evidence: Scope has syntax-colored configuration source and bounded TOML structure. Schema
  associations and source-linked configuration diagnostics are open.
  [Taplo](https://github.com/tamasfe/taplo/blob/master/crates/taplo-cli/src/commands/lint.rs)
  validates TOML syntax and optionally applies a JSON Schema.
- Next: add opt-in schema selection and a shared diagnostic model over the typed tree in
  app.scope.config.001. Keep URI resolution inside the chosen local schema set.
- Done when: the viewer can show the applied schema, jump from a type, required-property or enum
  diagnostic to the exact key/value range, and explain unresolved references without loading
  network resources or dropping valid parsed nodes.
- Related: app.scope.config.001, app.scope.json.003
