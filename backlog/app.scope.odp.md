# Swag Scope ODP Viewer Backlog

Reading and inspecting OpenDocument presentations.

### app.scope.odp.001 — ODP reading lacks full master and drawing fidelity

- Evidence: handling of inherited placeholders, grouped transforms, media, gradients and complex
  shapes remains incomplete. Slides load eagerly.
- Next: use an Impress deck with inherited placeholders and grouped shapes to resolve the
  unsupported geometry. Defer off-screen slide work.
- Done when: representative decks preserve the authored geometry and common drawings, identify
  unsupported components, and respect navigation, cancellation and package budgets on large or
  damaged inputs.
- Related: app.scope.viewers.009
