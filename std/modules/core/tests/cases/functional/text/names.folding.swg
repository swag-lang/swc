#global #[Swag.StrictSafety]
#global private

using Swag

// Unicode folding matches every letter case pair, whether the query takes the ASCII shortcut or not.
#test
{
    func find(text, what: string, from = 0_u64)->u64 => Utf8.indexOf(text, what, from, .UnicodeNoCase)

    Swag.require(find("ČERVEN", "červen") == 0)
    Swag.require(find("xx МОСКВА", "москва") == 3)
    Swag.require(find("ΣΟΦΙΑ", "σοφια") == 0)

    // An ASCII query long enough for the vector scan, with multibyte runes before the match.
    let padded = "éééééééééééééééééééé abcdefghij REPORT.txt report"
    Swag.require(find(padded, "report") == 52)
    Swag.require(find(padded, "REPORT", 53) == 63)
    Swag.require(find(padded, "reporté") == Swag.U64.Max)
    Swag.require(find("0123456789012345678901234567890123456789", "901") == 9)

    // The Kelvin sign lowers to an ASCII letter although it is encoded on three bytes.
    Swag.require(find("123456789012345678 \u212A", "k") == 19)
    Swag.require(find("\u212Abd", "kBD") == 0)
}
