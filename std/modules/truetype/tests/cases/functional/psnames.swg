#global #[Swag.StrictSafety]
#global private

using Swag, Core

// Glyph-name Unicode escapes accept scalar values and map invalid values to zero.
#test
{
    Swag.require(glyphNameRune("uni0041") == 'A')
    Swag.require(glyphNameRune("uD7FF") == cast(rune, 0xD7FF))
    Swag.require(glyphNameRune("uE000") == cast(rune, 0xE000))
    Swag.require(glyphNameRune("u10FFFF") == cast(rune, 0x10FFFF))

    Swag.require(glyphNameRune("uniD800") == 0)
    Swag.require(glyphNameRune("uDFFF") == 0)
    Swag.require(glyphNameRune("u110000") == 0)
}

// Names of accented letters, Cyrillic letters and figures stand for their character, whatever the case of their first letter.
#test
{
    Swag.require(glyphNameRune("Eacute") == 'É' and glyphNameRune("eacute") == 'é')
    Swag.require(glyphNameRune("A") == 'A' and glyphNameRune("zukatakana") == 0)
    Swag.require(glyphNameRune("afii10017") == 'А' and glyphNameRune("afii10105") == 'ј')
    Swag.require(glyphNameRune("Zcaron") == 'Ž' and glyphNameRune("zeta") == 'ζ')
    Swag.require(glyphNameRune("Tcommaaccent") == 'Ţ' and glyphNameRune("foursuperior") == '⁴')
    Swag.require(glyphNameRune(".notdef") == 0 and glyphNameRune("") == 0)

    Swag.require(runeGlyphName('é') == "eacute" and runeGlyphName('“') == "quotedblleft")
    Swag.require(runeGlyphName('漢') == "")
    for value in 0x3000_u32
    {
        let name = runeGlyphName(cast(rune, value))
        Swag.require(not name.count or glyphNameRune(name) == value)
    }

    Swag.require(standardEncodingRune('A') == 'A' and standardEncodingRune(0x27) == '’')
    Swag.require(standardEncodingRune(0xE1) == 'Æ' and standardEncodingRune(0xAE) == 'ﬁ')
    Swag.require(standardEncodingRune(0x7F) == 0 and standardEncodingRune(0xFF) == 0)
}
