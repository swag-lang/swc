# Text and mathematical layout

Text has three layers. [[Pixel.TypeFace]] owns font-file data, [[Pixel.Font]]
selects a size and rendering mode, and [[Pixel.Painter]] records shaped glyphs.
Fonts are created and owned by a [[Pixel.FontCache]]; every renderer has one.
Use [[Pixel.RichString]] when a paragraph needs style runs, wrapping, alignment,
or hit-testable links.

## Load a font

Use [[Pixel.TypeFace.loadAt]] to select a zero-based face from a `.ttc` or `.otc` collection,
or [[Pixel.TypeFace.createAt]] when the collection bytes are already in memory. The cache
distinguishes the supplied name and face index; the returned typeface remains owned by Pixel.

```swag
using Pixel

var cpu:      RenderCpu
let renderer: IRenderer = ref cpu
var painter = Painter.create(renderer)
let font    = try renderer.fontCache().createFont("Inter-Regular.ttf", 20)

painter.begin()
painter.drawString(24, 32, "Hello, Pixel", font, Color.fromRgb(245, 245, 245))
painter.end()
```

[[Pixel.FontRenderMode]] `Auto` chooses between bitmap and multi-channel
signed-distance-field rendering according to the effective on-screen size. Select a
specific mode only when stable atlas behavior or a particular rendering technique
matters more than automatic quality.

## Inspect a font catalog

[[Pixel.FontCatalog]] builds an owned metadata snapshot from application-supplied font files.
It reads every face of a collection without loading glyphs, groups family names without case,
and selects regular, bold, italic, light, or semibold by slant, width, and weight. File order does
not affect selection. A rejected file leaves the existing catalog unchanged.
Use [[Pixel.FontCatalog.addDirectory]] to search a directory tree; it skips malformed font
files independently and reports directory enumeration failures.

```swag
var catalog: Pixel.FontCatalog
discard try catalog.addFile("fonts/Example.ttc")
if let selected = catalog.findFace("Example", .SemiBold)
{
    let typeFace = try selected.load()
}
```

The catalog owns names and paths, but not file contents. A selected [[Pixel.FontFileFace]] is
borrowed until the next catalog mutation; loading it uses the exact file/index pair and Pixel's
usual typeface cache. Selection does not synthesize bold or italic. The catalog groups by
typographic family names when available, bringing light and semibold variants into the same
family. If a query matches no typographic family, legacy family names are searched, then the names of other languages;
asking for a separately named light family still selects that family's faces.

`Pixel.FontCatalog.loadSystem` reads the installed fonts into a fresh snapshot. Windows supplies
the files its registry declares for the machine and for the user. Linux scans conventional system
and user font directories, including the XDG user data directory and legacy `$HOME/.fonts`, and
does not consult Fontconfig aliases. Unavailable directories and invalid fonts are ignored.

## Load an installed family

On Windows and Linux, [[Pixel.FontFamily.enumerateSystemFontNames]] returns owned names for a
font selector. [[Pixel.FontFamily.createTypeFace]] accepts a name and style directly, returning
`null` for an unknown family. Its result belongs to Pixel and is cached for subsequent calls.
Missing bold or italic traits are synthesized without changing other style slots or file loads.

```swag
var cache: Pixel.FontCache
if let face = try Pixel.FontFamily.createTypeFace("Example Sans", .BoldItalic)
{
    let font = cache.createFont(face, 20)
}
```

For a selector that retains face descriptions, use
[[Pixel.FontFamily.enumerateSystemFonts]] or [[Pixel.FontFamily.findSystemFont]] and pass the
returned [[Pixel.SystemFontFamilyInfo]] to [[Pixel.FontFamily.createTypeFace]]. Descriptors
own file paths, collection indices, and metadata. Each style slot holds the closest installed face.
On Windows, a name the system substitutes, such as `MS Shell Dlg`, finds the family it stands for.
A descriptor remains usable independently of the array that returned it, but its backing font
file must still exist when first loaded.

## Choose fallback fonts

[[Pixel.Font.resolveRune]] keeps a character in the primary face when it is covered, then
searches the ordered list supplied to [[Pixel.FontCache.setFallbackTypeFaces]]. Windows and
Linux search installed fonts last unless system fallback is disabled. Resolved fonts preserve
the primary size and render mode and synthesize bold or italic when needed. A character absent
from every candidate keeps the primary font's missing glyph.

```swag
var cache: Pixel.FontCache
let symbols = try Pixel.TypeFace.load("fonts/symbols.ttf")
cache.setFallbackTypeFaces([symbols], false)
```

Passing `false` limits lookup to the supplied faces. System discovery and rune lookups are
cached: family enumeration, selected-family loading, and missing-character lookup share one list
of installed files, made by the first such request. A font installed later is seen by the next
process.

## Keep tests off the installed fonts

What a test draws must be the same on every machine, so a test run never sees the installed
fonts. In a process started with the `swag.test` argument,
[[Pixel.FontFamily.hasSystemFontAccess]] is false: family enumeration is empty, every family
name is absent, and a missing character is not looked up on the machine. A test supplies the
faces it needs from files or memory, and gives a cache its fallback faces with
[[Pixel.FontCache.setFallbackTypeFaces]].

Only a test of the system font boundary itself turns the access on, with
[[Pixel.FontFamily.setSystemFontAccess]], and off again when it ends.

## Rich text

A [[Pixel.RichString]] holds a text and the runs that style parts of it. Text given through
[[Pixel.RichString.set]] or [[Pixel.RichString.append]] is literal, and each call can carry a
[[Pixel.RichStyle]]; [[Pixel.RichString.appendLink]] adds a link the reader can activate.

```swag
var status: Pixel.RichString
status.append("Saved to ")
status.append(fileName, {bold: true})
```

When the styling belongs to the sentence itself, as in a translated string, write it in inline
markup and call [[Pixel.RichString.setMarkup]]. The markup is a strict subset of inline HTML:
`<b>`, `<i>`, `<u>`, `<a>`, `<span class="p1">` and `<br>`, with the usual entities. Pass outside
text through [[Pixel.RichString.escape]] before formatting it into such a sentence.

[[Pixel.RichString.compute]] splits the content into styled chunks after it changes,
and [[Pixel.Painter.drawRichString]] lays the chunks out and records the result.

Keep the [[Pixel.FontFamily]] and formatting inputs alive while computing and
drawing the text. The rich string retains its text and derived layout state,
so it can be reused until one of those inputs changes.

## Mathematical expressions

Parse notation with [[Pixel.MathExpression.parse]], measure it with
[[Pixel.MathExpression.measure]], and draw it through [[Pixel.Painter.drawMath]].
For one-off trusted strings, [[Pixel.Painter.drawMathLatex]] combines parsing,
layout, and drawing.

> NOTE: Mathematical layout supports a practical TeX-like subset, not a complete
> TeX engine. Parse failures identify unsupported or malformed input through the
> normal `fail` path.
