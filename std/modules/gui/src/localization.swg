#global public

using Core, Core.Errors

// Visible strings of the GUI module.
//
// The declared values are the reference English wording, and each field is one
// translatable key. A language file overrides fields by name, so a file that omits a
// key keeps the reference value and a translation only carries what it changes. Read
// the active table through [[Gui.strings]]; never keep a copy across a language switch.
struct Strings
{
    public
    {
        dlg_Ok:            string = "OK"                 // Confirmation button of a dialog.
        dlg_Cancel:        string = "Cancel"             // Cancel button of a dialog.
        dlg_Yes:           string = "Yes"                // Positive answer button.
        dlg_No:            string = "No"                 // Negative answer button.
        dlg_Close:         string = "Close"              // Close button of an informational dialog.
        dlg_ConfirmTitle:  string = "Please confirm"     // Title of a confirmation dialog.
        dlg_ConfirmText:   string = "Do you want to continue?"     // Default question of a confirmation dialog.
        dlg_ErrorTitle:    string = "Error"              // Title of an error dialog.
        dlg_InfoTitle:     string = "Information"        // Title of an informational dialog.
        dlg_MultiLineHint: string = "add a new line"     // What Shift Enter does, above a multi-line dialog editor.

        update_Check:     string = "Check for Updates"                // Command that looks for a newer release.
        update_Automatic: string = "Check for Updates at Startup"     // Setting of the quiet check at startup.
        update_Available: string = "Version % is available"           // Notice of a newer release; the placeholder is its version.
        update_Install:   string = "Install"                          // Action that downloads and prepares the release.
        update_Preparing: string = "Downloading the update"           // Notice while the release is prepared.
        update_Ready:     string = "The update is ready"              // Notice once it can be installed.
        update_Restart:   string = "Restart"                          // Action that installs it and starts the program again.
        update_UpToDate:  string = "This version is up to date"       // Answer to a check that was asked for.
        update_Failed:    string = "The update failed"                // Notice of a check or an installation that stopped.
        update_OpenPage:  string = "Open Page"                        // Action that shows the release in a browser.

        print_Command:            string = "Print…"                                                           // Command that opens the print workflow.
        print_Title:              string = "Print"                                                            // Title of the print settings dialog.
        print_Print:              string = "Print"                                                            // Action that submits the job.
        print_SavePdf:            string = "Save as PDF"                                                      // PDF destination and save action.
        print_Preview:            string = "Print Preview"                                                    // Title of the preview and action that opens it.
        print_AdjustedPreview:    string = "Review the preview adjusted to the printer’s printable area."     // Notice shown before confirming updated printer geometry.
        print_Settings:           string = "Settings…"                                                        // Action returning from preview to the settings.
        print_Destination:        string = "Destination"                                                      // Printer or PDF choice.
        print_Paper:              string = "Paper"                                                            // Paper-size field.
        print_A4:                 string = "A4"                                                               // ISO A4 paper.
        print_Letter:             string = "Letter"                                                           // US Letter paper.
        print_Legal:              string = "Legal"                                                            // US Legal paper.
        print_Orientation:        string = "Orientation"                                                      // Page-orientation field.
        print_Portrait:           string = "Portrait"                                                         // Portrait orientation.
        print_Landscape:          string = "Landscape"                                                        // Landscape orientation.
        print_Margins:            string = "Margins"                                                          // Margin field, in millimeters.
        print_Placement:          string = "Placement"                                                        // Content-placement field.
        print_Fit:                string = "Fit to Page"                                                      // Scales the content to fit the printable area.
        print_Center:             string = "Center"                                                           // Centers and shrinks oversized content to fit.
        print_Actual:             string = "Actual Size"                                                      // Centers the content at its physical size.
        print_Copies:             string = "Copies"                                                           // Number of printed copies.
        print_PreviewPage:        string = "Page % of %"                                                      // Current preview page and total page count.
        print_PreviousPage:       string = "Previous Page"                                                    // Tooltip for the previous preview page.
        print_NextPage:           string = "Next Page"                                                        // Tooltip for the next preview page.
        print_Range:              string = "Pages to Print"                                                   // Range field in the preview.
        print_AllPages:           string = "All Pages"                                                        // Placeholder for the complete document.
        print_RangeHelp:          string = "Enter a page number or a range such as 2-5."                      // Explains the page-range syntax.
        print_Clipping:           string = "Part of the content falls outside the printable area."            // Warning before printing clipped content.
        print_FindingPrinters:    string = "Finding Printers"                                                 // Activity while discovering printers.
        print_Preparing:          string = "Preparing Pages"                                                  // Activity while preparing or rendering pages.
        print_Sending:            string = "Sending to Printer"                                               // Activity while submitting the print job.
        print_SavingPdf:          string = "Saving PDF"                                                       // Activity while creating the PDF file.
        print_PdfSaveFailed:      string = "The PDF could not be saved."                                      // Error shown after a PDF write fails.
        print_Failed:             string = "The print operation could not be completed."                      // Fallback print error.
        print_InvalidPage:        string = "The page could not be rendered."                                  // Invalid page or failed rendering.
        print_InvalidRange:       string = "The page range is outside this document."                         // Invalid page-range error.
        print_UnsupportedPaper:   string = "The selected paper or margins are unavailable."                   // Unsupported sheet geometry.
        print_PrinterUnavailable: string = "The printer is unavailable."                                      // Printer discovery or connection failure.
        print_PrinterFailed:      string = "The printer did not complete the job submission."                 // Print submission failure.
        print_SameFile:           string = "Choose a different file to keep the source document."             // Error when choosing the input file as the destination.

        appearance_ToolTip:            string = "Appearance and Application Information"                        // Tooltip of the application appearance caption button.
        appearance_Theme:              string = "Theme"                                                         // Theme submenu label.
        appearance_Language:           string = "Language"                                                      // Language submenu label.
        appearance_SystemLanguage:     string = "System Language"                                               // Language choice following the user account.
        appearance_HelpDark:           string = "Use the dark palette, Encre, in every window."                 // What choosing the dark theme does.
        appearance_HelpLight:          string = "Use the light palette, Papier, in every window."               // What choosing the light theme does.
        appearance_HelpSystemTheme:    string = "Follow the light or dark setting of the operating system."     // What choosing the system theme does.
        appearance_HelpDocumentTheme:  string = "Take the palette from the document being shown."               // What choosing the document theme does.
        appearance_HelpSystemLanguage: string = "Show the interface in the language of the user account."       // What choosing the system language does.
        appearance_HelpLanguage:       string = "Show the interface in %."                                      // What choosing a language does; the placeholder is its own name.
        appearance_Dark:               string = "Dark"                                                          // Dark application theme.
        appearance_Light:              string = "Light"                                                         // Light application theme.
        appearance_System:             string = "System"                                                        // Theme following the light or dark setting of the system.
        appearance_Document:           string = "Match Document"                                                // Theme following the open document.
        appearance_About:              string = "About..."                                                      // Action opening application information.

        optionSheet_Title: string = "Options"     // Title of the first page of an option sheet that names none.

        // The names of the keys a hint line or the foot of the lens writes in a keycap.
        key_Space:       string = "Space"            // Name of the space bar.
        key_Escape:      string = "Esc"              // Name of the escape key.
        key_Shift:       string = "Shift"            // Name of the Shift key.
        key_Delete:      string = "Del"              // Name of the Delete key.
        key_Backspace:   string = "Backspace"        // Name of the Backspace key.
        key_Insert:      string = "Insert"           // Name of the Insert key.
        key_Home:        string = "Home"             // Name of the Home key.
        key_End:         string = "End"              // Name of the End key.
        key_PageUp:      string = "Page Up"          // Name of the Page Up key.
        key_PageDown:    string = "Page Down"        // Name of the Page Down key.
        key_PrintScreen: string = "Print Screen"     // Name of the Print Screen key.
        key_Tab:         string = "Tab"              // Name of the tab key.
        key_Enter:       string = "↵"                // Name of the Enter key.
        key_CtrlEnter:   string = "Ctrl ↵"           // Names of the Ctrl and Enter keys, held together.

        lens_Commands:           string = "Commands"                                       // Named caption entry point to the lens.
        lens_Placeholder:        string = "Search or run a command"                        // Placeholder of the input of the lens.
        lens_Empty:              string = "Nothing matches."                               // Line the lens shows when no result answers the query.
        lens_Choose:             string = "choose"                                         // What the arrow keys do, at the foot of the lens.
        lens_Go:                 string = "go"                                             // What Enter does, at the foot of the lens.
        lens_Stay:               string = "stay"                                           // What Ctrl Enter does on a setting: run it, the lens kept open.
        lens_Complete:           string = "complete"                                       // What Tab does after `>`: write the chosen command into the input.
        lens_Examples:           string = "Examples"                                       // Section of the lens holding sample command lines of the typed command.
        lens_NeedsArguments:     string = "Arguments needed"                               // Why a typed command line that has no arguments cannot run.
        lens_Unavailable:        string = "Unavailable: %"                                 // Sentence of the console saying why a command cannot run now.
        lens_UnclosedQuote:      string = "Quote not closed"                               // Why a typed command line with an open quote cannot run.
        lens_UnknownOption:      string = "Unknown argument %"                             // Why a typed command line naming an argument its command lacks cannot run.
        lens_InvalidValue:       string = "Invalid value %"                                // Why a typed command line giving an argument a value it cannot take cannot run.
        lens_AmbiguousOption:    string = "Ambiguous argument %"                           // Why a typed command line naming a shorter name that fits several arguments cannot run.
        lens_TypeNumber:         string = "number"                                         // What an argument that takes a number is given, in the console.
        lens_TypeText:           string = "text"                                           // What an argument that takes a text is given, in the console.
        lens_CommandUnavailable: string = "This command is no longer available"            // Why a command line run from the lens found no command to run.
        lens_PreviousResults:    string = "Previous Results"                               // Scrolls toward earlier results.
        lens_MoreResults:        string = "More Results"                                   // Scrolls toward later results.
        lens_Files:              string = "files"                                          // What the `/` prefix looks for, at the foot of the lens.
        lens_Console:            string = "console"                                        // What the `>` prefix opens, at the foot of the lens.
        lens_Recent:             string = "Last Used"                                      // Section of the lens holding the commands chosen last.
        lens_Application:        string = "Application"                                    // Section of the lens holding the About box of the application.
        shortcuts_Open:          string = "Keyboard Shortcuts…"                            // Action that opens the shortcut editor.
        shortcuts_Title:         string = "Keyboard Shortcuts"                             // Title of the shortcut editor.
        shortcuts_Search:        string = "Filter commands"                                // Placeholder in the command filter.
        shortcuts_Command:       string = "Command"                                        // Command name column.
        shortcuts_Binding:       string = "Shortcut"                                       // Assigned key column.
        shortcuts_Scope:         string = "Scope"                                          // Binding scope column.
        shortcuts_Global:        string = "System"                                         // Scope of a system-wide shortcut.
        shortcuts_Local:         string = "Application"                                    // Scope of an application shortcut.
        shortcuts_Document:      string = "Document"                                       // Scope of a contextual document shortcut.
        shortcuts_Change:        string = "Change Shortcut…"                               // Action that reads a new key combination.
        shortcuts_Clear:         string = "Remove Shortcut"                                // Action that clears the selected binding.
        shortcuts_Reset:         string = "Restore Default"                                // Action that restores the selected default.
        shortcuts_ResetAll:      string = "Restore All Defaults"                           // Action that restores all defaults.
        shortcuts_Save:          string = "Save"                                           // Action that commits the edited bindings.
        shortcuts_Press:         string = "Press a shortcut"                               // Placeholder while reading a key combination.
        shortcuts_NoModifier:    string = "No Modifier"                                    // First entry in the system shortcut modifier picker.
        shortcuts_ChooseKey:     string = "Choose a Key"                                   // First entry in the system shortcut key picker.
        shortcuts_Assign:        string = "Assign"                                         // Action that uses the selected key and modifiers.
        shortcuts_Replace:       string = "Replace Shortcut"                               // Title of the replacement confirmation.
        shortcuts_Failed:        string = "The keyboard shortcuts could not be saved."     // Error shown when committing bindings fails.
        shortcuts_Taken:         string = "% is assigned to %. Replace its shortcut?"      // Confirmation naming the key and its current commands.
        shortcuts_ResetTaken:    string = "A default shortcut is assigned to %. Remove that binding first."     // Error naming the command with a conflicting custom binding.
        shortcuts_Unavailable:   string = "The system could not register %."               // Error naming a key the operating system rejected.

        inspector_Tab: string = "Properties"     // Word on the edge tab of a folded inspector.

        about_Build:     string = "Build of %{f}"       // Application build date in the standard about dialog.
        about_Source:    string = "% is open source and written in <a>Swag</a>. Its code is <a>here</a>."     // Markup: product and source links in the standard about dialog.
        about_Copyright: string = "Copyright © % %"     // Copyright year and holder in the standard about dialog.

        fileDlg_TitleSaveFile:     string = "Save File"                                       // File dialog title when saving a file.
        fileDlg_TitleSelectFile:   string = "Select File"                                     // File dialog title when picking one file.
        fileDlg_TitleSelectFiles:  string = "Select Files"                                    // File dialog title when picking several files.
        breadcrumb_ParentFolders:  string = "Parent Folders…"                                 // Opens the list of hidden parents.

        fileDlg_TitleSelectFolder: string = "Select Folder"                                   // File dialog title when picking a folder.
        fileDlg_NewFolderTitle:    string = "New Folder"                                      // Title of the folder-creation dialog.
        fileDlg_NewFolderField:    string = "Name"                                            // Label of the folder-name field.
        fileDlg_NewFolderDefault:  string = "New Folder"                                      // Proposed name of a created folder.
        fileDlg_NewFolderHint:     string = "Folder name"                                     // Placeholder of the folder-name field.
        fileDlg_ErrFolderName:     string = "The folder name is not valid."                   // Rejected folder name.
        fileDlg_ErrFolderExists:   string = "A folder with this name already exists."         // Name collision when creating a folder.
        fileDlg_ErrFolderCreate:   string = "The folder could not be created."                // Filesystem refusal when creating a folder.
        fileDlg_ReplaceTitle:      string = "<span class=\"p1\">%</span> already exists."     // Markup: title of the overwrite confirmation, naming the file in quiet ink.
        fileDlg_ReplaceText:       string = "Replace it? The old file is lost."               // Body of the overwrite confirmation.
        fileDlg_ReplaceDetail:     string = "% · modified %"                                  // Size and date of the file a save would replace.
        fileDlg_BtnReplace:        string = "Replace"                                         // Destructive action of the overwrite confirmation.
        fileDlg_BtnCreate:         string = "Create"                                          // Primary action of the folder-creation form.
        fileDlg_NewFolderWhere:    string = "In %"                                            // Where a created folder goes, under its name field.
        fileDlg_BtnOpenCount:      string = "Open the %"                                      // Primary action of a multiple file box, counting the files.
        fileDlg_BtnSave:           string = "Save"                                            // Confirmation button when saving a file.
        fileDlg_BtnOpen:           string = "Open"                                            // Confirmation button when opening a file.
        fileDlg_BtnSelect:         string = "Select"                                          // Confirmation button when selecting a folder.

        browser_Desktop:     string = "Desktop"                    // Default shortcut to the desktop.
        browser_Documents:   string = "Documents"                  // Default shortcut to the documents folder.
        browser_Downloads:   string = "Downloads"                  // Default shortcut to the downloads folder.
        browser_Pictures:    string = "Pictures"                   // Default shortcut to the pictures folder.
        browser_Music:       string = "Music"                      // Default shortcut to the music folder.
        browser_Videos:      string = "Videos"                     // Default shortcut to the videos folder.
        browser_MorePlaces:  string = "More Places"                // Opens the file browser's remaining places and drives.
        browser_ColName:     string = "Name"                       // File list column of entry names.
        browser_ColModified: string = "Modified"                   // File list column of last write times.
        browser_ColSize:     string = "Size"                       // File list column of file sizes.
        browser_AllFiles:    string = "All Files"                  // Filter matching every extension.
        browser_NewFolder:   string = "New Folder"                 // Create a folder in the current location.
        browser_FilterHint:  string = "Filter, or type a path"     // Placeholder of the path field, after the current path.
        browser_EmptyFolder: string = "This folder is empty"       // Sentence of a file list showing a folder with nothing to choose.
        browser_NoMatch:     string = "Nothing matches"            // Sentence of a file list the typed words filtered empty.
        browser_Chosen:      string = "% chosen · %"               // Count and weight of the files a multiple box holds.
        browser_TipRecent:   string = "Recent Folders"             // Tooltip of the recent-folders button.
        browser_TipUp:       string = "Parent Folder"              // Tooltip of the parent-folder button.
        browser_FileName:    string = "File Name"                  // Name field label when picking a file.
        browser_Folders:     string = "Folders"                    // Type filter entry when picking a folder.
        browser_DateToday:   string = "Today · %"                  // Modification time of an entry changed today.
        browser_DateMonths:  string = "Jan;Feb;Mar;Apr;May;Jun;Jul;Aug;Sep;Oct;Nov;Dec"     // Twelve abbreviated month names, separated by semicolons.

        markdown_AlertNote:       string = "Note"                                       // Title of a Markdown [!NOTE] alert.
        markdown_AlertTip:        string = "Tip"                                        // Title of a Markdown [!TIP] alert.
        markdown_AlertImportant:  string = "Important"                                  // Title of a Markdown [!IMPORTANT] alert.
        markdown_AlertWarning:    string = "Warning"                                    // Title of a Markdown [!WARNING] alert.
        markdown_AlertCaution:    string = "Caution"                                    // Title of a Markdown [!CAUTION] alert.
        markdown_EmptyDocument:   string = "This Markdown document is empty."           // Placeholder paragraph of an empty document.
        markdown_LoadFailed:      string = "Unable to read this Markdown document."     // Document body shown when loading stops.
        markdown_ReadFailed:      string = "Markdown source could not be read"          // Fallback load-failure reason.
        markdown_NotUtf8:         string = "Markdown source contains a zero byte and is not supported UTF-8 text"     // Load-failure reason for binary input.
        markdown_SourceByteRange: string = "Source bytes % – %"                         // Source interval behind a loaded selection.

        // Context-menu vocabulary shared by every text-bearing view: editors, the HTML and PDF
        // viewers, and any control offering its selection to the clipboard.
        edit_Cut:                string = "Cut"                                   // Move the selection to the clipboard.
        edit_Copy:               string = "Copy"                                  // Copy the selection to the clipboard.
        edit_Paste:              string = "Paste"                                 // Insert the clipboard at the caret.
        edit_SelectAll:          string = "Select All"                            // Extend the selection to the whole content.
        edit_SelectLoadedText:   string = "Select Loaded Text"                    // Select the loaded span of a streamed document.
        edit_CopyLoadedText:     string = "Copy Loaded Text"                      // Copy only the loaded span of a streamed document.
        edit_SelectedLoadedText: string = "Only the loaded text is selected."     // Notice when Select All could select only a loaded span.
        edit_CopyingLoadedText:  string = "Copying only the loaded text."         // Notice before a partial selection reaches the clipboard.
        edit_LoadedByteRange:    string = "Bytes % – %"                           // First and last bytes of a loaded span, both included.

        pdf_CopyLinkAddress:     string = "Copy Link Address"                 // Copy an authored PDF address without opening it.
        pdf_CopyRegionImage:     string = "Copy Region as Image"              // Enters the PDF rectangle selection mode.
        pdf_RegionCopyHint:      string = "Drag to select part of a page"     // Instruction when PDF rectangle selection begins.
        pdf_RegionCopied:        string = "Region copied as an image"         // Confirms the selected PDF pixels reached the clipboard.
        pdf_RegionCopyFailed:    string = "Could not copy the region"         // The PDF pixels could not be rendered or published.
        pdf_OmissionUnsupported: string = "Not supported by this viewer"      // Tooltip for an omitted construct without a decoder.
        pdf_OmissionDamaged:     string = "Damaged or unreadable"             // Tooltip for an omitted construct with damaged data.

        prop_Copy:             string = "Copy"                              // Copy the value of a property.
        prop_Paste:            string = "Paste"                             // Paste into a property.
        prop_NothingToPaste:   string = "Nothing to paste"                  // Why Paste cannot run: the clipboard holds no value for the field.
        prop_ResetDefault:     string = "Reset to Default"                  // Restore the default value of a property.
        prop_MoveUp:           string = "Move Up"                           // Move a list element up.
        prop_MoveDown:         string = "Move Down"                         // Move a list element down.
        prop_Remove:           string = "Remove"                            // Remove a list element.
        prop_RemoveAll:        string = "Remove All"                        // Remove every list element.
        prop_ConfirmRemove:    string = "This will remove the element"      // Confirmation before removing one element.
        prop_ConfirmRemoveAll: string = "This will remove all elements"     // Confirmation before clearing a list.
        prop_Search:           string = "Search"                            // Placeholder of the property search box.
        prop_All:              string = "All"                               // Tab showing every category.
        prop_ViewOptions:      string = "Property View Options"             // Tooltip of property view commands.
        prop_ExpandAll:        string = "Expand All"                        // Expand every property group.
        prop_CollapseAll:      string = "Collapse All"                      // Collapse every property group.
        prop_ExpandModified:   string = "Expand Modified"                   // Expand groups containing modified fields.
        prop_ShowModifiedOnly: string = "Show Modified Only"                // Restrict a property view to changed fields.
        prop_Presentation:     string = "Presentation"                      // Label of the ways a property view can be shown.
        prop_ResultOne:        string = "% result"                          // Reading of a property search that found one field.
        prop_ResultMany:       string = "% results"                         // Reading of a property search that found none or several fields.
        prop_KindList:         string = "List"                              // Property view as names stacked above their editors.
        prop_KindGrid:         string = "Grid"                              // Property view as a column of names and a column of values.
        prop_KindCondensed:    string = "Condensed"                         // Property view as a dense table of thin rows.
        prop_KindPanel:        string = "Panel"                             // Property view as full-width self-labelled controls.
        prop_MixedValues:      string = "Mixed values"                      // Placeholder of a field whose value differs across the selected objects.
        prop_Expand:           string = "Expand"                            // Open a folded property group.
        prop_Collapse:         string = "Collapse"                          // Fold an open property group.
        prop_TurnOn:           string = "Turn On"                           // Switch a property group on through its enabled flag.
        prop_TurnOff:          string = "Turn Off"                          // Switch a property group off through its enabled flag.
        prop_GroupOff:         string = "Off"                               // Summary of a group whose enabled switch is off.
        prop_GroupSettingOne:  string = "% setting"                         // Summary of a folded group holding one setting.
        prop_GroupSettingMany: string = "% settings"                        // Summary of a folded group holding several settings.
        prop_GroupChangedOne:  string = "% changed"                         // Summary of a folded group with one setting changed from its default.
        prop_GroupChangedMany: string = "% changed"                         // Summary of a folded group with several settings changed from their defaults.

        // Wording of the [[Gui.ApplicationOptions]] rows a property grid generates from
        // reflection. An attribute value is a compile-time constant, so the declared English is
        // the key [[Gui.Properties.resolveText]] looks up; keep both sides in step.
        prop_CategoryDebug:       string = "Debug"     // Category of the development diagnostics.
        prop_ShowClipRect:        string = "Show Clip Rect"                                                   // Label of [[Gui.ApplicationOptions.showClipRect]].
        prop_ShowClipRectDesc:    string = "Display an overlay of the current drawing clipping rectangle"     // Description of [[Gui.ApplicationOptions.showClipRect]].
        prop_ShowLayoutRects:     string = "Show Layout Rects"                                                // Label of [[Gui.ApplicationOptions.showLayoutRects]].
        prop_ShowLayoutRectsDesc: string = "Display layout rectangles computed by layout controls"            // Description of [[Gui.ApplicationOptions.showLayoutRects]].
        prop_ShowFocusRings:      string = "Show Focus Rings"                                                 // Label of [[Gui.ApplicationOptions.showFocusRings]].
        prop_ShowFocusRingsDesc:  string = "Draw the keyboard-focus ring on every control that can take the keyboard"     // Description of [[Gui.ApplicationOptions.showFocusRings]].
        prop_DumpLayoutTree:      string = "Dump Layout Tree"                                                 // Label of [[Gui.ApplicationOptions.dumpLayoutTree]].
        prop_DumpLayoutTreeDesc:  string = "Enable layout tree dumps from debug tooling"                      // Description of [[Gui.ApplicationOptions.dumpLayoutTree]].
    }
}

private const FrenchStringsName = "lang/fr/gui.tweak"
private const FrenchStrings     = #include(FrenchStringsName)

private var g_Strings: TextTable!{Strings}

// Returns the visible strings of the GUI module in the active language.
//
// The strings that are returned never change nor end: a language that is applied later has its own.
func strings()->*const Strings => g_Strings.values()

// The visible strings of a module or an application, in the active language.
//
// `T` is a struct of `string` fields, whose declared values are the reference wording. A language that is applied
// replaces all the strings at once, and leaves the former ones as they are. So what [[Gui.TextTable.values]] returns stays valid
// until the end of the program, and any thread can read it. Read it again after a change of language.
//
// ```swag
// private var g_Texts: Gui.TextTable!{Texts}
// func texts()->*const Texts => g_Texts.values()
// ```
struct TextTable!{T}
{
    private current: Swag.AtomicValue!{u64}     // Address of the translated strings, or zero for the declared ones.
}

impl TextTable
{
    private const Declared = T{}

    // Returns the strings of the active language.
    mtd const values()->*const T
        where result from nothing
    {
        let address = .current.load()
        #[Swag.Trusted("The addresses come from 'translatedValues' alone, for this type, and nothing changes nor releases what it makes")]
        {
            return address != 0 ? unwrap cast(maybe *const T, address) : ref Declared
        }
    }
}

// One language the interface can present.
//
// `en` is registered by the GUI module itself and always available: it names the
// reference wording declared by the string tables, so it needs no resource. Every other
// language is a tag whose tables are read from `lang/<tag>/<file>.tweak`.
struct Language
{
    public
    {
        tag:        String     // Short language tag, `"en"` or `"fr"`.
        nativeName: String     // Name of the language written in that language, never translated.
        builtin:    bool       // Whether the tag names the declared reference strings instead of a resource.
    }
}

// One registered string table of a module or an application.
private struct StringTable
{
    type:    typeinfo = Strings     // Reflected type of the strings.
    #[Swag.View]
    current: maybe *Swag.AtomicValue!{u64}     // Address of the strings in use, in the table that was registered.
    file:    String     // Base name of the per-language resource.
}

private struct LocalizationState
{
    tables:    Array!{StringTable}     // Registered tables, applied in registration order.
    languages: Array!{Language}        // Presentable languages, `ReferenceLanguage` first.
    language:  String     // Active tag; empty means the reference `"en"`.

    // Bundle the active language was applied from, borrowed for as long as it stays active.
    // A table registered after the switch is translated from it, which is what makes a
    // shared library loaded on demand arrive in the language already on screen.
    #[Swag.View]
    resources: maybe *const Resources.Bundle
}

private var g_Localization: LocalizationState

// Registers a string table so that a change of language replaces its strings.
//
// `table` is borrowed for the whole program: a global of the module or the application
// that owns it, or of a shared library that is never unloaded, since a registration
// cannot be withdrawn. `file` names the per-language resource, resolved as
// `lang/<tag>/<file>.tweak`. Registering the same table again is a no-op.
//
// The table is translated on the spot when a language is already active, so a table that
// arrives with a library loaded on demand shows the language already on screen rather
// than waiting for the next switch. Add its resource to the bundle first. GUI thread only.
func registerStrings!{T}(table: *TextTable!{T}, file: string)
{
    #static if not Reflection.isStruct(T)
    {
        #error("a string table must be a struct of 'string' fields")
    }

    registerTable(#typeof(T), ref table.current, file)
}

internal func registerTable(type: typeinfo, current: *Swag.AtomicValue!{u64}, file: string)
{
    Swag.assert(Reflection.isStruct(type), "a string table must be a struct of 'string' fields")

    let state = ref g_Localization
    for ref existing in state.tables where existing.current == current
    {
        return
    }

    state.tables.add(StringTable{type, current, file})

    // A table joining an already-translated program takes the active language now. A file it
    // has no translation for, or one a disk override left malformed, leaves it on its
    // reference wording — the same outcome [[Gui.applyLanguage]] gives an untranslated table.
    if state.language.isEmpty() or not state.resources
    {
        return
    }

    let address = catch translatedValues(state.tables.backPtr(), state.resources, state.language.toString())
    {
        return
    }
    current.store(address)
}

// Returns the active language tag, `"en"` by default.
//
// The value is borrowed and stays valid until the next language switch.
func activeLanguage()->string => g_Localization.language.isEmpty() ? ReferenceLanguage : g_Localization.language.toString()

// Tag of the reference wording declared by the string tables.
const ReferenceLanguage = "en"

// Seeds the registry with the reference language on its first use.
//
// Doing it here rather than at module setup keeps [[Gui.ReferenceLanguage]] first in the
// list whoever registers first, and keeps it presentable to a program that never creates
// a surface.
private func ensureReferenceLanguage()
{
    let registry = ref g_Localization.languages
    if registry.isEmpty()
    {
        registry.add(Language{String.from(ReferenceLanguage), String.from("English"), true})
    }
}

// Registers a language the interface can present.
//
// `tag` is a short language tag such as `"fr"`, and `nativeName` is the name of the
// language written in that language, because a picker lists it beside the others rather
// than inside a translated sentence. Registering a tag again replaces its name.
// [[Gui.ReferenceLanguage]] is always registered and always comes first. A module or an
// application registers its own tag next to the resources that carry it. GUI thread only.
func registerLanguage(tag, nativeName: string)
{
    Swag.assert(tag.count != 0, "empty language tag")

    ensureReferenceLanguage()
    for ref existing in g_Localization.languages where existing.tag == tag
    {
        existing.nativeName = nativeName
        return
    }

    g_Localization.languages.add(Language{String.from(tag), String.from(nativeName), false})
}

// Returns the registered languages, [[Gui.ReferenceLanguage]] first.
//
// The elements are borrowed and stay valid until the next registration.
func languages()->[..] const Language
{
    ensureReferenceLanguage()
    return g_Localization.languages.toSlice()
}

// Returns the registered language named by `tag`, or `null` when no language carries it.
func findLanguage(tag: string)->maybe *const Language
{
    ensureReferenceLanguage()
    for ref one in g_Localization.languages where one.tag == tag
    {
        return one
    }

    return null
}

// Returns the registered tag that best matches the language of the user account.
//
// The locale reported by [[Core.Env.userLocaleName]] is a full name such as `fr-FR`, so
// the primary language subtag decides: `fr-CA` selects a registered `fr`. Falls back to
// [[Gui.ReferenceLanguage]] when nothing matches, which is why an application can apply
// the result without handling a miss.
func systemLanguage()->string
{
    let locale  = Env.userLocaleName()
    let primary = Tokenize.sliceToDelimiter(locale.toString(), '-', includeDelimiter: false)
    let found   = findLanguage(primary)
    return found ? found.tag.toString() : ReferenceLanguage
}

// Applies the language `tag` to every registered string table.
//
// [[Gui.ReferenceLanguage]] gives the declared reference strings back. For any other tag, each table gets
// new strings, decoded from its `lang/<tag>/<file>.tweak` resource in `resources`; a table without a file for
// that tag has its reference strings.
//
// Fails without touching any table when the tag is not registered through
// [[Gui.registerLanguage]], when no registered table has a file for it, so a mistyped
// tag cannot present itself as applied, or when a file is malformed.
//
// The strings of each language that is applied stay in memory until the end of the program, since a thread can still read them.
//
// `resources` is remembered while the tag stays active, so a table registered later is
// translated from the same bundle instead of waiting for the next switch. Prefer
// [[Gui.Application.setLanguage]], which also notifies every surface. GUI thread only.
func applyLanguage(resources: *const Resources.Bundle, tag: string) fail
{
    Swag.assert(tag.count != 0, "empty language tag")

    let state = ref g_Localization
    if not findLanguage(tag)
    {
        fail BadParameterError{Errors.mkString(Format.toString("language [[%]] is not registered", tag))}
    }

    if tag != ReferenceLanguage
    {
        var anyFound = false
        for ref table in state.tables where resources.has(langResourceName(tag, table.file).toString())
        {
            anyFound = true
        }

        if not anyFound
        {
            fail FileNotFoundError{fileName: Errors.mkString(tag)}
        }
    }

    // Every file is read before the first table changes.
    var addresses: Array!{u64}
    addresses.reserve(state.tables.count)
    for ref table in state.tables
    {
        addresses.add(try translatedValues(table, resources, tag))
    }

    for ref table, i in state.tables
    {
        table.current!.store(addresses[i])
    }

    state.language  = tag
    state.resources = resources
}

// Returns the address of new strings for a table in the language `tag`, which stay until the end of the program. Returns zero
// when the table has its reference strings in this language.
private func translatedValues(table: *const StringTable, resources: *const Resources.Bundle, tag: string)->u64 fail
{
    let resName = langResourceName(tag, table.file)
    if tag == ReferenceLanguage or not resources.has(resName.toString())
    {
        return 0
    }

    let bytes      = try resources.load(resName.toString())
    let structType = assume cast(*const Swag.TypeInfoStruct, table.type)
    let size       = cast(u64, structType.sizeof)

    // The allocator of the caller can end before the program.
    Memory.withAllocator(Swag.getContext().defaultAllocator)
    {
        let data = Memory.alloc(size)
        defer #fail Memory.free(data, size)
        Memory.clear(data, size)
        resetFields(structType, data)

        // The fields view the text that the file keeps.
        let translation = Memory.new!{File.TweakFile}()
        defer #fail Memory.delete(translation)
        translation.registerFolder(table.type, data)
        try translation.parse(cast(string, bytes.toSlice()))
        return cast(u64, data)
    }
}

// Decodes `content` against the string table type `T` without touching any live table.
//
// Intended for a `#run` block. Invalid entries raise [[Core.Errors.SyntaxError]] with the
// faulty line. With `requireComplete`, an omitted `string` field also raises a syntax error
// naming the missing key. By default, the language file may override only selected fields.
func validateStrings!{T}(content: string, requireComplete = false) fail
{
    try validateStrings(#typeof(T), content, requireComplete)
}

// Decodes `content` against a reflected string table type; prefer the typed overload.
func validateStrings(type: typeinfo, content: string, requireComplete = false) fail
{
    Swag.assert(Reflection.isStruct(type), "a string table must be a struct of 'string' fields")

    // The content is decoded onto a scratch table that nothing else sees.
    let structType = assume cast(*const Swag.TypeInfoStruct, type)
    let size       = cast(u64, structType.sizeof)
    let scratch    = Memory.alloc(size)
    Memory.clear(scratch, size)
    resetFields(structType, scratch)
    defer
    {
        if structType.opDrop != null
        {
            structType.opDrop(scratch)
        }

        Memory.free(scratch, size)
    }

    var tweak: File.TweakFile
    tweak.registerFolder(type, scratch)
    try tweak.parse(content)
    if not requireComplete
    {
        return
    }

    for field in structType.fields where Reflection.isString(field.pointedType()) and not tweak.assigned.contains(cast([*] u8, scratch) + field.offset)
    {
        fail SyntaxError{Errors.mkString(Format.toString("missing string key [[%]] in the translation for [[%]]", field.name(), type.name))}
    }
}

// Registers the GUI string table, the languages it ships, and its embedded translations.
internal func registerDefaultStrings(bundle: *Resources.Bundle)
    where ends bundle.embedded
{
    registerLanguage("fr", "Français")
    registerStrings!{Strings}(ref g_Strings, "gui")
    bundle.addEmbedded(FrenchStringsName, FrenchStrings)
}

// Returns the resource name of the `tag` translation of the table stored in `file`.
private func langResourceName(tag: string, file: String)->String => Format.toString("lang/%/%.tweak", tag, file.toString())

// Drops the fields of the table at `data`, then restores their declared values.
private func resetFields(structType: *const Swag.TypeInfoStruct, data: *void)
{
    if structType.opDrop != null
    {
        structType.opDrop(data)
    }

    if structType.opInit != null
    {
        structType.opInit(data)
    }
    else
    {
        Memory.clear(data, cast(u64, structType.sizeof))
    }
}

// Build-time validation of the embedded translations: a mistyped key in a language
// file is a compile error with its line number, not a runtime fallback.
#run
{
    expect validateStrings!{Strings}(cast(string, FrenchStrings))
}
