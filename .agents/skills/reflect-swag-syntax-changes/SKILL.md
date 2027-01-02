---
name: reflect-swag-syntax-changes
description: Keep the Swag language reference in sync whenever the language's SURFACE SYNTAX changes. Use whenever a keyword, modifier, operator, intrinsic, token spelling, or literal form is added, removed, or renamed in the compiler (typically an edit to the token table or the parser under std/modules/compiler/src/syntax).
---

# Reflect Swag Syntax Changes

Update the reference documentation whenever the compiler changes what the language accepts.

Trigger this whenever you add, remove, or rename any of: a keyword, a `#` modifier, an
`@` intrinsic, an operator, a token spelling, or a literal form. Editing
the token table under `std/modules/compiler/src/syntax` is the strongest signal.

## Update The Language Reference

The reference lives in `reference/modules/language/src/` and is COMPILED AND TESTED
(each `#test` block runs). So documentation drift is a test failure waiting to happen.

- Update the prose AND the runnable examples for the changed construct in the relevant
  chapter (e.g. error handling in `013_001_*`, operators in `003_006_*`, defer in
  `011_002_*`).
- Update the keyword / modifier / intrinsic catalog in `002_007_keywords.swg` when a
  spelling appears or disappears.
- Add or adjust a `#test` that exercises the new form so the doc proves itself.
- Follow [../write-swag-compiler-messages/SKILL.md](../write-swag-compiler-messages/SKILL.md)
  for any prose, and [../modify-swag-codebase/SKILL.md](../modify-swag-codebase/SKILL.md)
  plus [../validate-swag-changes/SKILL.md](../validate-swag-changes/SKILL.md) for validation
  (`python tools/tool.py reference safe test` must stay green).

## Update The Lexer Of The Editor

`std/modules/gui/src/controls/richedit/lexerswag.swg` lists each keyword, `#` modifier and intrinsic with its style.
Add or remove the spelling there. The test `richedit.swg` of `gui` reads the tables of the compiler and fails for a word
that has no style:

```
python tools/tool.py std test gui -bc release --test-file richedit.swg
```

## Finish Cleanly

A syntax change is done only when the compiler accepts the new form, `python tools/tool.py reference safe test`
passes with the updated documentation.
