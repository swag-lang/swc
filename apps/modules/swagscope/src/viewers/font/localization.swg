#global internal
#global namespace Viewers.Typeface

using Core, Gui

// Visible strings of the font viewer.
struct Texts
{
    ui_DefaultSample:     string = "Sphinx of black quartz"
    ui_SamplePlaceholder: string = "Type sample text"
    ui_EditSample:        string = "Edit Sample Text"
    ui_PreviousPage:      string = "Previous Character Page"
    ui_NextPage:          string = "Next Character Page"
    ui_Back:              string = "Back in Character Map"
    ui_Forward:           string = "Forward in Character Map"
    ui_CharacterRange:    string = "Character Range"
    ui_BasicLatin:        string = "Basic Latin"
    ui_Latin1:            string = "Latin-1 Supplement"
    ui_Greek:             string = "Greek and Coptic"
    ui_Cyrillic:          string = "Cyrillic"
    ui_Symbols:           string = "General Punctuation and Symbols"
    ui_Glyphs:            string = "Glyphs"
    ui_CharacterMap:      string = "Character Map"
    ui_NoCharacters:      string = "No mapped characters"
    ui_NotCovered:        string = "None"     // Reading of a Unicode block the face maps no character of.
    ui_ShowCharacter:     string = "Show % in the Character Map"                // Lens row going to the cell of the character typed, or of its U+ code point.
    ui_ShowGlyph:         string = "Show glyph % in the Character Map"          // Lens row resolving a glyph ID to its first Unicode character.
    ui_ShowGlyphName:     string = "Show glyph % (#%) in the Character Map"     // Lens row resolving a post/CFF glyph name.
    ui_CopyCharacter:     string = "Copy Character %"                           // Lens command copying the character marked in the map.
    ui_NotInFont:         string = "Not in this font"                           // Faint reading of a typed character the face does not map.
    ui_GlyphNoCharacter:  string = "Glyph has no Unicode character mapping"
    ui_GlyphIdAbsent:     string = "Glyph ID is outside this font"
    ui_Regular:           string = "Regular"
    ui_Faces:             string = "Faces"
    ui_ChooseFace:        string = "Choose a face in this collection"
    ui_FaceNumber:        string = "Face %"
    ui_InvalidFace:       string = "The selected font face is invalid"
    ui_UnreadableFaces:   string = "% of % collection faces could not be read"
    ui_NoValidFaces:      string = "The font collection has no readable faces"
    ui_FullName:          string = "Full name"
    ui_PostScriptName:    string = "PostScript name"
    ui_UniqueIdentifier:  string = "Unique identifier"
    ui_Manufacturer:      string = "Manufacturer"
    ui_VendorId:          string = "Vendor ID"
    ui_Description:       string = "Description"
    ui_License:           string = "License"
    ui_LicenseUrl:        string = "License URL"
    ui_FontTables:        string = "Inspect Font Tables"
    ui_CopyFontTables:    string = "Copy Table Directory"
    ui_NoFontTables:      string = "The original table directory is unavailable."
    ui_FontTableRecord:   string = "% · offset % · % bytes · checksum 0x%{X08}"
    ui_FontTablesLimited: string = "Showing % of % records. Copy the directory for all records."
    ui_FontTableHeaders:  string = "Tag\tOffset\tBytes\tStored checksum"

    // Weight classes of the OS/2 table, by hundreds from 100; 400 is `ui_Regular`.
    ui_WeightThin:       string = "Thin"
    ui_WeightExtraLight: string = "Extra Light"
    ui_WeightLight:      string = "Light"
    ui_WeightMedium:     string = "Medium"
    ui_WeightSemiBold:   string = "Semibold"
    ui_WeightBold:       string = "Bold"
    ui_WeightExtraBold:  string = "Extra Bold"
    ui_WeightBlack:      string = "Black"

    // Embedding permissions the OS/2 `fsType` declares, named as the OpenType specification
    // names them; the face states them, the viewer draws no conclusion from them.
    ui_EmbedInstallable: string = "installable"
    ui_EmbedRestricted:  string = "restricted license"
    ui_EmbedPreview:     string = "preview and print"
    ui_EmbedEditable:    string = "editable"
    ui_EmbedNoSubset:    string = "no subsetting"
    ui_EmbedBitmap:      string = "bitmaps only"
    ui_Metrics:          string = "% glyphs · % UPM"
    ui_CollectionFaces:  string = "% faces"
    ui_Name:             string = "Font"

    // The detail panel: a glyph, the coverage of the face, or the characters missing from a text.
    ui_InspectGlyph:           string = "Glyph Details"
    ui_InspectGlyphNamed:      string = "Details of glyph %"
    ui_GlyphNumber:            string = "Glyph %"
    ui_NoCharacter:            string = "no character"
    ui_NoOutline:              string = "No outline"
    ui_UnreadableGlyph:        string = "The outline of this glyph could not be read"
    ui_Characters:             string = "Characters"
    ui_Block:                  string = "Block"
    ui_Script:                 string = "Script"
    ui_GlyphMetrics:           string = "Metrics"
    ui_Advance:                string = "Advance"
    ui_LeftBearing:            string = "Left bearing"
    ui_RightBearing:           string = "Right bearing"
    ui_InkBounds:              string = "Ink bounds"
    ui_Ascender:               string = "Ascender %"
    ui_Descender:              string = "Descender %"
    ui_ControlBounds:          string = "Control bounds"
    ui_VerticalAdvance:        string = "Vertical advance"
    ui_TopBearing:             string = "Top bearing"
    ui_Outline:                string = "Outline"
    ui_OutlineKind:            string = "Kind"
    ui_PostScriptOutline:      string = "PostScript charstring"
    ui_SimpleOutline:          string = "simple"
    ui_CompositeOutline:       string = "composite"
    ui_Contours:               string = "Contours"
    ui_Points:                 string = "Points"
    ui_PointsReading:          string = "% · % on curve"
    ui_Instructions:           string = "Hinting"
    ui_NoInstructions:         string = "none"
    ui_NotDecoded:             string = "Not decoded"
    ui_Bytes:                  string = "% bytes"
    ui_Components:             string = "Components"
    ui_PointAlignment:         string = "point % on %"
    ui_UsedBy:                 string = "Used by"
    ui_MoreGlyphs:             string = "% more glyphs"
    ui_ColorLayers:            string = "Color layers"
    ui_TextColor:              string = "text color"
    ui_SourceRecord:           string = "Source"
    ui_Table:                  string = "Table"
    ui_RecordOffset:           string = "Offset in table"
    ui_RecordLength:           string = "Length"
    ui_GlyphClass:             string = "GDEF class"
    ui_ClassNone:              string = "none"
    ui_ClassBase:              string = "base"
    ui_ClassLigature:          string = "ligature"
    ui_ClassMark:              string = "mark"
    ui_ClassComponent:         string = "component"
    ui_Substitutions:          string = "Substitutions"
    ui_Anchors:                string = "Anchors and kerning"
    ui_SvgOutlines:            string = "SVG drawings"
    ui_ColorBitmaps:           string = "Color bitmaps"
    ui_UnicodeCoverage:        string = "Unicode Coverage"
    ui_CoverageCaption:        string = "% characters · % glyphs"
    ui_CharacterMaps:          string = "Character maps"
    ui_MapFormat:              string = "format %"
    ui_MapInUse:               string = "format % · in use"
    ui_NoCharacterMap:         string = "The font has no character map"
    ui_GlyphsWithoutCharacter: string = "Glyphs without a character"
    ui_SharedGlyphs:           string = "Characters Sharing a Glyph"
    ui_OutsideScripts:         string = "Private use, control or unassigned"
    ui_VariationSelectors:     string = "Variation selectors"
    ui_NoVariationSelectors:   string = "No variation sequence"
    ui_SelectorReading:        string = "% ordinary · % own glyph"
    ui_Blocks:                 string = "Blocks"
    ui_Scripts:                string = "Scripts"
    ui_CountOf:                string = "% of %"
    ui_Covered:                string = "Covered"
    ui_ShowInMap:              string = "Show in the Character Map"
    ui_MissingCharacters:      string = "Missing Characters"
    ui_NoneMissing:            string = "Nothing is missing"
    ui_MissingCaption:         string = "% of % different characters"
    ui_TextTruncated:          string = "Only the first % characters were checked"
    ui_MissingInSample:        string = "Missing Characters of the Sample Text"
    ui_MissingInClipboard:     string = "Missing Characters of the Clipboard Text"
    ui_InvalidRange:           string = "A range is written U+0600-U+06FF"
    ui_UnknownName:            string = "Unicode has no block or script named %"
    ui_NameNotInFont:          string = "This font maps no character of %"
    ui_ShowBlock:              string = "Show block % in the Character Map"
    ui_ShowScript:             string = "Show script % in the Character Map"
    ui_CopyReadings:           string = "Copy Details"
    ui_CloseDetails:           string = "Close Details"
}

private const FrenchStringsName = "lang/fr/scope.font.tweak"
private const FrenchStrings     = #include("../../../datas/lang/fr/scope.font.tweak")

private var g_Texts: Gui.TextTable!{Texts}

// Returns the visible strings of the font viewer in the active language.
func texts()->*const Texts => g_Texts.values()

// Registers this viewer's string table with the application.
func registerTexts(app: *Application)
    where ends app
{
    app.resources.addEmbedded(FrenchStringsName, FrenchStrings)
    Gui.registerStrings!{Texts}(ref g_Texts, "scope.font")
}

#run
{
    expect Gui.validateStrings!{Texts}(cast(string, FrenchStrings), requireComplete: true)
}
