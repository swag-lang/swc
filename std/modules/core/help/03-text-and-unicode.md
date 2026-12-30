# Text and Unicode

[[Core.String]] owns mutable UTF-8 bytes. A Swag `string` or byte slice can refer
to existing storage without owning it. Use the owning type when text must survive
changes to its source.

The text namespaces separate operations by encoding:

| Encoding or task | API |
|---|---|
| Reading and writing UTF-8, UTF-16, UTF-32 or Windows-1252 | [[Core.Text.decode]], [[Core.Text.encode]] |
| UTF-8 traversal and validation | [[Core.Utf8]] |
| UTF-16 conversion | [[Core.Utf16]] |
| Unicode categories and case mapping | [[Core.Unicode]] |
| Latin-1 classification | [[Core.Latin1]] |
| Numeric and value conversion | [[Core.StrConv]] |
| Placeholder-based formatting | [[Core.Format]] |
| Tokenization | [[Core.Tokenize]] |
| Regular expressions | [[Core.Parser.RegExp]] |
| Finding text inside names and labels | [[Core.Text.NameMatcher]] |
| Filtering lists with several words | [[Core.Text.NameFilter]] |

Indexing UTF-8 by byte is appropriate for ASCII delimiters and encoded storage,
but not for counting displayed characters. Decode runes when character boundaries
matter, and keep byte offsets when slicing the original UTF-8 value.

[[Core.Utf8.RuneIndex]] and [[Core.Utf8.ByteOffset]] distinguish positions in
decoded text from offsets in its UTF-8 bytes.
[[Core.Utf8.visitRunes]] and [[Core.String.runes]] supply both units.
Pass the rune index to [[Core.Utf8.byteIndex]] to locate it in another UTF-8
view of the same text. Cast a byte offset to `u64` when slicing the bytes.

Formatting creates text for display; parsing converts text back to typed values.
Keep machine-readable formats independent of locale unless a declaration
explicitly accepts globalization settings.

A direct call to `Format.toString`, `Format.replaceString`, `Format.append`,
`String.appendFormat` or `StrConv.StringBuilder.appendFormat` checks the arguments
when the format and argument count are known at compile time. `%` takes the next argument, `%%` writes a literal percent, and `%{#n}`
selects the argument at zero-based index `n`. An indexed placeholder can reuse an
argument and leaves the next sequential position unchanged. For example,
`Format.toString("%{#1} (%{#0})", code, name)` puts the name first.

`Text.decode` keeps any byte-order mark in the decoded text. `Text.encode` writes
one only when `includeBom` is true. Windows-1252 encoding fails when the text
contains a character that code page cannot represent.
