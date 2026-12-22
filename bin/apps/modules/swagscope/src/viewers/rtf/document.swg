#global internal
#global namespace Viewers.Rtf

using Core

// The formatted, bounded reading of one Rich Text Format document.
struct Document
{
    html:                    String
    paragraphs:              u64
    tables:                  u64
    images:                  u64
    notes:                   u64
    comments:                u64
    omittedObjects:          u64
    simplifiedStyles:        bool
    simplifiedColumns:       bool     // A section in several columns reads as one.
    revisions:               bool     // Tracked changes are drawn as markup.
    unsupportedFontCodePage: u32
    paper:                   bool     // The document has colors of its own, or sheets of its own.
    pageWidth:               s32      // The widest sheet in twips, or 0 when the document states no page.
    pageHeight:              s32
    properties:              Package.DocumentProperties
}

private const MaxDocumentBytes = 8 * 1024 * 1024

impl Document
{
    mtd const details()->String
    {
        func counted(one, many: string, count: u64)->String => count == 1 ? String.from(one) : Format.toString(many, count)

        let strings = texts()
        var result  = Format.toString(strings.ui_Details, .paragraphs)
        if .tables
        {
            result += counted(strings.ui_OneTable, strings.ui_Tables, .tables)
        }

        if .images
        {
            result += counted(strings.ui_OneImage, strings.ui_Images, .images)
        }

        if .notes
        {
            result += counted(strings.ui_OneNote, strings.ui_Notes, .notes)
        }

        if .comments
        {
            result += counted(strings.ui_OneComment, strings.ui_Comments, .comments)
        }

        if .revisions
        {
            result += strings.ui_Revisions
        }

        if .omittedObjects
        {
            result += counted(strings.ui_OneOmitted, strings.ui_Omitted, .omittedObjects)
        }

        if .simplifiedStyles
        {
            result += strings.ui_StylesSimplified
        }

        if .simplifiedColumns
        {
            result += strings.ui_ColumnsSimplified
        }

        if .unsupportedFontCodePage
        {
            result += Format.toString(strings.ui_UnsupportedFontCodePage, .unsupportedFontCodePage)
        }

        return result
    }

    // Parses RTF and bounded raster pictures without executing fields or loading linked resources.
    func load(fileName: string)->Document fail
    {
        let info = try File.info(fileName)
        if info.size > MaxDocumentBytes
        {
            fail Errors.UnsupportedFormatError{texts().err_TooLarge}
        }

        var bytes = try File.readAllBytes(fileName)
        return try decode(#move bytes)
    }

    func decode(bytes: #move Array!{u8})->Document fail
    {
        if bytes.count > MaxDocumentBytes
        {
            fail Errors.UnsupportedFormatError{texts().err_TooLarge}
        }

        var reader = Reader{bytes: #move bytes}
        return try reader.read()
    }
}
