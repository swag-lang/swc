# Swag Scope XML Viewer Backlog

This backlog covers namespace-aware XML inspection, validation and comparison in Scope.

### app.scope.xml.001 — Navigate XML beyond the bounded element and attribute tree

- Tags: #feature #ui
- Evidence: Code offers an element and attribute tree for recognized UTF-8 XML source files. It resolves
  inherited and rebound namespaces, distinguishes repeated expanded names by sibling position,
  reveals the original element name in Code and copies the original element text or an XPath
  3.1 URI-qualified path. Attribute rows reveal the name and copy the authored spelling,
  value with entity decoding, or URI-qualified path. On the LocalSend 1.17.0 Android manifest,
  Scope and XMLStarlet agree on the unqualified `package` and the first `android:name` permission
  attribute. XMLStarlet can also evaluate user-entered namespace-qualified XPath. The Scope tree
  is limited to 1 MiB, 8,192 elements, 8,192 attributes and 64 levels. Documents with DTDs remain
  source-only, and the structure opens no external resources.
  [Apache Commons CSV descriptor](https://github.com/apache/commons-csv/blob/master/pom.xml),
  [LocalSend 1.17.0 manifest](https://github.com/localsend/localsend/blob/7f21d1f9082a43803e05c37f021912e012145aa5/app/android/app/src/main/AndroidManifest.xml),
  [XMLStarlet user guide](https://github.com/fishjam/xmlstarlet/blob/master/doc/xmlstarlet.txt).
- Next: include text, comments, CDATA and processing instructions in the index, then
  add bounded path selection, synchronized source-to-tree navigation and safe partial results.
  Offer the same source inspection alongside SVG's Image view.
- Done when: each supported node exposes its original source range and expanded name where
  applicable. Local path queries have bounded cost, large inputs remain navigable, malformed
  regions are reported precisely, and the reader never opens document-provided resources.

### app.scope.xml.002 — Validate tagged documents against an explicit local schema

- Tags: #feature #conformance #security
- Evidence: the Code route has no XML conformance report, and the package scanner confines its
  checks to consumer parsing. [XMLStarlet](https://github.com/fishjam/xmlstarlet/blob/master/doc/xmlstarlet.txt)
  distinguishes well-formedness from XSD and Relax NG conformance.
- Next: associate a user-chosen local schema with the source-linked document, starting with XSD
  and a bounded resolver scoped to the selected schema set.
- Done when: users can distinguish parse errors and schema violations, navigate each result to
  its source range, and see an explicit diagnostic for unsupported schema features or references
  outside the local set. Document-provided hints alone cannot load external resources.
- Related: app.scope.xml.001

### app.scope.xml.003 — Compare XML by expanded name and document structure

- Tags: #feature #ui
- Evidence: the existing text comparison treats namespace prefix substitutions and attribute
  reordering as text changes. [XMLUnit](https://github.com/xmlunit/xmlunit#xmlunit-for-java)
  uses XML-aware diffing with control over which differences count.
- Next: build a bounded comparison projection over the namespace-aware index, using expanded
  element and attribute names and explicitly chosen node identity rules.
- Done when: prefix-only and attribute-order changes can be ignored without concealing changed
  text or child order, and each meaningful change opens the corresponding ranges on both sides.
- Related: app.scope.xml.001, app.scope.viewers.004
