#global private
#global #[Swag.StrictSafety]

// A star can backtrack over UTF-8 runes, and a question mark consumes exactly one rune.
#test
{
    Swag.require(Text.matchesNamePattern("α*?É", "Αé中é", false))
    Swag.require(not Text.matchesNamePattern("α*?É", "αé", false))
    Swag.require(not Text.matchesNamePattern("α*?É", "Αé中é", true))
    Swag.require(Text.matchesNamePattern("?", "中", true))
    Swag.require(not Text.matchesNamePattern("?", "中é", true))
}

// A trailing star accepts the empty suffix; other trailing tokens still need input.
#test
{
    Swag.require(Text.matchesNamePattern("**", "", true))
    Swag.require(Text.matchesNamePattern("file**", "file", true))
    Swag.require(not Text.matchesNamePattern("file*?", "file", true))
    Swag.require(not Text.matchesNamePattern("file*", "a-file", true))
}
