#global #[Swag.StrictSafety, Swag.NeverLocks]

using Swag, Core

// What a font is refused for. The value is the text the raised error carries.
enum FontFault: string
{
    UnknownFormat            = "unknown file format"
    BrokenFile               = "broken file"
    InvalidArgument          = "invalid argument"
    Unimplemented            = "unimplemented feature"
    BrokenTable              = "broken table"
    BrokenOffset             = "broken offset within table"
    TooLarge                 = "array allocation size too large"
    Woff2Container           = "WOFF2 font containers are not supported"
    FaceIndex                = "face index beyond the end of the font collection"
    GlyphIndex               = "invalid glyph index"
    GlyphFormat              = "unsupported glyph image format"
    CannotRender             = "cannot render this glyph format"
    InvalidOutline           = "invalid outline"
    InvalidComposite         = "invalid composite glyph"
    InvalidPixelSize         = "invalid pixel size"
    StackOverflow            = "stack overflow"
    InvalidReference         = "invalid reference"
    NestedCalls              = "nested DEFS"
    MissingTable             = "SFNT font table missing"
    MissingHhea              = "horizontal header (hhea) table missing"
    MissingLoca              = "locations (loca) table missing"
    MissingName              = "name table missing"
    MissingCmap              = "character map (cmap) table missing"
    MissingHmtx              = "horizontal metrics (hmtx) table missing"
    MissingPost              = "PostScript (post) table missing"
    InvalidHorizontalMetrics = "invalid horizontal metrics"
    CmapFormat               = "invalid character map (cmap) format"
    InvalidVerticalMetrics   = "invalid vertical metrics"
    PostFormat               = "invalid PostScript (post) table format"
    InvalidPost              = "invalid PostScript (post) table"
    CorruptHeader            = "Font header corrupted or missing fields"
    CorruptGlyphs            = "Font glyphs corrupted or missing fields"
}

func fault(kind: FontFault) fail
{
    fail SystemError{cast(string, kind)}
}
