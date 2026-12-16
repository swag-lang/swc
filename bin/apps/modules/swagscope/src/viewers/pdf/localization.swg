#global internal
#global namespace Viewers.PdfDocument

using Core, Gui

// Visible strings of the PDF viewer.
struct Texts
{
    ui_Previous:               string = "Previous Page"                                                            // Tooltip of the previous-page button.
    ui_Next:                   string = "Next Page"                                                                // Tooltip of the next-page button.
    ui_Fit:                    string = "Fit Page"                                                                 // Zoom menu action that fits a whole page.
    ui_FitWidth:               string = "Fit Width"                                                                // Zoom menu action that fits the page width.
    ui_CopyText:               string = "Copy Selected Text"                                                       // Lens command copying the text selected on the pages.
    ui_SelectPage:             string = "Select the Page's Text"                                                   // Lens command selecting the whole text of the page in view.
    ui_ExportPage:             string = "Export Current Page…"                                                     // Save the page shown by the viewer at a chosen print resolution.
    ui_ExportPageShort:        string = "Export Pages as PNG…"                                                     // Tooltip of the page export menu button.
    ui_ExportRange:            string = "Export Page Range…"                                                       // Save a bounded inclusive range of pages.
    ui_ExportRangeTitle:       string = "Export PDF Pages"                                                         // Page-range dialog title.
    ui_ExportRangePrompt:      string = "Enter an inclusive range, such as 2-5 (maximum 50 pages)."                // Page-range dialog prompt.
    ui_ExportDpi:              string = "Choose PNG Resolution"                                                    // Title of the resolution menu.
    ui_ExportDpi150:           string = "150 DPI · compact"                                                        // Lower-resolution export choice.
    ui_ExportDpi300:           string = "300 DPI · print"                                                          // Standard print-resolution choice.
    ui_ExportDpi600:           string = "600 DPI · detailed"                                                       // High-resolution export choice.
    ui_SelectExportFolder:     string = "Choose a folder for the PNG pages"                                        // Folder dialog title.
    ui_ExportRangeSaved:       string = "PDF pages exported."                                                      // Range export success notice.
    ui_InvalidExportRange:     string = "Enter an ordered page range of at most 50 pages within this PDF."         // Invalid or out-of-range selection.
    ui_ExportExists:           string = "An output page already exists in that folder. Choose another folder."     // Protects existing files from overwrite.
    ui_ExportPageType:         string = "PNG Image"                                                                // Save dialog format.
    ui_ExportPageSaved:        string = "PDF page exported."                                                       // Success notice.
    ui_ExportPageFailed:       string = "The PDF page could not be exported."                                      // Failure notice.
    ui_ZoomMenu:               string = "Zoom…"                                                                    // Tooltip of the zoom value menu.
    ui_Thumbnails:             string = "Pages"                                                                    // Heading of the page thumbnail rail.
    ui_ShowPages:              string = "Show Page Thumbnails"
    ui_PreviewPages:           string = "Preview Pages"
    ui_PreviewPage:            string = "Page %"
    ui_PreviewPageLimit:       string = "First % of % pages"
    ui_Bookmarks:              string = "Bookmarks"
    ui_Back:                   string = "Back in Document"                                                       // Lens action that returns to the place the last jump left.
    ui_Forward:                string = "Forward in Document"                                                    // Lens action that undoes the last return.
    ui_Continuous:             string = "Continuous"                                                             // Layout action that scrolls every page in one column.
    ui_SinglePage:             string = "Single Page"                                                            // Layout action that shows one page at a time.
    ui_Presentation:           string = "PDF Presentation"                                                       // Opens one fitted page at a time in full screen.
    ui_LeavePresentation:      string = "Leave PDF Presentation"                                                 // Restores the layout and reading position of the document.
    ui_OnePage:                string = "1 page"                                                                 // Length of a one-page document.
    ui_Pages:                  string = "% pages"                                                                // Length of a longer document.
    ui_PageGeometry:           string = "Page Geometry"                                                          // Section showing the page's box coordinates and size.
    ui_GeometryPage:           string = "Page"                                                                   // Page whose dimensions are shown.
    ui_DisplayedSize:          string = "Displayed size"                                                         // Size of the page after crop and rotation.
    ui_OmissionNotice:         string = "Part of this document cannot be shown. The Information sheet lists what was left out."     // One-time notice when a page decoded only in part.
    ui_OmittedContent:         string = "Content Not Shown"                                                      // Section listing what the page in view leaves out.
    ui_OmittedPage:            string = "Page"                                                                   // Reading of a page that could not be read.
    ui_PageUnreadable:         string = "This page could not be read"                                            // Value of that reading.
    ui_OmittedImage:           string = "Image"                                                                  // Kind of omitted content, followed by the resource name.
    ui_OmittedInlineImage:     string = "Inline image"                                                           // Kind of omitted content.
    ui_OmittedForm:            string = "Form"                                                                   // Kind of omitted content, followed by the resource name.
    ui_OmittedFont:            string = "Font (its text is missing)"                                             // Kind of omitted content, followed by the resource name.
    ui_OmittedPageContent:     string = "Rest of the page"                                                       // The content stream stopped being readable.
    ui_OmittedAnnotations:     string = "Annotation appearance"                                                  // Kind of omitted content.
    ui_OmissionUnsupported:    string = "Not supported by this viewer"                                           // Cause of an omission.
    ui_OmissionDamaged:        string = "Damaged or unreadable"                                                  // Cause of an omission.
    ui_Subject:                string = "Subject"                                                                // Subject from the PDF information dictionary.
    ui_Keywords:               string = "Keywords"                                                               // Search terms from the PDF information dictionary.
    ui_Creator:                string = "Creator"                                                                // Application that created the source content.
    ui_Producer:               string = "PDF producer"                                                           // Application that wrote the PDF.
    ui_Created:                string = "Created"                                                                // Creation date stored in the PDF.
    ui_LastSaved:              string = "Last saved"                                                             // Modification date stored in the PDF.
    ui_XmpProperties:          string = "XMP Metadata"                                                           // Readings from the catalog metadata packet.
    ui_XmpPacketSize:          string = "Packet size"                                                            // Size of the original decoded XMP packet.
    ui_XmpPacketBytes:         string = "% bytes"                                                                // Number of bytes available for XMP export.
    ui_ExportXmpPacket:        string = "Export XMP Packet…"                                                     // Saves the original decoded PDF metadata stream.
    ui_XmpFileType:            string = "XMP Metadata"                                                           // File filter for the exported packet.
    ui_ExportXmpSaved:         string = "XMP packet exported."                                                   // Confirmation of an exact packet export.
    ui_ExportXmpFailed:        string = "The XMP packet could not be exported."                                  // Failure to save the packet.
    err_NoPage:                string = "PDF document contains no page"                                          // Diagnostic of a document with nothing to show.
    ui_NoTextLayer:            string = "The pages are pictures with no text layer, so their words cannot be searched"     // Why a search of a scanned document finds nothing.
    ui_SomeNoText:             string = "% of % pages are pictures with no text layer and were not searched"     // Why a search of a partly scanned document may miss words.
    ui_OneNoText:              string = "1 of % pages is a picture with no text layer and was not searched"      // The same, when one page is a picture.
    ui_Unreadable:             string = "The text of % pages could not be read"                                  // Pages whose text failed to decode, added to the explanation.
    ui_OneUnreadable:          string = "The text of 1 page could not be read"                                   // The same, for one page.
    ui_TextLayerAll:           string = "on every page"                                                          // Text layer reading of a document whose every page carries text.
    ui_TextLayerNone:          string = "none, the pages are pictures"                                           // Text layer reading of a scanned document.
    ui_TextLayerSome:          string = "missing on % of % pages"                                                // Text layer reading of a partly scanned document.
    ui_TextLayerUnreadable:    string = "% pages unreadable"                                                     // Pages whose text failed to decode, after the text layer reading.
    ui_TextLayerOneUnreadable: string = "1 page unreadable"                                                      // The same, for one page.
}

private const FrenchStringsName = "lang/fr/scope.pdf.tweak"
private const FrenchStrings     = #include("../../../datas/lang/fr/scope.pdf.tweak")

private var g_Texts: Texts

func texts()->*const Texts => ref g_Texts

func registerTexts(app: *Application)
{
    app.resources.addEmbedded(FrenchStringsName, FrenchStrings)
    Gui.registerStrings!{Texts}(ref g_Texts, "scope.pdf")
}

#run
{
    expect Gui.validateStrings!{Texts}(cast(string, FrenchStrings), requireComplete: true)
}
