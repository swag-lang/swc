# Swag Scope XML Viewer Backlog

This backlog covers the planned namespace-aware XML viewer and its synchronized source
and structural views.

### app.scope.xml.001 — XML has no namespace-aware structural reader

- Evidence: XML, project files, manifests, and XML logs open as colored code; SVG files go to the
  Image viewer, which offers no source view. Elements, attributes, namespaces, text nodes,
  comments, CDATA, processing instructions, and entity damage cannot be explored as a tree or
  addressed by a stable path. Scope already has a bounded tokenizer for package internals in
  `viewers/package/xml.swg`; it does not build a whole-document, source-linked tree.
  [XMLStarlet](https://github.com/fishjam/xmlstarlet/blob/master/doc/xmlstarlet.txt) documents
  namespace bindings and XPath selection. On the Apache Commons CSV project descriptor,
  Scope colors the XML source. XMLStarlet lists its nested element paths and selects the
  project's `artifactId` by namespace-qualified XPath.
  [Source](https://github.com/apache/commons-csv/blob/master/pom.xml)
- Next: build a bounded token/range index and synchronized source/tree view with namespace-aware
  paths, without resolving external entities or fetching schemas.
- Done when: every node retains its exact source range and qualified name, tree and source
  selection synchronize, namespaces and entity policy are inspectable, XPath-like navigation is
  local and bounded, malformed documents publish safe partial structure, and external resource
  access remains disabled.

### app.scope.xml.002 — Validate tagged documents against an explicit local schema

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

- Evidence: the existing text comparison treats namespace prefix substitutions and attribute
  reordering as text changes. [XMLUnit](https://github.com/xmlunit/xmlunit#xmlunit-for-java)
  uses XML-aware diffing with control over which differences count.
- Next: build a bounded comparison projection over the namespace-aware index, using expanded
  element and attribute names and explicitly chosen node identity rules.
- Done when: prefix-only and attribute-order changes can be ignored without concealing changed
  text or child order, and each meaningful change opens the corresponding ranges on both sides.
- Related: app.scope.xml.001, app.scope.viewers.004
