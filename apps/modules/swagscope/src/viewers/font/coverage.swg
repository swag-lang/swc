#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Typeface

using Core, TrueType

// Consecutive characters, both ends included.
struct CharacterRun
{
    first, last: u32
}

impl CharacterRun
{
    mtd const count()->u32 => .last - .first + 1

    // Writes the run as `U+0600–U+06FF`, or `U+0600` for a single character.
    mtd const text()->String => .first == .last ? codeText(.first) : Format.toString("U+%{X04}–U+%{X04}", .first, .last)
}

// Writes a code point the way Unicode does.
func codeText(code: u32)->String => Format.toString("U+%{X04}", code)

// What a face maps of one Unicode block or script.
struct NameCoverage
{
    mapped: u32      // Assigned characters the face maps.
    first:  rune     // The first of them.
}

// A character drawn with a glyph that an earlier character already draws.
struct GlyphAlias
{
    glyph:     u32
    character: rune
}

// The sequences a face declares for one variation selector.
struct SelectorCoverage
{
    selector: rune
    ordinary: u32     // Sequences drawn with the ordinary glyph of their character.
    replaced: u32     // Sequences drawn with a glyph of their own.
}

// Everything the character maps of one face cover, measured once when the face loads.
struct Coverage
{
    characters: u32                          // Characters the selected map draws.
    unassigned: u32                          // Those of them Unicode gives no script: private-use, control or unassigned.
    glyphs:     u32                          // Glyphs at least one character draws.
    blocks:     Array!{NameCoverage}         // One entry for each of [[UnicodeBlocks]].
    scripts:    Array!{NameCoverage}         // One entry for each of [[UnicodeScripts]].
    aliases:    Array!{GlyphAlias}           // Sorted by glyph, then by character.
    maps:       Array!{CharMapRecord}        // Encoding records of the `cmap` table.
    selectors:  Array!{SelectorCoverage}     // Sorted by selector.
}

private impl NameCoverage
{
    mtd add(character: rune)
    {
        if not .mapped
        {
            .first = character
        }

        .mapped += 1
    }
}

impl Coverage
{
    // Measures `face` in one pass over its characters, which come in ascending order.
    // `glyphCharacters` names the first character of each glyph, as [[buildCharacterIndex]] does.
    func measure(face: *Face, glyphCharacters: [..] const rune)->Coverage
    {
        var result: #returntype
        result.blocks.resize(UnicodeBlocks.count)
        result.scripts.resize(UnicodeScripts.count)
        for character in glyphCharacters where character
        {
            result.glyphs += 1
        }

        let coverage = ref result
        var block    = 0_u64
        var run      = 0_u64
        face.visitCharacters(0, func|coverage, glyphCharacters, ref block, ref run|(character: rune, glyphIndex: u32)->bool
        {
            let code = cast(u32, character)
            coverage.characters += 1
            if glyphIndex < glyphCharacters.count and
               glyphCharacters[glyphIndex] and
               glyphCharacters[glyphIndex] != character
            {
                coverage.aliases.add({glyphIndex, character})
            }

            while run < ScriptRuns.count and ScriptRuns[run].first + ScriptRuns[run].count <= code
            {
                run += 1
            }

            if run == ScriptRuns.count or ScriptRuns[run].first > code
            {
                coverage.unassigned += 1
                return true
            }

            coverage.scripts[ScriptRuns[run].script].add(character)
            while block < UnicodeBlocks.count and UnicodeBlocks[block].last < code
            {
                block += 1
            }

            if block < UnicodeBlocks.count and UnicodeBlocks[block].first <= code
            {
                coverage.blocks[block].add(character)
            }

            return true
        })

        result.aliases.sort(func(a, b) => a.glyph != b.glyph ? a.glyph <=> b.glyph : a.character <=> b.character)
        result.maps = catch face.charMapRecords() orelse {}
        face.visitVariationSequences(func|coverage|(_, selector: rune, glyph: u32)->bool
        {
            if coverage.selectors.isEmpty() or coverage.selectors.back().selector != selector
            {
                coverage.selectors.add({selector: selector})
            }

            let entry = coverage.selectors.backPtr()
            if glyph
            {
                entry.replaced += 1
            }
            else
            {
                entry.ordinary += 1
            }

            return true
        })

        return result
    }

    // Returns what the face maps of `name`.
    mtd const of(name: UnicodeName)->NameCoverage => name.isScript ? .scripts[name.index] : .blocks[name.index]

    // Lists the other characters drawn with `glyph`, after the first one.
    mtd const aliasesOf(glyph: u32)->[..] const GlyphAlias
    {
        var first = 0_u64
        var last  = .aliases.count
        while first < last
        {
            let middle = first + (last - first) / 2
            if .aliases[middle].glyph < glyph
            {
                first = middle + 1
            }
            else
            {
                last = middle
            }
        }

        var end = first
        while end < .aliases.count and .aliases[end].glyph == glyph
        {
            end += 1
        }

        return .aliases.toSlice()[first until end]
    }
}

// Lists the assigned characters from `first` to `last` that `face` does not map, joined into runs.
//
// The runs keep a hole of a whole ideographic block one line long, and the search visits the
// assigned characters of the interval only.
func missingRuns(face: *Face, first, last: u32)->Array!{CharacterRun}
{
    var result: #returntype
    for index in scriptRunFrom(first) until ScriptRuns.count
    {
        let run = ref ScriptRuns[index]
        if run.first > last
        {
            break
        }

        for code in Math.max(run.first, first) until Math.min(run.first + run.count, last + 1)
        {
            if face.hasChar(cast(rune, code))
            {
                continue
            }

            if not result.isEmpty() and result.back().last + 1 == code
            {
                result.backPtr().last = code
            }
            else
            {
                result.add({code, code})
            }
        }
    }

    return result
}

// One character of a text the face does not map.
struct MissingCharacter
{
    character: rune
    uses:      u32     // Times the text writes it.
}

// The characters of a text a face cannot draw.
struct TextCoverage
{
    missing:   Array!{MissingCharacter}     // Sorted by character.
    distinct:  u32      // Different characters checked.
    truncated: bool     // Whether the text went past [[TextCoverageLimit]].
}

// Characters of a text checked at most, which keeps a pasted book from holding the interface.
const TextCoverageLimit = 500_000_u64

// Checks every character of `text` against `face`.
//
// Line ends, tabs and other controls are not characters a font draws, so they are left out. A
// variation selector is missing when the face does not declare the sequence it ends.
func measureText(face: *Face, text: string, limit = TextCoverageLimit)->TextCoverage
{
    var result:   #returntype
    var seen:     HashTable!{u32, bool}
    var missing:  HashTable!{u32, u32}
    var previous: rune
    var checked:  u64
    Utf8.visitRunes(text)
    {
        if checked == limit
        {
            result.truncated = true
            break
        }

        checked += 1
        if Unicode.isControl(c)
        {
            previous = 0
            continue
        }

        let code    = cast(u32, c)
        let selects = previous != 0 and isVariationSelector(code)
        let drawn   = selects ? face.hasVariant(previous, c) : face.hasChar(c)
        previous = c
        discard seen.add(code, true)
        if not drawn
        {
            missing.findOrAdd(code).value += 1
        }
    }

    result.distinct = cast(u32, seen.count)
    for code, uses in missing
    {
        result.missing.add({cast(rune, code), uses})
    }

    result.missing.sort(func(a, b) => a.character <=> b.character)
    return result
}

// Reports whether `code` picks between the forms of the character written before it.
func isVariationSelector(code: u32)->bool => (code >= 0xFE00 and code <= 0xFE0F) or (code >= 0xE0100 and code <= 0xE01EF)
