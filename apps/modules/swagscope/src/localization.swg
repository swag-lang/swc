#global public

using Core, Gui

// Visible strings of Swag Scope.
//
// The name of the application is a proper name and the name of an encoding is its standard
// spelling, so neither is translated wherever it appears inside one of these sentences.
struct AppStrings
{
    location_Volume:            string = "Volume"     // Label of the volume picker.
    location_PathHint:          string = "Enter a folder or volume path."
    help_ExploreContents:       string = "Show what the file holds, such as icons, pictures or attachments, as files to open."
    help_ReadDocument:          string = "Go back to reading the document whose contents are shown."
    help_LinkBack:              string = "Return to the place left in this document, then to the document a link came from."
    help_LinkForward:           string = "Go again to the place or the document the last return left."
    help_ReturnToExplorer:      string = "Show the folder in Explorer again and restore the previous listing when available."
    tab_New:                    string = "New Tab"
    tab_NewGrid:                string = "New Grid Tab"
    tab_OpenFile:               string = "Open File in New Tab…"
    tab_OpenFolder:             string = "Open Folder in New Tab…"
    tab_OpenItem:               string = "Open in New Tab"
    tab_Close:                  string = "Close Tab"
    tab_CloseOthers:            string = "Close Other Tabs"
    tab_CloseAll:               string = "Close All Tabs"
    scene_Scenes:               string = "Tabs · %"
    scene_SceneList:            string = "Tabs"
    scene_Current:              string = "current tab"
    scene_SwitchNext:           string = "next"                // What Ctrl Tab does while the list of views is open.
    scene_SwitchPrevious:       string = "previous"            // What Ctrl Shift Tab does there.
    scene_SwitchOpen:           string = "release to open"     // What letting go of Ctrl does there.
    scene_Files:                string = "% Files"
    scene_Videos:               string = "% Videos"
    scene_Layout:               string = "Layout"
    scene_Panes:                string = "Panes"
    scene_Single:               string = "Single"
    scene_SideBySide:           string = "Side by Side"
    scene_Columns3:             string = "3 Columns"
    scene_ExplorerSetups:       string = "Explorer Layouts"
    scene_ExplorerFile:         string = "Folder / File"
    scene_ExplorerExplorerFile: string = "Folder / Folder / File"
    scene_ExplorerPane:         string = "Linked Viewer"
    scene_PaneForm:             string = "Pane Form"
    scene_FormTree:             string = "Tree"
    scene_FormFolder:           string = "Folder"
    scene_FormFile:             string = "File"
    scene_Following:            string = "Follow %"                   // Menu choice; the pane is one of the names below.
    scene_SourceLeft:           string = "the pane on the left"
    scene_SourceRight:          string = "the pane on the right"
    scene_SourceAbove:          string = "the pane above"
    scene_SourceBelow:          string = "the pane below"
    scene_SourceNumber:         string = "pane %"                     // A pane further away, numbered from the top left.
    scene_AddLeft:              string = "On the Left"
    scene_AddRight:             string = "On the Right"
    scene_ViewRecommended:      string = "Recommended for this file"
    scene_ViewBytes:            string = "Bytes and structure"
    scene_ViewRaw:              string = "Raw content"
    scene_ViewArchive:          string = "Files held inside"
    scene_ViewComic:            string = "Pages in reading order"
    scene_ViewDocument:         string = "Formatted document"
    scene_ViewPdf:              string = "Pages as laid out"
    scene_ViewBook:             string = "Book, chapter by chapter"
    scene_ViewFont:             string = "Specimen of its glyphs"
    scene_ViewPage:             string = "Rendered page"
    scene_ViewMarkdown:         string = "Formatted text"
    scene_ViewNotebook:         string = "Cells and their outputs"
    scene_ViewPicture:          string = "The picture itself"
    scene_ViewFilm:             string = "Film and its tracks"
    scene_ViewSound:            string = "Waveform and playback"
    scene_ViewMidi:             string = "Notes and instruments"
    scene_ViewModel:            string = "Scene in three dimensions"
    scene_ViewSheets:           string = "Sheets and cells"
    scene_ViewTable:            string = "Rows and columns"
    scene_ViewSlides:           string = "Slide by slide"
    scene_ViewDrawing:          string = "Drawing pages"
    scene_ViewShortcut:         string = "Where the link points"
    scene_ViewCaptions:         string = "Timed lines"
    scene_ViewTrace:            string = "Timeline of events"
    scene_PaneAdd:              string = "Add Pane"
    scene_PaneMenu:             string = "Pane Menu"
    scene_DocumentThemeShort:   string = "Document"
    scene_WindowMenu:           string = "Window Menu"
    scene_PaneFollow:           string = "Follow Pane"
    scene_PaneOpen:             string = "Open in Pane"
    scene_PaneListFolder:       string = "List Folder"
    scene_PaneLink:             string = "Link this pane"
    scene_PaneUnlink:           string = "Follows %. Click to cut the link."
    drop_TreeRoot:              string = "Open Folder in Tree"
    drop_ShowInTree:            string = "Show in Tree"
    drop_ShowInFolder:          string = "Show in Its Folder"
    drop_ListContents:          string = "List Contents"
    drop_OpenFile:              string = "Open File"
    drop_NewLeft:               string = "New Pane Left"
    drop_NewRight:              string = "New Pane Right"
    drop_NewBelow:              string = "New Pane Below"
    help_PaneSetKind:           string = "Show the pane as a tree, a folder listing or a file."
    help_PaneAdd:               string = "Open a pane on the left or right of this one."
    help_PaneFollow:            string = "Make this pane show what another pane chooses."
    help_PaneOpen:              string = "Open a file or folder in this pane, beside it or in a new tab."
    scene_LinkedExplorer:       string = "Linked Explorer"
    scene_Stacked:              string = "Stacked"
    scene_Grid2:                string = "Grid 2 × 2"
    scene_Grid3:                string = "Grid 3 × 3"
    scene_Grid4:                string = "Grid 4 × 4"
    scene_Auto:                 string = "Automatic Grid"
    scene_OpenBeside:           string = "Open Beside…"
    scene_OpenGrid:             string = "Open Files in a Grid…"
    scene_CompareWith:          string = "Compare With…"
    scene_Compare:              string = "Compare"
    scene_CloseView:            string = "Close View"
    scene_Maximize:             string = "Maximize View"
    scene_RestoreLayout:        string = "Restore Layout"
    scene_Equalize:             string = "Equalize Grid Cells"
    scene_SwapLeft:             string = "Swap View Left"
    scene_SwapRight:            string = "Swap View Right"
    scene_SwapUp:               string = "Swap View Up"
    scene_SwapDown:             string = "Swap View Down"
    scene_Curtain:              string = "Curtain"
    scene_OnionSkin:            string = "Onion Skin"
    scene_Difference:           string = "Difference"
    scene_Flip:                 string = "Flip"
    scene_DifferenceSizes:      string = "Sizes differ: % × %, % × %"
    scene_DifferenceTooLarge:   string = "This computer has not enough memory to subtract pictures of % × %"
    scene_DifferenceUnreadable: string = "The renderer could not read the pictures back"
    scene_Identical:            string = "Identical"
    scene_ChangeCount:          string = "% / % Differences"
    scene_LineCount:            string = "% lines"
    scene_NextDifference:       string = "Next Difference"
    scene_PreviousDifference:   string = "Previous Difference"
    scene_IgnoreWhitespace:     string = "Ignore Whitespace"
    scene_IgnoreCase:           string = "Ignore Case"
    scene_IgnoreEndings:        string = "Ignore Line Endings"
    scene_Unified:              string = "Unified View"
    scene_Swap:                 string = "Swap Sides"
    scene_Fit:                  string = "Fit"
    scene_Pixels:               string = "Pixel for Pixel"
    scene_ZoomIn:               string = "Zoom In"
    scene_ZoomOut:              string = "Zoom Out"
    scene_LoadingComparison:    string = "Comparing files"
    scene_Links:                string = "Playback Links"
    scene_Linked:               string = "Linked"
    scene_LinkExplorer:         string = "Link Explorer to Content"
    scene_LinkTime:             string = "Time"
    scene_LinkPlayback:         string = "Playback"
    scene_LinkFraming:          string = "Framing"
    scene_LinkScroll:           string = "Scroll"
    scene_Absolute:             string = "Absolute"
    scene_Relative:             string = "Relative"
    scene_Leader:               string = "Leader"
    scene_AtEnd:                string = "At End"
    scene_Shortest:             string = "Stop with Shortest"
    scene_Independent:          string = "Follow Each View's Play Mode"
    scene_LoopLeader:           string = "Loop on Leader"
    scene_AlignHere:            string = "Align Here"
    scene_AlignSound:           string = "Align on Sound"
    scene_Solo:                 string = "Solo Active View"
    scene_Behind:               string = "Behind"
    scene_Play:                 string = "Play All"
    scene_Pause:                string = "Pause All"
    scene_Stop:                 string = "Stop All"
    scene_Transport:            string = "Group Playback"
    scene_Controls:             string = "Grid Controls"
    scene_ViewLinks:            string = "View Links"
    scene_PlayModeAll:          string = "Play Mode for All Views"
    scene_ComparisonSheet:      string = "File Comparison"
    scene_ComparisonFacts:      string = "% differences out of %"
    scene_Different:            string = "Different"
    scene_HintReturn:           string = "back to the layout"
    scene_HintNavigate:         string = "neighbouring view"
    scene_ViewLimit:            string = "A scene can hold up to 16 views."
    scene_TabLimit:             string = "The window can hold up to 32 scenes."
    scene_AlignFailed:          string = "The recordings could not be aligned from their sound."

    // Alternative phrases for command discovery; semicolons separate complete phrases.
    search_Back:       string = "go back;previous document;return;navigation history"
    search_Forward:    string = "go forward;next document;navigation history"
    search_Open:       string = "open movie;open video;open image"
    search_Browse:     string = "browse library;browse folder;media library"
    search_FullScreen: string = "cinema;fullscreen"

    explore_Folders:               string = "Subfolders"                      // Sidebar navigation through the current location.
    explore_Back:                  string = "Back"                            // Exploration control or status.
    explore_Forward:               string = "Forward"                         // Exploration control or status.
    explore_Up:                    string = "Parent Folder"                   // Exploration control or status.
    explore_Refresh:               string = "Refresh"                         // Exploration control or status.
    explore_ClearingCaches:        string = "Clearing caches…"                // Status while cached previews are being removed.
    explore_CachesCleared:         string = "Caches cleared."                 // Result of clearing Scope's previews and media lookups.
    explore_CacheClearFailed:      string = "Could not clear caches."         // Failure while removing cached previews.
    explore_ReadMode:              string = "Show Listing Mode"               // Title of the listing mode status command.
    explore_Auto:                  string = "Auto"                            // Chooses a view from the folder contents and the width of its cell.
    explore_Details:               string = "Details"                         // Exploration control or status.
    explore_Small:                 string = "Small thumbnails"                // Exploration control or status.
    explore_Medium:                string = "Medium thumbnails"               // Exploration control or status.
    explore_Large:                 string = "Large thumbnails"                // Exploration control or status.
    explore_Name:                  string = "Name"                            // Exploration control or status.
    explore_Type:                  string = "Type"                            // Exploration control or status.
    explore_Size:                  string = "Size"                            // Exploration control or status.
    explore_Modified:              string = "Modified"                        // Exploration control or status.
    explore_DateMonths:            string = "Jan;Feb;Mar;Apr;May;Jun;Jul;Aug;Sep;Oct;Nov;Dec"     // Short month names used in explorer dates.
    explore_DateSameYear:          string = "% · %"                           // Date and time earlier this year.
    explore_DateOtherYear:         string = "% %"                             // Date from an earlier year; date, then year.
    explore_DateYesterday:         string = "Yesterday · %"                   // Time of a file changed the day before.
    explore_DateWeekdays:          string = "Sun;Mon;Tue;Wed;Thu;Fri;Sat"     // Short day names of the past week, Sunday first.
    explore_JumpToName:            string = "Jump to Name"                    // Title of the command going to an item by the start of its name.
    explore_ReadGroups:            string = "Show Listing Groups"             // Title of the listing groups status command.
    explore_GroupToday:            string = "Today"                           // Group of a listing sorted by date.
    explore_GroupYesterday:        string = "Yesterday"                       // Group of a listing sorted by date.
    explore_GroupLastDays:         string = "Last 7 days"                     // Group of a listing sorted by date, before yesterday.
    explore_GroupFuture:           string = "After today"                     // Group of files dated later than the clock.
    explore_GroupNoDate:           string = "No date"                         // Group of files whose date is unknown.
    explore_GroupMonths:           string = "January;February;March;April;May;June;July;August;September;October;November;December"     // Full month names heading older files.
    explore_GroupNoExtension:      string = "No extension"                    // Group of a listing sorted by type.
    explore_GroupSizeEmpty:        string = "Empty"                           // Group of a listing sorted by size.
    explore_GroupSizeUnder:        string = "Under %"                         // Group of a listing sorted by size.
    explore_GroupSizeRange:        string = "% to %"                          // Group of a listing sorted by size.
    explore_GroupSizeOver:         string = "% and over"                      // Group of a listing sorted by size.
    explore_FilterByType:          string = "Filter by Type"                  // Tooltip of the file-kind menu in the explorer.
    explore_ListingOptions:        string = "Folder options"
    explore_View:                  string = "Choose View"     // Tooltip of the view choice in the window title bar.
    explore_FolderTree:            string = "Left Pane"
    explore_CollapseAll:           string = "Collapse All"                 // Command closing every open folder of the tree.
    explore_TreeFiles:             string = "Files in Tree"                // Command listing or hiding the files of the tree.
    explore_OneFolder:             string = "1 folder"                     // Foot of a tree that lists one folder.
    explore_FolderCount:           string = "% folders"                    // Foot of a tree: how many folders it lists.
    explore_ToggleSection:         string = "Fold or Unfold a Section"     // Command hiding or showing the rows of one section of the tree.
    explore_MovePinUp:             string = "Move Up"                      // Moves a pinned folder before the one above it.
    explore_MovePinDown:           string = "Move Down"                    // Moves a pinned folder after the one below it.
    explore_MovePinTo:             string = "Move a Pinned Folder"         // Command giving a pinned folder another place among the pins.
    explore_DriveSpace:            string = "% free of %"                  // Tooltip of a drive: its free space, then its size.
    explore_ReadFolderTree:        string = "Read Left Pane State"
    explore_FolderUnreadable:      string = "Can't be read. Retry?"     // Row under a folder of the tree; choosing it reads the folder again.
    explore_TreeMode:              string = "Tree View"
    explore_FlatMode:              string = "Flat View"
    explore_Organization:          string = "Arrange Thumbnails"     // Tooltip of the thumbnail arrangement choice.
    explore_ShowTileCaption:       string = "Show thumbnail captions"
    explore_Columns:               string = "Columns"                            // Group of the columns the Details listing can show.
    explore_SectionLayout:         string = "Presentation"                       // Heading of the view options that shape the listing.
    explore_SectionShown:          string = "Shown Items"                        // Heading of the view options that choose what is listed.
    explore_SectionFolder:         string = "This Folder"                        // Heading of the view options that act on the folder.
    explore_FitColumns:            string = "Fit to Width"                       // Command resizing the Details columns to fill the page.
    explore_ResetColumns:          string = "Reset Columns"                      // Command giving the Details listing its default columns back.
    explore_MoveColumn:            string = "Move Column"                        // Command putting one column of the Details listing elsewhere.
    help_ExploreMoveColumn:        string = "Move a column of the Details listing."
    explore_Created:               string = "Created"                            // Details column: when the file was created.
    explore_Accessed:              string = "Accessed"                           // Details column: when the file was last read.
    explore_Attributes:            string = "Attributes"                         // Details column: the file system attributes of the file.
    explore_Dimensions:            string = "Dimensions"                         // Details column: the width and height of a picture.
    explore_LinesColumn:           string = "Lines"                              // Details column: the number of lines of a text or code file.
    explore_ArtworkSection:        string = "Artwork"                            // View-menu label of the media illustration source choice.
    explore_FilterAll:             string = "All items"                          // Explorer file-kind filter.
    explore_FilterVideos:          string = "Videos"                             // Explorer file-kind filter.
    explore_FilterImages:          string = "Images"                             // Explorer file-kind filter.
    explore_FilterAudio:           string = "Audio"                              // Explorer file-kind filter.
    explore_FilterDocuments:       string = "Documents"                          // Explorer file-kind filter.
    explore_FilterSubtitles:       string = "Subtitles"                          // Explorer file-kind filter.
    explore_FilterArchives:        string = "Archives"                           // Explorer file-kind filter.
    explore_FilterFolders:         string = "Folders"                            // Explorer file-kind filter.
    explore_FilterCount:           string = "% filters"                          // Count of active file-kind filters.
    explore_FilterSyntax:          string = "Combine words, a|b, !excluded, \"exact phrase\", or *.pdf. Add ext:pdf, size:>=1MB, or modified:>=2024-01-01. Sizes use binary KB, MB, GB, and TB."     // File facts accepted by the Explorer filter field.
    explore_FilterSyntaxError:     string = "Use ext:pdf, size:>=1MB, or modified:>=2024-01-01."     // Invalid file-fact filter syntax.
    explore_ActionFailed:          string = "Could not complete: %."             // A delegated desktop action failed.
    explore_PinFolder:             string = "Pin this folder"                    // Pins the current folder on the Scope home page.
    explore_UnpinFolder:           string = "Unpin this folder"                  // Removes the current folder from pinned places.
    explore_PinnedFolderLimit:     string = "Scope can pin up to % folders."     // Limit reached for pinned places.
    explore_SelectFile:            string = "Select a file to see its information."
    explore_FileProperties:        string = "File"              // Heading for local file properties.
    explore_Detection:             string = "Detection"         // Why this viewer was offered for the file.
    explore_DetectionName:         string = "File name · %"     // The registered file name that matched.
    explore_DetectionExtension:    string = "Extension · %"     // The registered extension that matched.
    explore_DetectionContent:      string = "File contents"     // A match in the beginning of the file.
    explore_DetectionFallback:     string = "Available for any file"     // A viewer with no format requirement.
    explore_MediaDetails:          string = "Media details"     // Heading for online media information.
    explore_Duration:              string = "Duration"
    explore_Released:              string = "Released"
    explore_Director:              string = "Director"
    explore_Cast:                  string = "Cast"
    explore_MovieGenre:            string = "Genre"
    explore_Synopsis:              string = "Synopsis"
    explore_Length:                string = "% h %"          // Length of a film under its poster: hours, then minutes.
    explore_Sources:               string = "Sources"        // Reading naming who provided what the sheet says of a film.
    explore_OnePage:               string = "1 page"         // Facts of a document of one page under its cell.
    explore_Pages:                 string = "% pages"        // Facts of a document under its cell: its pages.
    explore_Lines:                 string = "% lines"        // Facts of a text or code file under its cell: its lines.
    explore_Sections:              string = "% sections"     // Facts of a Markdown file under its cell: its sections.
    explore_Files:                 string = "% files"        // Facts of an archive under its cell: the files it holds.
    explore_OneSlide:              string = "1 slide"        // Facts of a presentation of one slide under its cell.
    explore_Slides:                string = "% slides"       // Facts of a presentation under its cell: its slides.
    explore_Cells:                 string = "% cells"        // Facts of a notebook under its cell: its cells.
    explore_ScoreTracks:           string = "% tracks"       // Facts of a MIDI score under its cell: its tracks.
    explore_MoreMembers:           string = "+ % more"       // Foot of the names an archive's specimen shows: how many it holds besides.
    explore_Albums:                string = "% albums"       // How many albums a music library holds.
    explore_Photos:                string = "% photos"       // How many pictures a folder of photographs holds.
    explore_Album:                 string = "Album"          // Kind of the folder an album page shows, before its year.
    explore_Tracks:                string = "% tracks"       // How many tracks an album holds.
    explore_Films:                 string = "% films"        // How many films a folder of films holds.
    explore_Play:                  string = "Play"           // Button playing an album from its first track.
    explore_Shuffle:               string = "Shuffle"        // Button playing an album in an order drawn by chance.
    explore_File:                  string = "File"           // Reading of the kind and weight of the file a film is in.
    explore_Artist:                string = "Artist"
    explore_AlbumArtist:           string = "Album artist"
    explore_FirstRelease:          string = "First release"
    explore_Source:                string = "Source"
    explore_FileTags:              string = "File tags"
    explore_ReadFailed:            string = "The folder could not be read."           // Heading above a folder-listing error.
    explore_ShowHidden:            string = "Show hidden items"
    explore_Renamed:               string = "Renamed to %"
    explore_Empty:                 string = "This folder is empty."                        // Exploration control or status.
    explore_NoContents:            string = "This file holds nothing to explore."     // Empty contents of a document.
    explore_NoMatches:             string = "No files match this filter."             // Empty filtered folder.
    explore_Location:              string = "Location"                                // Column naming the folder of a search result.
    explore_ThisFolder:            string = "This folder"                             // Location of a search result standing in the folder searched.
    explore_SearchFolder:          string = "Search This Folder"                      // The query filters the rows of the folder.
    explore_SearchBelow:           string = "Search Below"                            // The query looks through the subfolders too.
    explore_StopSearch:            string = "Stop Search"                             // Ends a search below the folder and keeps what it found.
    explore_Stop:                  string = "Stop"                                    // Foot link that ends a search below the folder.
    explore_ReadSearch:            string = "Show Search Progress"                    // Title of the search status command.
    explore_ShowInItsFolder:       string = "Show in Its Folder"                      // Leaves the results for the folder of the chosen one.
    explore_ClearFilters:          string = "Clear Filter"                            // Lifts the query and the kinds of file.
    explore_RemoveCriterion:       string = "Remove Criterion"                        // Lifts one criterion of the query.
    explore_HiddenItems:           string = "Hidden Items"                            // Lists hidden files and folders.
    explore_Searching:             string = "Searching…"                              // A search below the folder is running.
    explore_SearchStopped:         string = "Search stopped"                          // The reader ended the search early.
    explore_SearchLimited:         string = "Search limit reached"                    // The search ended at its bound of results or items read.
    explore_OneMatch:              string = "1 match"                                 // Count of search results.
    explore_Matches:               string = "% matches"                               // Count of search results.
    explore_NoMatchesBelow:        string = "No items match below this folder."       // Empty result of a search below the folder.
    explore_OnlyHidden:            string = "This folder only has hidden items."      // Folder whose items are all left out.
    explore_Skipped:               string = "% skipped"                               // Foot link to the places a search did not enter.
    explore_SkippedPlaces:         string = "Skipped Places"                          // Title of the places a search did not enter.
    explore_SkippedUnreadable:     string = "Unreadable"                              // Folders the system refused to list.
    explore_SkippedLinks:          string = "Links to folders"                        // Folder links are never followed.
    explore_SkippedMounts:         string = "Other volumes"                           // Volumes mounted below the folder are not entered.
    explore_SkippedHidden:         string = "Hidden folders"                          // Hidden folders are entered once hidden items are listed.
    explore_SkippedMore:           string = "And % more"                              // Skipped places the list does not name.
    explore_OneItem:               string = "1 item"                                  // Exploration control or status.
    explore_Count:                 string = "% items"                                 // Exploration control or status.
    explore_OfItems:               string = "% of % items"                            // Foot of a filtered listing: how many items pass, of how many the folder holds.
    explore_Selected:              string = "% selected"                              // Foot of a listing: how many items are chosen.
    explore_SelectedSize:          string = "% selected, %"                           // Foot of a listing: how many files are chosen and what they weigh.
    explore_OneSelected:           string = "1 selected"                              // Foot of a listing: one item is chosen.
    explore_FreeSpace:             string = "% free"                                  // Foot of a listing: the room left on the folder's volume.
    explore_OneSelectedSize:       string = "1 selected, %"                           // Foot of a listing: one file is chosen, and what it weighs.
    explore_FolderEmpty:           string = "empty"                                   // Inside the picture of a folder that holds nothing.
    explore_PreviewTooLarge:       string = "too large"                               // A file exceeds a thumbnail generation budget.
    explore_PreviewLimit:          string = "limit reached"                           // An archive cannot supply the preview within its extraction budget.
    explore_PreviewError:          string = "error"                                   // A thumbnail could not be decoded or drawn.
    size_Byte:                     string = "byte"                                    // Unit of a size of exactly one byte.
    size_Bytes:                    string = "bytes"                                   // Unit of a size counted in bytes.
    size_Kilo:                     string = "KB"                                      // Unit of a size counted in 1024 bytes.
    size_Mega:                     string = "MB"                                      // Unit of a size counted in 1024 kilobytes.
    size_Giga:                     string = "GB"                                      // Unit of a size counted in 1024 megabytes.
    size_Tera:                     string = "TB"                                      // Unit of a size counted in 1024 gigabytes.
    explore_ClearFilter:           string = "Clear this filter"                       // Tooltip of a chip standing for a filter of the listing.
    explore_ArchiveSummary:        string = "% · % compressed · % once extracted"     // Contents of an archive: its count, its packed and its extracted weight.
    explore_Compression:           string = "Compression"                             // Reading of how an archive member was packed.
    explore_Archive:               string = "Archive"                                 // Section of the sheet describing how an archive member is stored.
    explore_Compressed:            string = "Packed"                                  // Reading of what an archive member weighs in its archive.
    explore_Stored:                string = "Stored, not compressed"                  // Compression of an archive member kept as it was.
    explore_Deflated:              string = "Deflate"                                 // Compression of an archive member packed with Deflate.
    explore_OnlineOff:             string = "Online details are off."                 // Footnote of a film's sheet while online lookups are off.
    explore_TurnOn:                string = "Turn On"                                 // Link of that footnote, turning online movie lookups on.
    explore_Extracted:             string = "% files extracted"                       // Toast after an extraction from an archive.
    explore_ExtractedOne:          string = "1 file extracted"                        // Toast after extracting one file from an archive.
    explore_ExtractedKept:         string = "%, % already there kept"                 // Toast after an extraction that left files already in the folder as they were.
    explore_ExtractFailed:         string = "Not everything could be extracted"       // Toast when an extraction stopped on an error.
    explore_NotFound:              string = "Location not found"                      // Exploration control or status.
    explore_CopyLocation:          string = "Copy Current Location"                   // Copies the address shown above the listing.
    explore_OpenSystemFolder:      string = "Open in System File Manager"             // Opens a folder outside Scope.
    explore_RevealArchive:         string = "Show Archive in System File Manager"     // Selects the archive that contains a virtual item.
    explore_MediaOptions:          string = "Online Media Options"
    ui_GeneralOptions:             string = "General Options…"
    ui_GeneralOptionsTitle:        string = "Options"
    ui_SaveOptions:                string = "Save Options"
    options_OnlineMovieHelp:       string = "TMDB first, then Apple and Wikipedia."
    options_DocumentTheme:         string = "Document Theme"
    options_ReadingWidth:          string = "Reading Width"
    options_Zoom:                  string = "Zoom"
    options_PitchLabels:           string = "Pitch Labels"
    options_KeyboardWidth:         string = "Keyboard Width"
    options_KeySignatureHighlight: string = "Key Signature Highlight"
    options_FollowPlayback:        string = "Follow Playback"
    options_SubtitleFont:          string = "Subtitle Font"
    options_SubtitleSize:          string = "Subtitle Size"
    options_SubtitleEffect:        string = "Subtitle Effect"
    options_SubtitlePosition:      string = "Subtitle Position"
    options_SubtitleColor:         string = "Subtitle Color"
    options_SubtitleDelay:         string = "Subtitle Delay"
    options_MoviePattern:          string = "Movie Filename Pattern"
    options_MoviePatternHelp:      string = "Both movie rules must match. Empty accepts any filename."
    options_MovieDuration:         string = "Minimum Movie Duration"
    options_MovieDurationHelp:     string = "Shorter videos use local frames without catalog requests. Zero accepts any duration."
    ui_InvalidMoviePattern:        string = "Enter a valid regular expression for movie filenames."
    ui_PrivateVault:               string = "Private Swag Vault content"
    explore_FileStore:             string = "Swag File Store"
    explore_FileStoreMode:         string = "Browsing a Swag File Store"
    ui_TMDBCredentials:            string = "Configured TMDB Credentials"
    ui_ReplaceTMDBToken:           string = "Replace TMDB Read Access Token"
    ui_ReplaceTMDBKey:             string = "Replace TMDB API Key"
    ui_TMDBCredentialsHelp:        string = "Credential values are never shown. Enter a replacement below, or leave the fields empty to keep the current credentials."
    ui_TMDBCredentialHelp:         string = "Saved credentials are not shown. Enter a replacement, or leave empty to keep the current value."
    ui_TMDBBothConfigured:         string = "Read access token and API key configured"
    ui_TMDBTokenConfigured:        string = "Read access token configured"
    ui_TMDBKeyConfigured:          string = "API key configured"
    ui_TMDBNoneConfigured:         string = "No TMDB credentials configured"
    ui_TMDBClear:                  string = "Remove Saved TMDB Credentials"
    ui_TMDBClearHelp:              string = "The token and key are stored only in this computer's Swag Scope settings."
    ui_OnlineMusicHelp:            string = "MusicBrainz and Cover Art Archive do not need an API key."
    ui_InvalidTMDBToken:           string = "Enter a valid TMDB read access token."
    ui_InvalidTMDBKey:             string = "Enter a 32-character hexadecimal TMDB API key."
    ui_SaveMediaOptionsFailed:     string = "Could not save the online media options."
    explore_OnlineMovies:          string = "Use Online Movie Posters and Details"
    explore_ChooseMusic:           string = "Choose MusicBrainz Release Group ID…"
    explore_ChooseMusicHelp:       string = "Enter the release group ID from MusicBrainz. Leave empty to use automatic matching."
    explore_InvalidMusicId:        string = "Enter a valid MusicBrainz release group ID."
    explore_ChosenMusicFailed:     string = "Could not load the chosen release. Check its MusicBrainz ID and your connection."
    explore_MovieDate:             string = "Released: %"
    explore_MovieOverview:         string = "Synopsis: %"
    explore_ImdbRating:            string = "IMDb rating via Wikidata: %"
    explore_TmdbRating:            string = "TMDB rating: %"
    explore_MovieDirector:         string = "Director: %"
    explore_MovieCast:             string = "Cast: %"
    explore_OnlineMusic:           string = "Use Online Music Covers and Details"
    explore_MusicArtist:           string = "Artist: %"
    explore_MusicDate:             string = "First release: %"
    ui_AboutWikiNotice:            string = "This product uses the TMDB API but is not endorsed or certified by TMDB. TMDB supplies film posters, summaries and ratings. Apple, then Wikipedia and Wikidata, provide fallback information. Wikipedia text is available under CC BY-SA 4.0: https://creativecommons.org/licenses/by-sa/4.0/."

    ui_OpenDefault:                     string = "Open with Default Application"               // Tooltip of the system-default application button.
    ui_CloseFile:                       string = "Close File"                                  // Tooltip of the close-file button.
    ui_CloseFolder:                     string = "Close Folder"                                // Tooltip of the button that closes the folder of a pane.
    ui_Viewer:                          string = "Viewer"                                      // Tooltip of the viewer selector.
    ui_SameKind:                        string = "Only Files of the Same Kind"                 // Tooltip of the folder-navigation filter toggle.
    ui_Options:                         string = "Options"                                     // Tooltip of the button opening the options of a viewer.
    ui_TipMute:                         string = "Mute or Unmute"                              // Tooltip of the mute button of a player.
    ui_Volume:                          string = "Volume"                                      // Tooltip of the volume slider of a player, and its row among the options.
    ui_PlayMode:                        string = "Play Mode"                                   // Tooltip of the play-mode button, and its row among the options.
    ui_PlayOnce:                        string = "Stop at the End"                             // Play-mode entry leaving a played file where it ended.
    ui_PlayRepeat:                      string = "Repeat the File"                             // Play-mode entry replaying the same file.
    ui_PlayFolder:                      string = "Play the Folder in Order"                    // Play-mode entry continuing with the next file of the same kind.
    ui_PlayShuffle:                     string = "Play the Folder Shuffled"                    // Play-mode entry continuing with a random file of the same kind.
    ui_PlaySlide:                       string = "Time per Picture"                            // Option choosing how long a still picture stays.
    ui_Recent:                          string = "Recent"                                      // Panel section listing what was read before.
    ui_ConfirmClearHistory:             string = "The whole file history will be cleared."     // Consequence stated before confirming that the recent list is emptied.
    ui_Folder:                          string = "Folder"                                      // Kind shown for a directory in the explorer.
    ui_FilterFiles:                     string = "Filter files by name"                        // Placeholder of the current-folder file filter.
    ui_FolderHistory:                   string = "Recent Folders"                              // Lens section listing previously opened folders.
    ui_MenuLocate:                      string = "Show in System File Manager"                 // Panel menu entry selecting the file in the system file manager.
    ui_MenuOpenDefault:                 string = "Open with Default Application"               // File menu entry launching the registered system handler.
    ui_MenuOpenWith:                    string = "Open with Another Application…"              // Panel menu entry offering the system application chooser.
    ui_MenuCopyPath:                    string = "Copy Full Path"                              // Panel menu entry copying the complete file name.
    ui_MenuCopyName:                    string = "Copy File Name"                              // Panel menu entry copying the final path component.
    cmd_CopyFileFacts:                  string = "Copy File Properties"                        // Command copying exact byte size and UTC timestamps.
    ui_MenuForget:                      string = "Remove This File from the History"           // Panel menu entry dropping one file from the recent list.
    ui_GoToPage:                        string = "Go to Page"
    ui_GoToChapter:                     string = "Go to Chapter"
    ui_GoToSlide:                       string = "Go to Slide"
    ui_GoToSheet:                       string = "Go to Sheet"
    ui_GoToFrame:                       string = "Go to Frame"
    ui_PageReading:                     string = "p. % / %"        // Reading-line position of a page, as p. 3 / 12; it opens Go to Page.
    ui_LabelledPageReading:             string = "p. % (%)"        // Position of a page the document labels itself, as p. ii (3/7).
    ui_SlideReading:                    string = "slide % / %"     // Reading-line position of a slide.
    ui_ChapterReading:                  string = "ch. % / %"       // Reading-line position of a chapter.
    ui_FrameReading:                    string = "frame % / %"     // Reading-line position of a frame.
    ui_MoreSheets:                      string = "+%"              // Sheets the reading line has no room for, opened as a menu.
    ui_MoreSheetsTip:                   string = "More Sheets"
    ui_PageNumberRange:                 string = "Enter a number from 1 to %."
    ui_PageNumberOrLabel:               string = "Enter a number from 1 to %, or a label such as %."
    ui_PreviousPage:                    string = "Previous Page"
    ui_NextPage:                        string = "Next Page"
    ui_SpeedNormal:                     string = "Normal"     // The source playback rate of a medium.
    ui_CloseSearch:                     string = "Close Search"
    ui_Search:                          string = "Find in document"                                                   // Placeholder of the search field.
    ui_SearchPrevious:                  string = "Previous Match"                                                     // Tooltip of the previous-match button.
    ui_SearchNext:                      string = "Next Match"                                                         // Tooltip of the next-match button.
    ui_SearchCancel:                    string = "Cancel Search"                                                      // Tooltip of the button that stops a running file scan.
    ui_SearchOptions:                   string = "Search Options"                                                     // Tooltip of the search-options menu button.
    ui_SearchMode:                      string = "Search"                                                             // Shared query mode that finds occurrences.
    ui_FilterMode:                      string = "Filter"                                                             // Shared query mode that limits visible viewer rows.
    ui_SearchMatchCase:                 string = "Match Case"                                                         // Search-options menu entry for case-sensitive matching.
    ui_SearchWholeWord:                 string = "Match Whole Words"                                                  // Search-options menu entry for complete-word matching.
    ui_SearchRegularExpression:         string = "Use Regular Expression"                                             // Search-options menu entry enabling regexp syntax.
    ui_SearchInvalidRegularExpression:  string = "Invalid regular expression"                                         // Status tooltip for regexp syntax that cannot be compiled.
    ui_NoMatch:                         string = "No match"                                                           // Status line when a search reached the end with nothing.
    ui_SearchUnselected:                string = "% found. Use Next or Previous to show a match."                     // Completed count before an occurrence is selected.
    ui_Searching:                       string = "Searching…"                                                         // Status line while a search scans the file.
    ui_SearchProgress:                  string = "Processed % of %"                                                   // Status tooltip naming the stable scanned and total file sizes.
    ui_SearchCancelled:                 string = "Search cancelled after %"                                           // Status tooltip after the reader stops a file scan.
    ui_SearchStopped:                   string = "Search cancelled"                                                   // Status tooltip when there is no byte progress to report.
    ui_SearchReadFailed:                string = "Could not read the file for search"                                 // Error when Find could not read its source.
    ui_SearchResultsLimited:            string = "Showing the first % matches"                                        // Status when the bounded file-search index reached its limit.
    ui_SearchRegexPatternLimit:         string = "This regular expression is too large to compile."                   // The pattern exceeded its source or expansion budget.
    ui_SearchRegexSourceLimit:          string = "Regular expression search supports files up to %."                  // The entire subject would exceed the retained input budget.
    ui_SearchRegexWorkLimit:            string = "The search stopped because the expression took too much work."      // The matcher ran out of steps or working space.
    ui_SearchRangeUnavailable:          string = "The selected byte range is no longer available"                     // Error when a captured search range cannot be read completely.
    ui_SearchResultLine:                string = "Line"                                                               // One-based source line column in the file search results.
    ui_SearchResultOffset:              string = "Byte Offset"                                                        // Byte position column in the file search results.
    ui_SearchResultText:                string = "Matched Text"                                                       // Source excerpt column in the file search results.
    ui_ShowSearchResultContext:         string = "Show Context"                                                       // Reveals the text around the selected match.
    ui_HideSearchResultContext:         string = "Hide Context"                                                       // Folds the text around the selected match.
    ui_SearchResultContextRadius:       string = "% Characters per Side"                                              // Amount of text to show on either side of one match.
    ui_SearchResultOverview:            string = "Click a bar to reveal its first match."                             // Whole-file search overview hint.
    ui_SearchResultsUnavailable:        string = "Search again to see matches in the current file."                   // Results whose source version is no longer available.
    ui_DropTitle:                       string = "Drop a file to view it"                                             // Invitation shown while no file is open.
    ui_LoadingFile:                     string = "Opening %"                                                          // Names an opening request.
    ui_Loading:                         string = "Loading"                                                            // Status while a requested file is opening.
    ui_ComputingSha256:                 string = "Calculating…"                                                       // Status while the file hash is being calculated.
    ui_SourceChangedForSha256:          string = "The file changed during calculation. Reopen it and try again."      // Reason an observed revision has no hash.
    ui_CopyingDocument:                 string = "Copying the file"                                                   // Status while the reader copies its source.
    ui_IndexingDocument:                string = "Reading document structure"                                         // Status while the reader indexes the document.
    ui_ExtractingResources:             string = "Preparing book resources"                                           // Status while the reader prepares local book resources.
    ui_ReadingFirstPage:                string = "Reading the first page"                                             // Status while the reader decodes the first page.
    ui_ReadingImagePreview:             string = "Reading image preview"                                              // Status while the reader looks for a small preview.
    ui_DecodingImage:                   string = "Decoding the image"                                                 // Status while the reader decodes the picture.
    ui_ReadingModel:                    string = "Reading the 3D model"                                               // Status while the reader imports a model.
    ui_PreparingGraphics:               string = "Opening the 3D renderer"                                            // Status while the renderer opens.
    ui_PreparingShaders:                string = "Compiling shaders and creating pipelines"                           // Status while the renderer prepares its programs.
    ui_PreparingNamedPipeline:          string = "Creating the % pipeline"                                            // Status while a named graphics pipeline is prepared.
    ui_PreparingHardwareProbePipeline:  string = "Creating the hardware ray tracing pipeline for lighting probes"     // Status while the GPU probe pipeline is prepared.
    ui_PreparingSoftwareProbePipeline:  string = "Creating the software tracing pipeline for lighting probes"         // Status while the software probe pipeline is prepared.
    ui_PreparingAccelerationStructures: string = "Building ray tracing acceleration structures"                       // Status while the renderer builds ray tracing geometry.
    ui_RestoringAccelerationStructures: string = "Restoring ray tracing acceleration structures"                      // Status while the renderer loads cooked ray tracing geometry.
    ui_PreparingEnvironment:            string = "Baking the lighting environment"                                    // Status while the renderer bakes the lighting environment.
    ui_PreparingMeshes:                 string = "Cooking meshes"                                                     // Status while the renderer cooks mesh resources.
    ui_PreparingTextures:               string = "Cooking textures"                                                   // Status while the renderer cooks texture resources.
    ui_PreparingFirstFrame:             string = "Rendering the first frame"                                          // Status while the renderer prepares its first visible frame.
    home_Invite:                        string = "Drop a file or a folder to look at it"                              // Invitation beside the home actions, with or without recent files.
    home_VacantInvite:                  string = "Drop a file or a folder here"                                       // Faint sentence above the two direct actions of an empty cell in a tiled tab.
    home_LinkedInvite:                  string = "Double-click a file in Explorer or drop it here"                    // Invitation in an empty linked content pane.
    home_Continue:                      string = "Continue"                                                           // Section label of the home card when the last file can be taken up again.
    home_LastOpened:                    string = "Last Opened"                                                        // Section label of the home card when the last file has nothing to resume.
    home_Open:                          string = "Open"                                                               // Action of the home card when the last file has nothing to resume.
    home_OpenFile:                      string = "Open File…"                                                         // Direct action for choosing a file on either home page.
    home_StartOver:                     string = "Start Over"                                                         // Quiet action of the home card opening the last file from its start.
    home_ResumeAt:                      string = "Resume at %"                                                        // Action of the home card taking a recording up again at a time.
    home_ResumePage:                    string = "Resume at Page % of %"                                              // Action of the home card taking a paged document up again.
    home_ResumeShare:                   string = "Resume at % %%"                                                     // Action of the home card taking a document up again at a share read.
    home_PageShort:                     string = "p. % / %"                                                           // Page a document was left at, on a home tile.
    home_OpenSection:                   string = "Open"                                                               // Section label of the direct actions heading the home's places.
    home_Pinned:                        string = "Pinned"                                                             // Section label of the folders the reader pinned, among the home's places.
    home_Folders:                       string = "Folders"                                                            // Section label of the system's known folders, among the home's places.
    home_Drives:                        string = "Drives"                                                             // Section label of the volumes of the machine, among the home's places.
    home_RecentFolders:                 string = "Recent Folders"                                                     // Section label of the folders explored lately, among the home's places.
    home_Unavailable:                   string = "Location unavailable"                                               // Tooltip of an unavailable place.
    home_Places:                        string = "Places"                                                             // Command showing the home, the page of the places of the machine.
    home_Clear:                         string = "Clear"                                                              // Quiet menu button under the last files.
    home_RemoveRecent:                  string = "Remove from Recent Files"                                           // Tooltip for removing a home-page recent file.
    home_RemovePinnedFolder:            string = "Unpin this folder"                                                  // Tooltip for removing a pinned home-page folder.
    home_RemoveRecentTitle:             string = "Remove Recent File"                                                 // Confirmation title before removing a home-page recent file.
    home_AskRemoveRecent:               string = "Remove this file from the recent-file list?"                        // Confirmation question before removing a home-page recent file.
    home_ClearMissing:                  string = "Remove Missing Files"                                               // Clear of the history entries whose file is gone.
    home_MissingTitle:                  string = "File not found."                                                    // Title of the question after a recent file is missing.
    home_AskForgetMissing:              string = "Remove it from the file history?"                                   // Question offering to drop the missing file from the history.
    home_ClearOlder:                    string = "Older Than a Month"                                                 // Clear of the history entries last opened more than a month ago.
    home_ClearAll:                      string = "Clear All…"                                                         // Clear of the whole history, after a question.
    home_Yesterday:                     string = "yesterday"                                                          // When a file was last opened, the day before today.
    home_Weekdays:                      string = "Sun Mon Tue Wed Thu Fri Sat"                                        // When a file was last opened this week, from Sunday, separated by spaces.
    ui_Unsupported:                     string = "No viewer can show this file."                                      // No viewer claimed the file.
    ui_OpenStopped:                     string = "The file could not be shown."                                       // A viewer refused the file it claimed.
    ui_ViewerError:                     string = "This viewer could not decode the file."                             // Heading above a viewer's exact decoder error.
    ui_ViewerRenderError:               string = "A graphics error stopped 3D rendering."                             // Heading above a 3D render failure.
    ui_ViewAsChoice:                    string = "View as %"                                                          // Action under a viewer's failure showing the file in another viewer, named after it.
    ui_FailureNotFound:                 string = "The file could not be found."                                       // A file that is gone, above the technical detail.
    ui_FailureUnreadable:               string = "The file could not be read."                                        // A file the system or a decoder could not read, above the technical detail.
    ui_FailureFormat:                   string = "The file contains invalid or incomplete data."                      // A malformed or incomplete file.
    ui_FailureUnsupported:              string = "Swag Scope does not support this file format or feature."           // An unsupported format, version, or feature.
    ui_FailureLimit:                    string = "The operation exceeds a supported limit."                           // The file or operation exceeded a decoder limit.
    ui_AboutViewers:                    string = "Supported viewers"                                                  // Heading of the compact about block listing what the application opens.
    ui_HintLens:                        string = "everything else"                                                    // What Ctrl Space opens, on the hint line of a window new to the reader.

    lens_File:                     string = "File"               // Lens section of the commands acting on the open file.
    lens_Find:                     string = "Find"               // Lens section of the search commands.
    lens_View:                     string = "View"               // Lens section of the presentation commands.
    lens_Artwork:                  string = "Media Artwork"      // Lens section of the media illustration source commands.
    lens_ViewAs:                   string = "View As"            // Lens section listing the viewers that can show the open file.
    lens_Playback:                 string = "Playback"           // Lens section of the play modes.
    lens_Folder:                   string = "Folder"             // Lens section of the commands of the explored folder.
    lens_InFolder:                 string = "In This Folder"     // Lens section listing the files beside the open one.
    lens_IndexedFiles:             string = "Indexed Files"
    lens_RestartForIndex:          string = "Restart as Administrator"
    lens_FileIndexDenied:          string = "NTFS access denied on %"
    help_RestartForIndex:          string = "Reopen this session with access to the NTFS file index"
    ui_IndexRestartFailed:         string = "Could not restart Swag Scope as administrator"
    lens_ClearDriverCache:         string = "Clear Graphics Cache"
    help_ClearDriverCache:         string = "Clear the saved graphics data that slows the opening, at the next launch"
    ui_SlowDriverCache:            string = "The graphics cache slowed the start"     // Toast after a slow start; the size of the cache follows.
    ui_ClearDriverCache:           string = "Clear"     // Button of that toast.
    ui_DriverCacheScheduled:       string = "The graphics cache will be cleared at the next launch"
    ui_DriverCacheFailed:          string = "Could not prepare the clearing of the graphics cache"
    lens_LoadingIndex:             string = "Loading the file index…"
    lens_NoIndexedMatches:         string = "No indexed files match"
    lens_NoFileIndex:              string = "No file index available"
    lens_InFile:                   string = "In This File"     // Lens section listing the lines of the open file that hold the query.
    menu_ThisFile:                 string = "This File"        // Command menu submenu of the actions on the open file's path and history entry.
    lens_NoEarlierPlace:           string = "No place to go back to"
    lens_NoLaterPlace:             string = "No place to go forward to"
    cmd_DocumentBack:              string = "Back to Previous Place"
    cmd_DocumentForward:           string = "Forward to Next Place"
    cmd_OpenLink:                  string = "Open Document Link"
    cmd_GoToStructure:             string = "Go to Structure Entry"
    cmd_GoToLine:                  string = "Go to Line…"
    lens_GoToLine:                 string = "Go to Line %"               // Lens row going to the line typed after a colon.
    lens_GoToLineColumn:           string = "Go to Line %, Column %"     // Lens row going to the line and column typed as `:line:column`.
    lens_GoToPage:                 string = "Go to Page %"               // Lens row going to the page typed after a colon.
    lens_GoToOffset:               string = "Go to Offset %"             // Lens row going to the byte offset typed after a colon.
    lens_GoToChapter:              string = "Go to Chapter %"            // Lens row going to the chapter typed after a colon.
    lens_GoToTime:                 string = "Go to %"                    // Lens row moving playback to the instant typed after a colon.
    cmd_CopyTime:                  string = "Copy Time %"                // Lens command copying the instant a film or a recording stands at, as its clock writes it.
    cmd_Open:                      string = "Open…"                      // Command choosing a file to open.
    cmd_OpenChosen:                string = "Open"                       // Command opening the item chosen in the explored folder.
    cmd_ExtractAll:                string = "Extract All…"               // Command extracting the whole explored archive to a folder.
    cmd_Extract:                   string = "Extract…"                   // Command extracting the chosen member or folder of the archive to a folder.
    cmd_Explore:                   string = "Explore Folder"             // Command showing the folder of the open file as a contact sheet.
    cmd_ExploreContents:           string = "Explore Contents"           // Command listing what the open or chosen file holds.
    cmd_ReadDocument:              string = "Back to Document"           // The same command, from the contents of a document.
    cmd_ReturnToExplorer:          string = "Return to Explorer"         // Command returning to the folder after opening one of its files.
    cmd_Reload:                    string = "Reload"                     // Command reading the open file again.
    cmd_Quit:                      string = "Quit"                       // Command leaving Swag Scope.
    cmd_PreviousFile:              string = "Previous File"              // Command opening the preceding file in the sequence.
    cmd_NextFile:                  string = "Next File"                  // Command opening the following file in the sequence.
    cmd_ViewerRecent:              string = "Recent Files…"
    cmd_OpenViewerRecent:          string = "Open Recent File"
    cmd_ClearViewerRecent:         string = "Clear This List…"
    cmd_KeepViewerRecent:          string = "Keep on This Device"
    ui_RecentViewerTitle:          string = "Recent Files · %"
    ui_RecentViewerFilter:         string = "Filter by name"
    ui_RecentViewerPrivate:        string = "History is hidden on this private volume."
    ui_RecentViewerEmpty:          string = "No recent files for this viewer."
    ui_RecentViewerRetention:      string = "Keep this device’s viewer history for 30 days."
    ui_RecentViewerNoMatch:        string = "No matching files."
    ui_ConfirmClearViewerRecent:   string = "This viewer’s recent file list will be cleared."
    help_ViewerRecent:             string = "Show the files opened in the active viewer."
    help_OpenViewerRecent:         string = "Reopen a file in the viewer that recorded it."
    help_ClearViewerRecent:        string = "Forget the recent files of the active viewer."
    help_KeepViewerRecent:         string = "Keep viewer history on this device for 30 days."
    help_KeepViewerRecentArgument: string = "Use enabled: true or enabled: false to set retention."
    help_OpenViewerRecentArgument: string = "Use path: with a file in the active viewer’s recent list."
    cmd_ClearHistory:              string = "Clear History…"       // Command emptying the list of recent files, after a confirmation.
    cmd_ClearCaches:               string = "Clear Caches"         // Command removing stored previews and media lookup caches.
    cmd_Find:                      string = "Find in Document"     // Command showing the find bar.
    cmd_FilterFiles:               string = "Filter Files"         // Command showing the folder filter.
    cmd_FindNext:                  string = "Next Match"           // Command moving to the next occurrence.
    cmd_FindPrevious:              string = "Previous Match"       // Command moving to the previous occurrence.
    cmd_Information:               string = "Information"          // Command showing the sheet of readings about the open file.
    cmd_ViewerMenu:                string = "Choose Viewer"
    cmd_ComputeSha256:             string = "Calculate SHA-256"     // Command calculating the hash of the open file.
    cmd_CancelSha256:              string = "Cancel SHA-256 Calculation"     // Command stopping a calculation in progress.
    cmd_CopySha256:                string = "Copy SHA-256"          // Command copying the complete hash to the clipboard.
    cmd_FullScreen:                string = "Full Screen"           // Command filling the monitor with the document.
    cmd_EditLocation:              string = "Type a Location"       // Command turning the explored path into a field.
    cmd_GoToSearchMatch:           string = "Go to Search Match…"
    cmd_SearchResults:             string = "Search Results"            // Command opening the complete result list for the current text query.
    cmd_SearchProjection:          string = "Matches Only"              // Command showing search matches in place of the source document.
    cmd_SortName:                  string = "Sort by Name"              // Command ordering the explored folder by name.
    cmd_SortType:                  string = "Sort by Type"              // Command ordering the explored folder by type.
    cmd_SortSize:                  string = "Sort by Size"              // Command ordering the explored folder by size.
    cmd_SortModified:              string = "Sort by Date Modified"     // Command ordering the explored folder by modification date.
    cmd_SortPacked:                string = "Sort by Packed Size"       // Command ordering an archive by the size its files take in it.
    cmd_SortMethod:                string = "Sort by Method"            // Command ordering an archive by compression method.
    cmd_SortPermissions:           string = "Sort by Permissions"       // Command ordering an archive by recorded permissions.
    cmd_SortAscending:             string = "Ascending Order"           // Command ordering the explored folder from its first item to its last.
    cmd_SortDescending:            string = "Descending Order"          // Command reversing the order of the explored folder.
    cmd_Options:                   string = "Options…"                  // Command opening the options sheet of the viewer.
    cmd_Play:                      string = "Play"                      // Command starting playback.
    cmd_Pause:                     string = "Pause"                     // Command pausing playback.
    cmd_Stop:                      string = "Stop"                      // Command stopping playback and going back to the start.
    cmd_SeekBackward:              string = "Back 10 Seconds"           // Command moving playback back by ten seconds.
    cmd_SeekForward:               string = "Forward 10 Seconds"        // Command moving playback forward by ten seconds.
    cmd_PreviousFrame:             string = "Previous Frame"            // Command stepping a film back by one picture.
    cmd_NextFrame:                 string = "Next Frame"                // Command stepping a film forward by one picture.
    cmd_Mute:                      string = "Mute"                      // Command silencing playback; checked while it is silent.
    cmd_PlayMode:                  string = "Play Mode…"                // Command opening the play mode sheet.
    cmd_ZoomIn:                    string = "Zoom In"                   // Command enlarging the document by one notch.
    cmd_ZoomOut:                   string = "Zoom Out"                  // Command reducing the document by one notch.
    cmd_ZoomReset:                 string = "Actual Size"               // Command showing the document at its own size.
    cmd_ZoomMenu:                  string = "Zoom…"                     // Command opening the zoom levels of the viewer.
    board_Automatic:               string = "Automatic"                 // Organization choice reading the tile shape from the folder.
    board_Grid:                    string = "Grid"                      // Organization choice arranging tiles in an even grid.
    board_Covers:                  string = "Covers"                    // Organization choice arranging tiles as square covers.
    board_Posters:                 string = "Posters"                   // Organization choice arranging tiles as upright posters.
    artwork_Online:                string = "Online Artwork"            // Media illustration source using online artwork when available.
    artwork_Local:                 string = "Local Previews"            // Media illustration source using local frames and artwork without network lookups.
    sort_Name:                     string = "By name"                   // Quiet sort menu of the explored folder, ordered by name.
    sort_Type:                     string = "By type"                   // Quiet sort menu of the explored folder, ordered by type.
    sort_Size:                     string = "By size"                   // Quiet sort menu of the explored folder, ordered by size.
    sort_Modified:                 string = "By date"                   // Quiet sort menu of the explored folder, ordered by date.
    sort_Created:                  string = "By creation"               // Quiet sort menu of the explored folder, ordered by creation date.
    sort_Accessed:                 string = "By access"                 // Quiet sort menu of the explored folder, ordered by last access.
    sort_Attributes:               string = "By attributes"             // Quiet sort menu of the explored folder, ordered by attributes.
    sort_Dimensions:               string = "By dimensions"             // Quiet sort menu of the explored folder, ordered by picture size.
    sort_Lines:                    string = "By lines"                  // Quiet sort menu of the explored folder, ordered by number of lines.

    dlg_TitleOpen:  string = "Open a File"     // Title of the open dialog.
    dlg_ButtonOpen: string = "Open"            // Confirmation button of the open dialog.
    dlg_AllFiles:   string = "All Files"       // Filter matching every extension.

    // What each command is for, shown by the lens under the command line.
    help_Open:                              string = "Open a file in Swag Scope."
    help_Explore:                           string = "Browse the folder of the current file."
    arg_MarkupShow:                         string = "Draw the tracked changes, or read the text with every change accepted."
    arg_ChangeIndex:                        string = "Number of the tracked change, from 1, in the order of the list."
    arg_JumpToNameName:                     string = "Start of the name of a file or folder."
    arg_IndexRoot:                          string = "Folder or volume to index."
    arg_IndexRefresh:                       string = "Rebuild an index that is already saved."
    arg_SearchText:                         string = "Name to find, or a folder path and the start of a name. End it with a slash to list the folder."
    arg_SearchLimit:                        string = "Most paths to return."
    arg_SearchRoot:                         string = "Index to search."
    arg_LocationPathPaths:                  string = "One or more folders or volumes."
    arg_PlaceSectionSection:                string = "Section of places to fold or unfold."
    arg_PinPlacePath:                       string = "Pinned folder to move."
    arg_PinPlacePosition:                   string = "New place in the list, from 1."
    arg_QueryQuery:                         string = "Names and facts to look for. Without it, the current query is kept."
    arg_CriterionCriterion:                 string = "Criterion to remove, as the query writes it, such as ext:md. Without it, the last one is removed."
    arg_LinkUrl:                            string = "Web address to open in the browser."
    arg_LinkPath:                           string = "File to open in this window."
    arg_LinkSection:                        string = "Heading to show in that file."
    arg_ViewerViewer:                       string = "Key of a viewer that can show the current file."
    arg_OffsetOffset:                       string = "Position of the first byte, from 0."
    arg_OffsetLength:                       string = "Number of bytes to highlight."
    arg_TabTab:                             string = "Number of the tab, from 1."
    arg_SearchMatchMatch:                   string = "Number of the match in the search results, from 1."
    arg_SearchContextRadius:                string = "Characters to show on each side of a match: 12, 24 or 48."
    arg_OutlineHeadingTarget:               string = "Target of the heading, as the outline lists it."
    arg_PositionPosition:                   string = "Position to go to, written as this viewer shows it."
    arg_PagePage:                           string = "Page to go to. Without it, a prompt opens."
    arg_SortColumn:                         string = "Number of the column, from 1."
    arg_SortDescending:                     string = "Sort from the largest to the smallest. Without it, the order of a sorted column is reversed."
    arg_ZoomPercent:                        string = "Zoom, in whole percent."
    arg_MailExtractFolder:                  string = "Folder that receives the attachments."
    arg_FilterText:                         string = "Part of a name or of a path."
    arg_TypeFilterExtension:                string = "Extension with its dot, or nothing for the files that have none."
    arg_TypeSortColumn:                     string = "Column that orders the file types."
    arg_GlyphGlyph:                         string = "Index of the glyph."
    arg_GlyphCharacter:                     string = "Character, or its code point, such as U+0041."
    arg_RangeBlock:                         string = "Unicode block, by name."
    arg_RangeScript:                        string = "Unicode script, by name."
    arg_CoverageBlock:                      string = "Unicode block to check, by name."
    arg_CoverageScript:                     string = "Unicode script to check, by name."
    arg_CoverageAliases:                    string = "List the characters that share a glyph."
    arg_MissingText:                        string = "Text to check. Without it, the sample text is checked."
    arg_MissingRange:                       string = "Range of characters to check, such as U+0600-U+06FF."
    arg_MissingClipboard:                   string = "Check the text of the clipboard."
    arg_FaceFace:                           string = "Number of the face, from 1. Without it, the list of faces opens."
    arg_OffsetCommandPosition:              string = "Position, as the viewer writes it."
    arg_OffsetCommandSelect:                string = "Select the bytes instead of highlighting them."
    arg_HexRowWidth:                        string = "Bytes on a row."
    arg_HexValueWidth:                      string = "Bytes in a value."
    arg_HexFormat:                          string = "How a value is written."
    arg_HexBigEndian:                       string = "Read the most significant byte first."
    arg_ChannelChannel:                     string = "Channel to show alone, or the whole picture."
    arg_InspectionArea:                     string = "Part of the picture that is measured."
    arg_InspectionShadow:                   string = "Level under which shadows are marked, in percent."
    arg_InspectionHighlight:                string = "Level above which highlights are marked, in percent."
    arg_InspectionGridZoom:                 string = "Smallest zoom that shows the pixel grid, in percent."
    arg_ImageZoomPercent:                   string = "Zoom, from 2 to 6400 percent. Without it, a prompt opens."
    arg_ReadHistogramBins:                  string = "Groups in the distribution of each channel, up to 1024."
    arg_StructureIndex:                     string = "Number of the row, from 1. Without it, the selected row is used."
    arg_StructureAttribute:                 string = "Target an attribute rather than an element."
    arg_ReadingWidth:                       string = "Width of the text."
    arg_ReadingTheme:                       string = "Look of the document."
    arg_MidiTrack:                          string = "Number of the track to show, from 1, or all."
    arg_MidiMode:                           string = "What the colors of the notes tell apart."
    arg_MidiPitchLabels:                    string = "How the pitches are written."
    arg_MidiKeyboardWidth:                  string = "Choice of keyboard width, from 0."
    arg_MidiScaleHighlight:                 string = "Mark the notes of the key signature."
    arg_AnimationPlaying:                   string = "Play the animation, or pause it."
    arg_SceneCameraCamera:                  string = "Number of the camera, from 1, or 0 to move freely."
    arg_SkyFile:                            string = "Panorama to load. Without it, a file is asked for."
    arg_ModelTuningQuality:                 string = "Quality of the picture."
    arg_ModelTuningDiagnostic:              string = "Diagnostic picture to show."
    arg_ModelTuningClip:                    string = "Number of the animation clip, from 1."
    arg_ModelTuningRestore:                 string = "Setting to return to its original value."
    arg_ExportMetadataPath:                 string = "XMP file to write."
    arg_ExtractPath:                        string = "Folder that receives the files."
    arg_CueNavigationExtend:                string = "Grow the selection instead of moving it."
    arg_LogEventsSeverity:                  string = "Kind of events to list. Without it, every event is listed."
    arg_LogEventOffset:                     string = "Position of the event in the file, in bytes."
    arg_LogTimeTime:                        string = "Date and time, as the log writes them."
    arg_RenameBookmarkBookmark:             string = "Number of the bookmark, from 1."
    arg_FollowFlowLink:                     string = "Index of the link, as the dependencies list it."
    arg_CounterRangeTrack:                  string = "Index of the counter track, from 0."
    arg_CounterRangeStartUs:                string = "Start of the interval, in microseconds."
    arg_CounterRangeEndUs:                  string = "End of the interval, in microseconds."
    arg_FrameAnalysisBudgetMs:              string = "Time a frame may take, in milliseconds."
    arg_FrameAnalysisOverBudget:            string = "List only the frames that take longer."
    arg_OccurrenceFiltersSelectedTracks:    string = "Keep only the selected tracks."
    arg_OccurrenceFiltersMeasuredRange:     string = "Keep only the measured interval."
    arg_OccurrenceFiltersMinDurationUs:     string = "Shortest duration to keep, in microseconds."
    arg_OccurrenceFiltersMaxDurationUs:     string = "Longest duration to keep, in microseconds."
    arg_OccurrenceFiltersArgumentKey:       string = "Name of an argument the event must have."
    arg_OccurrenceFiltersArgumentValue:     string = "Value that argument must have."
    arg_OccurrenceFiltersReplacePredicates: string = "Drop the filters in force before these."
    arg_GroupCollapseGroup:                 string = "Index of the group, from 0."
    arg_GroupCollapseCollapsed:             string = "Fold the group, or unfold it."
    arg_TrackFilterQuery:                   string = "Part of the name or of the identifier of a track or process. Empty shows them all."
    arg_TrackSelectionTrack:                string = "Index of a visible track, from 0."
    arg_SelectEventTrack:                   string = "Index of the track, from 0."
    arg_SelectEventEvent:                   string = "Index of the event in its track, from 0."
    arg_SelectEventReveal:                  string = "Bring the event into view."
    arg_SelectEventFrame:                   string = "Fit the view to the event."
    arg_PlayLoopLoop:                       string = "Number of the loop, from 1. Without it, the loop at the playhead starts or stops."
    arg_ChapterChapter:                     string = "Number of the chapter, from 1."
    arg_EditionEdition:                     string = "Number of the edition, from 1."
    arg_AudioTrack:                         string = "Number of the audio track, from 1."
    arg_SpeedRate:                          string = "Playback speed, such as 1.5."
    arg_SubtitleSource:                     string = "Where the subtitles come from."
    arg_SubtitleTrack:                      string = "Number of the subtitle track, from 1."
    arg_SubtitleStyleFont:                  string = "Font of the subtitles."
    arg_SubtitleStyleSize:                  string = "Size of the subtitles."
    arg_SubtitleStyleEffect:                string = "Effect around the letters."
    arg_SubtitleStylePosition:              string = "Place of the subtitles in the picture."
    arg_SubtitleStyleColor:                 string = "Color of the subtitles."
    arg_SubtitleStyleDelay:                 string = "Delay of the subtitles, in seconds."
    arg_VolumePercent:                      string = "Volume, from 0 to 100."
    arg_VolumeStep:                         string = "Raise the volume with 1, or lower it with -1."
    arg_CellAddress:                        string = "Address of the cell, with or without its sheet, or a defined name."
    arg_SheetSheet:                         string = "Number of a visible sheet, from 1."
    arg_IndexStatusRoot:                    string = "Indexed folder or volume to inspect. Without it, every index is listed."
    help_Print:                             string = "Print the current document."
    help_Close:                             string = "Close the current file or folder."
    help_FullScreen:                        string = "Show the window full screen, or leave full screen."
    help_GeneralOptions:                    string = "Open the general options of Swag Scope."
    help_ViewerChoose:                      string = "Choose which viewer shows the current file."
    help_TextSetZoom:                       string = "Set the zoom of the text, as a percentage."
    help_TextBookmarkGoTo:                  string = "Jump to a bookmark of the text."
    help_TextHistoryBack:                   string = "Go back to the previous position in the text."
    help_TextHistoryForward:                string = "Go forward to the next position in the text."
    help_TextBookmarkAdd:                   string = "Bookmark the current position in the text."
    help_TextBookmarkPrevious:              string = "Jump to the previous bookmark."
    help_TextBookmarkNext:                  string = "Jump to the next bookmark."
    help_TextBookmarkClear:                 string = "Remove every bookmark of the text."
    help_TextBookmarkRename:                string = "Rename a bookmark of the text."
    help_TextLogFollow:                     string = "Stay at the end of the log as new lines are appended."
    help_TextLogOpenAtEnd:                  string = "Open logs on their last lines. A log you return to still opens where you left it."
    help_TextLogNextEvent:                  string = "Jump to the next recognized event of the log."
    help_TextLogPreviousEvent:              string = "Jump to the previous recognized event of the log."
    help_TextLogNextError:                  string = "Jump to the next error or fatal event of the log."
    help_TextLogPreviousError:              string = "Jump to the previous error or fatal event of the log."
    help_TextLogNextWarning:                string = "Jump to the next warning of the log."
    help_TextLogPreviousWarning:            string = "Jump to the previous warning of the log."
    help_TextLogShow:                       string = "List the events of the log beside its text, all of them or one severity."
    help_TextLogGoToEvent:                  string = "Select an event of the log in its text."
    help_TextLogGoToTime:                   string = "Select the first listed event of the log at a given time."
    help_TextLogZoomTime:                   string = "List only the events of the chosen period of the log and divide it into shorter ones."
    help_TextLogAllTimes:                   string = "List the events of the log at every time again."
    help_TextWrap:                          string = "Wrap long lines at the width of the window instead of scrolling sideways."
    help_TextNumbers:                       string = "Show line numbers beside the text."
    help_TextBlanks:                        string = "Show spaces and tabs as visible marks."
    help_TextTabWidth2:                     string = "Show a tab as 2 columns wide."
    help_TextTabWidth4:                     string = "Show a tab as 4 columns wide."
    help_TextTabWidth8:                     string = "Show a tab as 8 columns wide."
    help_TextMonospace:                     string = "Show the text in a monospace font."
    help_ViewerZoomIn:                      string = "Zoom the view in."
    help_ViewerZoomOut:                     string = "Zoom the view out."
    help_ViewerZoomReset:                   string = "Show the content at its actual size."
    help_TextZoomMenu:                      string = "Open the zoom choices of the text."
    help_TextOptions:                       string = "Open the options of the text viewer."
    help_FileOpenSibling:                   string = "Open another file of the same folder."
    help_ViewerRevealOffset:                string = "Go to a line of the text."
    help_Reload:                            string = "Read the file again from disk."
    help_PreviousFile:                      string = "Open the preceding file in the active reader’s sequence."
    help_NextFile:                          string = "Open the following file in the active reader’s sequence."
    help_InformationComputeSha256:          string = "Calculate the SHA-256 hash of the file."
    help_FileOpenDefault:                   string = "Open the file with the application the system associates with it."
    help_FileOpenWith:                      string = "Choose another application to open the file with."
    help_FileLocate:                        string = "Select the file in the system file manager."
    help_FileCopyPath:                      string = "Copy the full path of the file to the clipboard."
    help_FileCopyName:                      string = "Copy the name of the file to the clipboard."
    help_FileForget:                        string = "Remove the file from the history of opened files."
    help_FileOpenLink:                      string = "Open the document this link points to."
    help_SameKind:                          string = "When moving to another file, skip the files of a different kind."
    help_FileCopyFacts:                     string = "Copy the properties of the file to the clipboard."
    help_ClearHistory:                      string = "Forget every recently opened file."
    help_ExploreOpenPlace:                  string = "Choose a place to browse."
    help_Places:                            string = "Choose a place to browse."
    help_ExploreOnlineMovies:               string = "Fetch movie posters and details from the internet for the files shown."
    help_ExploreOnlineMusic:                string = "Fetch music covers and details from the internet for the files shown."
    help_GoToLine:                          string = "Go to a line of the text."
    help_Find:                              string = "Search the document for a text."
    help_FindNext:                          string = "Go to the next match of the search."
    help_FindPrevious:                      string = "Go to the previous match of the search."
    help_SearchMatch:                       string = "Jump to one of the matches of the search."
    help_SearchMatchCase:                   string = "Tell upper and lower case apart in the search."
    help_SearchWholeWord:                   string = "Match only whole words in the search."
    help_SearchRegularExpression:           string = "Read the search as a regular expression."
    help_Information:                       string = "Show the information panel of the file."
    help_PlayOnce:                          string = "Stop when the file ends."
    help_PlayRepeat:                        string = "Play the file again when it ends."
    help_PlayFolder:                        string = "When the file ends, play the next file of the folder."
    help_PlayShuffle:                       string = "When the file ends, play a random file of the folder."
    help_About:                             string = "Show the version and the credits of Swag Scope."
    help_Quit:                              string = "Quit Swag Scope."
    help_Encoding:                          string = "Read the text of the file with this character encoding."

    // What each command of the other viewers is for.
    help_Outline:                      string = "Show the outline of the document and jump to a heading."
    help_OutlineGoToHeading:           string = "Go to a heading of the document."
    help_CodeSetZoom:                  string = "Set the zoom of the code to a percentage."
    help_CodeZoomMenu:                 string = "Open the menu of zoom levels."
    help_CodeLanguageSwag:             string = "Read the file as Swag source code."
    help_CodeMatchingDelimiter:        string = "Jump to the delimiter that matches the one at the caret."
    help_CodeDelimiterMarks:           string = "Frame the delimiter at the caret and its match, or show that it has none."
    help_CodeNextSymbol:               string = "Select the name of the next function, type or other declaration."
    help_CodePreviousSymbol:           string = "Select the name of the previous function, type or other declaration."
    help_CodeWrap:                     string = "Wrap long lines to the width of the window, or stop wrapping them."
    help_CodeNumbers:                  string = "Show or hide the line numbers."
    help_CodeBlanks:                   string = "Show or hide the spaces and tabs."
    help_CodeOptions:                  string = "Open the display options of the code."
    help_TableGoToRow:                 string = "Go to a row of the table by its number."
    help_TableSortColumn:              string = "Sort the rows of the table by one column."
    help_TableFirstRecord:             string = "Treat the first row as a record rather than as the column headings, or the reverse."
    help_TableColumnFrequencies:       string = "Count how often each value appears in a column."
    help_TableCopyRows:                string = "Copy the selected rows to the clipboard."
    help_TableCopyRowsNames:           string = "Copy the selected rows with the column names to the clipboard."
    help_TableGoToSourceRow:           string = "Go to a row by its number in the file, whatever the order on screen."
    help_TableGoToColumn:              string = "Bring a column of the table into view."
    help_TableMoveCell:                string = "Move the current cell one step left, right, up or down."
    help_TableThenByColumn:            string = "Order by one more column the rows the current sort leaves equal."
    help_TableRemoveSort:              string = "Take one column out of the sort."
    help_TableClearSort:               string = "Show the rows in the order of the file."
    help_TableFilterColumn:            string = "Keep the rows whose cell in one column meets a condition."
    help_TableRemoveFilter:            string = "Remove one filter of the table."
    help_TableClearFilters:            string = "Remove every filter and show all the rows."
    help_TableColumns:                 string = "Choose which columns of the table are shown."
    help_TableColumnOptions:           string = "Sort, filter, move, freeze or hide one column."
    help_TableShowColumn:              string = "Show or hide one column of the table."
    help_TableShowAllColumns:          string = "Show the hidden columns again."
    help_TableMoveColumn:              string = "Move a column to another place on screen."
    help_TableFreezeColumns:           string = "Keep the first columns in place while the others scroll."
    help_TableColumnWidth:             string = "Set the width of a column, or fit it to its content."
    help_TableResetColumns:            string = "Return every column to its place and width."
    help_TableRowNumbers:              string = "Number each row as the file does."
    help_TableExportRows:              string = "Write the rows and columns shown to a CSV, TSV or JSON Lines file."
    help_TableStopExport:              string = "Stop the export in progress and leave its destination as it was."
    help_MarkdownConfigure:            string = "Choose the width, theme and zoom of the reading page."
    help_MarkdownZoomMenu:             string = "Open the menu of zoom levels."
    help_MarkdownBack:                 string = "Go back to the previous place in the document."
    help_MarkdownForward:              string = "Go forward to the next place in the document."
    help_MarkdownOptions:              string = "Open the reading options."
    help_HtmlSetZoom:                  string = "Set the zoom of the page to a percentage."
    help_HtmlReaderView:               string = "Show only the article of the page, without its surroundings, or the whole page."
    help_HtmlZoomMenu:                 string = "Open the menu of zoom levels."
    help_HtmlBack:                     string = "Return to the passage left before the last followed link."
    help_HtmlForward:                  string = "Return to the passage left by going back."
    help_ImageOptions:                 string = "Open the display options of the image."
    help_ImageTipPrevious:             string = "Show the previous image of the folder."
    help_ImageTipNext:                 string = "Show the next image of the folder."
    help_ImageTransform:               string = "Open the menu that rotates and mirrors the image."
    help_ImageRotateCounterClockwise:  string = "Rotate the image a quarter turn counterclockwise."
    help_ImageRotateClockwise:         string = "Rotate the image a quarter turn clockwise."
    help_ImageMirrorHorizontal:        string = "Flip the image from left to right."
    help_ImageMirrorVertical:          string = "Flip the image from top to bottom."
    help_ImageResetTransform:          string = "Undo every rotation and flip of the image."
    help_ImageCopyImage:               string = "Copy the image to the clipboard."
    help_ImageTipFit:                  string = "Fit the image to the window."
    help_ImageZoom25:                  string = "Show the image at 25 percent."
    help_ImageZoom50:                  string = "Show the image at 50 percent."
    help_ImageZoom100:                 string = "Show the image at its actual size."
    help_ImageZoom200:                 string = "Show the image at 200 percent."
    help_ImageZoomIn:                  string = "Zoom in on the image."
    help_ImageZoomOut:                 string = "Zoom out of the image."
    help_ImagePanLeft:                 string = "Move the view of the image to the left."
    help_ImagePanRight:                string = "Move the view of the image to the right."
    help_ImagePanUp:                   string = "Move the view of the image up."
    help_ImagePanDown:                 string = "Move the view of the image down."
    help_ImageProbeLeft:               string = "Move the pixel probe one pixel to the left."
    help_ImageProbeRight:              string = "Move the pixel probe one pixel to the right."
    help_ImageProbeUp:                 string = "Move the pixel probe one pixel up."
    help_ImageProbeDown:               string = "Move the pixel probe one pixel down."
    help_ImageMoveProbe:               string = "Move the pixel probe by a number of pixels."
    help_ImageCopyProbe:               string = "Copy the coordinates, color and opacity of the probed pixel."
    help_ImageGoToPage:                string = "Go to a page or frame of the image by its number."
    help_ImagePreviousPage:            string = "Show the previous page or frame of the image."
    help_ImageNextPage:                string = "Show the next page or frame of the image."
    help_ImageZoomMenu:                string = "Open the menu of zoom levels."
    help_ImagePlayPause:               string = "Play or pause the animation."
    help_ImagePlayMode:                string = "Choose how the animation repeats."
    help_ImageHistogram:               string = "Show or close the distribution of the image's tones beside it."
    help_ImageShowClipping:            string = "Mark the pixels that reach the shadow or highlight threshold."
    help_ImageSetChannel:              string = "Show one channel of the image alone, or its colors without transparency."
    help_ImageConfigureInspection:     string = "Choose the counted pixels, the clipping thresholds and the zoom of the pixel grid."
    help_ImageFitWidth:                string = "Match the width of the image to the window."
    help_ImageFitHeight:               string = "Match the height of the image to the window."
    help_ImageSetZoom:                 string = "Show the image at any percentage of its size."
    help_ImageSmoothScaling:           string = "Blend neighboring pixels when the image is scaled, or keep hard edges."
    help_ImagePixelGrid:               string = "Draw the edges of the pixels when the image is enlarged enough."
    help_MidiConfigure:                string = "Choose how the notes are drawn."
    help_MidiZoom25:                   string = "Show the score at 25 percent."
    help_MidiZoom50:                   string = "Show the score at 50 percent."
    help_MidiZoom100:                  string = "Show the score at its actual size."
    help_MidiZoom200:                  string = "Show the score at 200 percent."
    help_MidiOptions:                  string = "Open the display options of the score."
    help_MidiZoomIn:                   string = "Zoom in on the time axis."
    help_MidiZoomOut:                  string = "Zoom out of the time axis."
    help_MidiZoomReset:                string = "Bring both zoom axes back to their defaults."
    help_MidiZoomPitchIn:              string = "Zoom in on the pitch axis."
    help_MidiZoomPitchOut:             string = "Zoom out of the pitch axis."
    help_MidiFit:                      string = "Fit the whole piece in the window."
    help_MidiZoomMenu:                 string = "Open the menu of zoom levels."
    help_MidiTempoMarks:               string = "Show or hide the tempo changes."
    help_MidiPlayPause:                string = "Play the score, or pause it."
    help_MidiStop:                     string = "Stop playing and go back to the start of the score."
    help_MidiSeekBackward:             string = "Go back ten seconds in the score."
    help_MidiSeekForward:              string = "Go forward ten seconds in the score."
    help_MidiGoToBeginning:            string = "Go to the start of the score."
    help_MidiGoToTime:                 string = "Go to a time in the score."
    help_MidiMute:                     string = "Silence the score, or let it be heard again."
    help_MidiVolumeUp:                 string = "Raise the volume of the score."
    help_MidiVolumeDown:               string = "Lower the volume of the score."
    help_MidiFollow:                   string = "Turn the page of the score with the play head, or leave the view still."
    help_MidiPlayMode:                 string = "Choose what follows the end of the score."
    help_MidiMuteTrack:                string = "Silence one track of the score, or let it be heard again."
    help_MidiSoloTrack:                string = "Play one track of the score without the others."
    help_MidiHearAllTracks:            string = "Clear every muted and soloed track."
    help_SoundGoToLandmark:            string = "Go to a landmark of the sound."
    help_SoundGoToTime:                string = "Go to a time of the sound."
    help_SoundPlayPause:               string = "Play or pause the sound."
    help_SoundStop:                    string = "Stop the sound and return to its beginning."
    help_SoundSeekBackward:            string = "Jump back a few seconds."
    help_SoundSeekForward:             string = "Jump forward a few seconds."
    help_SoundGoToBeginning:           string = "Go to the beginning of the sound."
    help_SoundGoToSampleFrame:         string = "Go to a sample frame of the sound by its number."
    help_SoundWaveformRange:           string = "Choose which part of the sound the waveform shows."
    help_SoundNavigationBack:          string = "Go back to the previous position of the sound."
    help_SoundNavigationForward:       string = "Go forward to the next position of the sound."
    help_SoundPreviousLandmark:        string = "Go to the previous landmark."
    help_SoundNextLandmark:            string = "Go to the next landmark."
    help_SoundAddMarker:               string = "Add a marker at the current time."
    help_SoundMute:                    string = "Mute or unmute the sound."
    help_SoundVolumeUp:                string = "Raise the volume."
    help_SoundVolumeDown:              string = "Lower the volume."
    help_SoundOptions:                 string = "Open the playback options."
    help_SoundPlayMode:                string = "Choose how the sound repeats."
    help_SoundFaster:                  string = "Play faster."
    help_SoundSlower:                  string = "Play slower."
    help_SoundCopyTime:                string = "Copy the current time to the clipboard."
    help_SoundLoopStart:               string = "Start a loop at the current time."
    help_SoundLoopEnd:                 string = "End the loop at the current time."
    help_SoundLoopClear:               string = "Stop repeating, and play on to the end."
    help_SoundPlayLoop:                string = "Repeat a loop stored in the sound file."
    help_SubtitleGoToTime:             string = "Go to the cue shown at a given time."
    help_SubtitleGoToCue:              string = "Go to a cue by its number."
    help_SubtitleCopyCue:              string = "Copy the selected cue to the clipboard."
    help_SubtitleInspectCue:           string = "Show the details of the selected cue."
    help_SubtitleCopyDialogue:         string = "Copy the spoken text of the selected cue to the clipboard."
    help_SubtitleCopySelectedCues:     string = "Copy the selected cues to the clipboard."
    help_SubtitleCopyNormalized:       string = "Copy the subtitles as plain, normalized text."
    help_SubtitleExportNormalized:     string = "Save the subtitles as a plain, normalized file."
    help_SubtitleFilterDuration:       string = "Hide the cues shorter than a minimum duration, or show them all."
    help_SubtitlePreviousCue:          string = "Select the previous cue."
    help_SubtitleNextCue:              string = "Select the next cue."
    help_SubtitleFirstCue:             string = "Select the first cue."
    help_SubtitleLastCue:              string = "Select the last cue."
    help_XlsxGoToSheet:                string = "Go to a sheet of the workbook."
    help_XlsxMoreSheets:               string = "Open the list of the sheets that do not fit in the tab strip."
    help_XlsxFilter:                   string = "Filter the rows of a column by value."
    help_XlsxGoToCell:                 string = "Go to a cell, a range or a defined name."
    help_XlsxGoToPivot:                string = "Go to a pivot table of the sheet."
    help_XlsxPivotGroup:               string = "Narrow a pivot table to one group of rows, or show every group."
    help_XlsxPivotColumn:              string = "Narrow a pivot table to one column group."
    help_XlsxPivotStatus:              string = "Read how a pivot table is currently filtered."
    help_XlsxChoosePivotValues:        string = "Choose which values a pivot table shows."
    help_XlsxPivotPage:                string = "Choose the page filter of a pivot table."
    help_XlsxGoToPage:                 string = "Go to a printed page of the sheet."
    help_XlsxPrevious:                 string = "Go to the previous sheet."
    help_XlsxNext:                     string = "Go to the next sheet."
    help_ModelOptions:                 string = "Open the options for displaying and inspecting the model."
    help_ModelConfigure:               string = "Change model rendering, animation and inspection settings."
    help_ModelNaturalLighting:         string = "Show the model with its natural lighting."
    help_ModelNeutralLighting:         string = "Show the model under neutral lighting."
    help_ModelRenderNormals:           string = "Inspect the shading normals of the rendered model."
    help_ModelRenderClusters:          string = "Show each packed mesh cluster in color and conventional geometry in gray."
    help_ModelRenderRoughness:         string = "Inspect the roughness of the rendered materials."
    help_ModelRenderOcclusion:         string = "Inspect the ambient occlusion of the rendered model."
    help_ModelSolarSky:                string = "Light the model with a procedural sky at the selected solar time."
    help_ModelDisableSky:              string = "Remove the sky from the model environment."
    help_ModelEnvironmentLeft:         string = "Rotate the environment lighting to the left."
    help_ModelEnvironmentRight:        string = "Rotate the environment lighting to the right."
    help_ModelExposureUp:              string = "Increase the exposure of the rendered model."
    help_ModelExposureDown:            string = "Decrease the exposure of the rendered model."
    help_ModelGrid:                    string = "Show or hide the ground grid beneath the model."
    help_ModelBounds:                  string = "Show or hide the bounding boxes of the model."
    help_ModelNormals:                 string = "Show or hide the geometry normals of the model."
    help_ModelResetOptions:            string = "Restore the model view settings to their defaults."
    help_ModelEnvironmentBackground:   string = "Show or hide the sky behind the model."
    help_ModelTextureSky:              string = "Use the environment texture to light the model."
    help_ModelEarlierSolarTime:        string = "Move the procedural sky to an earlier solar time."
    help_ModelLaterSolarTime:          string = "Move the procedural sky to a later solar time."
    help_XlsxGrid:                     string = "Show or hide the grid lines."
    help_XlsxReadText:                 string = "Read the selected cell aloud."
    help_XlsxSetZoom:                  string = "Set the zoom of the sheet to a percentage."
    help_XlsxCopyCell:                 string = "Copy the selected cell to the clipboard."
    help_PdfZoom50:                    string = "Show the pages at 50 percent."
    help_PdfZoomActual:                string = "Show the pages at their actual size."
    help_PdfZoom125:                   string = "Show the pages at 125 percent."
    help_PdfZoom150:                   string = "Show the pages at 150 percent."
    help_PdfZoom200:                   string = "Show the pages at 200 percent."
    help_PdfGoToPage:                  string = "Go to a page by its number."
    help_PdfPrevious:                  string = "Go to the previous page."
    help_PdfNext:                      string = "Go to the next page."
    help_PdfThumbnails:                string = "Show or hide the strip of page thumbnails."
    help_PdfExportMenu:                string = "Open the menu that saves parts of the document."
    help_PdfExportPage:                string = "Save the current page as its own document."
    help_PdfExportRange:               string = "Save a range of pages as their own document."
    help_PdfExportXmpPacket:           string = "Save the XMP metadata packet of the document."
    help_PdfExtractAttachments:        string = "Save the files attached to the document."
    help_PdfExtractImages:             string = "Save the images of the document."
    help_PdfBack:                      string = "Go back to the previous place in the document."
    help_PdfForward:                   string = "Go forward to the next place in the document."
    help_PdfZoomIn:                    string = "Zoom in on the pages."
    help_PdfZoomOut:                   string = "Zoom out of the pages."
    help_PdfFit:                       string = "Fit a whole page in the window."
    help_PdfFitWidth:                  string = "Fit the width of the page to the window."
    help_PdfLayoutContinuous:          string = "Scroll the pages one after another."
    help_PdfLayoutSingle:              string = "Show one page at a time."
    help_PdfLayoutFacing:              string = "Show two pages side by side at a time."
    help_PdfLayoutContinuousFacing:    string = "Scroll the pages two by two."
    help_PdfCoverPage:                 string = "Keep the first page alone when pages are shown two by two."
    help_PdfRotateClockwise:           string = "Turn the pages a quarter turn clockwise, without changing the file."
    help_PdfRotateCounterClockwise:    string = "Turn the pages a quarter turn counterclockwise, without changing the file."
    help_PdfPresentation:              string = "Show the pages full screen, one at a time."
    help_SlideShow:                    string = "Show the slides full screen, one at a time."
    help_PdfZoomMenu:                  string = "Open the menu of zoom levels."
    help_PdfCopyText:                  string = "Copy the selected text to the clipboard."
    help_PdfSelectPage:                string = "Select all the text of the current page."
    help_PdfCopyRegionImage:           string = "Copy the selected region as an image to the clipboard."
    help_FontShowCharacter:            string = "Show a character of the font by its code."
    help_FontChooseFace:               string = "Choose a face of the font collection."
    help_FontGoToPage:                 string = "Go to a page of the glyph grid by its number."
    help_FontTables:                   string = "Open the tables of the font file."
    help_FontRange:                    string = "Choose which block of characters the grid shows."
    help_FontEditSample:               string = "Type your own sample text to preview it in the font."
    help_FontPreviousPage:             string = "Show the previous page of glyphs."
    help_FontNextPage:                 string = "Show the next page of glyphs."
    help_FontBack:                     string = "Go back to the previous place in the font."
    help_FontForward:                  string = "Go forward to the next place in the font."
    help_FontGlyphInspect:             string = "Explain the marked glyph, or the one named: outline, metrics, components and source."
    help_FontCoverage:                 string = "Count the characters the font maps in each Unicode block and script."
    help_FontMissing:                  string = "List the characters of a text or a range the font does not map."
    help_FontShowRange:                string = "Go to the first character of a Unicode block or script."
    help_FontDetailsCopy:              string = "Copy the readings of the detail panel as text."
    help_FontDetailsClose:             string = "Close the detail panel."
    help_PptxGoToPage:                 string = "Go to a slide by its number."
    help_PptxPrevious:                 string = "Go to the previous slide."
    help_PptxNext:                     string = "Go to the next slide."
    help_PptxFirst:                    string = "Go to the first slide."
    help_PptxLast:                     string = "Go to the last slide."
    help_PptxThumbnails:               string = "Show or hide the strip of slide thumbnails."
    help_PptxShowSlides:               string = "Show the slides rather than their outline."
    help_PptxReadText:                 string = "Read the text of the slide aloud."
    help_PptxReadNotes:                string = "Read the speaker notes of the slide aloud."
    help_DocxSetMarkup:                string = "Show or hide the tracked changes of the document."
    help_DocxNextChange:               string = "Go to the next tracked change."
    help_DocxPreviousChange:           string = "Go to the previous tracked change."
    help_DocxGoToChange:               string = "Go to a tracked change by its number."
    help_ShortcutOpenTarget:           string = "Show where the shortcut leads: a file or a folder in Swag Scope, an address in the browser."
    help_ShortcutCopyTarget:           string = "Copy the path or the address the shortcut leads to."
    help_ExploreUp:                    string = "Go up to the parent folder."
    help_ExploreRefresh:               string = "Read the folder again."
    help_ExploreLocation:              string = "Type the path of the folder to show."
    help_ExploreMode0:                 string = "List the files with their details."
    help_ExploreMode1:                 string = "Show the files as small icons."
    help_ExploreMode2:                 string = "Show the files as medium thumbnails."
    help_ExploreMode3:                 string = "Show the files as large thumbnails."
    help_ExploreModeAuto:              string = "Choose thumbnails for folders with mostly images, videos, or 3D scenes and a list for others, sized to the space they have."
    help_ExploreModeRead:              string = "Report the chosen folder mode and the layout on screen."
    help_JumpToName:                   string = "Choose the first item whose name starts with the given text."
    help_ReadGroups:                   string = "Report the groups the listing order makes, each with its title, its first row and how many rows it holds."
    help_SearchFolder:                 string = "Filter the items of this folder with the query."
    help_SearchBelow:                  string = "Look for the query in this folder and in every folder below it."
    help_StopSearch:                   string = "End the running search and keep the items it found."
    help_ReadSearch:                   string = "Report the scope and progress of the search, and the places it skipped."
    help_SkippedPlaces:                string = "List the links, volumes, hidden folders and unreadable folders the search did not enter."
    help_ShowInItsFolder:              string = "Leave the results and choose the item in the folder that holds it."
    help_ClearFilters:                 string = "Remove the query and the file kinds, and show every item again."
    help_RemoveCriterion:              string = "Remove one criterion of the query and keep the others."
    help_HiddenItems:                  string = "List hidden files and folders, faded, or leave them out."
    help_FolderTree:                   string = "Show or hide the linked pane on the left."
    help_ReadFolderTree:               string = "Report whether the left pane is open and visible."
    help_CollapseAll:                  string = "Close every open folder of the tree."
    help_TreeFiles:                    string = "List or hide the files of the folder tree."
    help_ViewAs:                       string = "Choose the viewer that reads the file."
    help_ToggleSection:                string = "Hide or show the rows of one section of the tree."
    help_ThumbnailCaptions:            string = "Show the name of each file under its thumbnail, or the picture alone."
    help_BoardAutomatic:               string = "Choose the organization of the thumbnails from what the folder holds."
    help_BoardGrid:                    string = "Lay the thumbnails out in a regular grid."
    help_BoardPosters:                 string = "Lay the thumbnails out as upright posters, for films."
    help_BoardCovers:                  string = "Lay the thumbnails out as square covers, for music."
    help_PinFolder:                    string = "Pin the folder in Places, or take its pin away."
    help_MovePinUp:                    string = "Move a pinned folder one place up."
    help_MovePinDown:                  string = "Move a pinned folder one place down."
    help_MovePinTo:                    string = "Move a pinned folder to another place in its section."
    help_TreeMode:                     string = "Switch this Explorer between the folder tree and the flat view."
    help_ExploreBack:                  string = "Go back to the previous folder."
    help_ExploreForward:               string = "Go forward to the next folder."
    help_ExploreClearCaches:           string = "Forget the thumbnails and details kept for the folders."
    help_ExploreChooseFolder:          string = "Choose the folder to show."
    help_ExploreLocationCopy:          string = "Copy the path of the folder to the clipboard."
    help_ExploreLocationRevealArchive: string = "Show the archive that holds this folder."
    help_ExploreSortName:              string = "Sort the files by name."
    help_ExploreSortType:              string = "Sort the files by type."
    help_ExploreSortSize:              string = "Sort the files by size."
    help_ExploreSortModified:          string = "Sort the files by date of change."
    help_ExploreColumnsFit:            string = "Fit the visible columns to the width of the window."
    help_ExploreColumnsReset:          string = "Give the columns their original widths back."
    help_ExploreSortPacked:            string = "Sort the files of the archive by compressed size."
    help_ExploreSortMethod:            string = "Sort the files of the archive by compression method."
    help_ExploreSortPermissions:       string = "Sort the files of the archive by permissions."
    help_ExploreSortAscending:         string = "Sort in ascending order."
    help_ExploreSortDescending:        string = "Sort in descending order."
    help_ExploreFilterAll:             string = "Show every kind of file."
    help_ExploreFilterVideos:          string = "Show only the videos."
    help_ExploreFilterImages:          string = "Show only the images."
    help_ExploreFilterAudio:           string = "Show only the sounds."
    help_ExploreFilterDocuments:       string = "Show only the documents."
    help_ExploreFilterSubtitles:       string = "Show only the subtitles."
    help_ExploreFilterArchives:        string = "Show only the archives."
    help_ExploreFilterFolders:         string = "Show only the folders."
    help_ExploreChooseMusic:           string = "Choose the music folder to show."
    help_ExploreOpenChosen:            string = "Open the chosen file."
    help_ExploreExtractAll:            string = "Extract every item of the archive to a folder."
    help_ExploreExtractChosen:         string = "Extract the chosen items of the archive to a folder."
    help_ExploreTestArchive:           string = "Check every file in the archive for damage."
    help_ExploreCancelArchiveTest:     string = "Stop checking the archive."
    help_CodeLanguage:                 string = "Read the file as source code of the chosen language."
    help_CodeEncoding:                 string = "Read the file in the chosen text encoding."
    help_CodeTabWidth:                 string = "Set how many spaces a tab stands for."
    help_FontBlock:                    string = "Show the glyphs of the chosen block of characters."
    help_ComicGoToPage:                string = "Go to a page of the comic by its number."
    help_ComicPrevious:                string = "Go to the previous page."
    help_ComicNext:                    string = "Go to the next page."
    help_ComicFirst:                   string = "Go to the first page."
    help_ComicLast:                    string = "Go to the last page."
    help_ComicRightToLeft:             string = "Read the pages from right to left, or from left to right."
    help_EpubSetZoom:                  string = "Set the zoom of the book to a percentage."
    help_EpubGoToPage:                 string = "Go to a page of the book by its number."
    help_EpubBack:                     string = "Go back to the previous place in the book."
    help_EpubForward:                  string = "Go forward to the next place in the book."
    help_EpubFlow:                     string = "Scroll the book continuously."
    help_EpubPaged:                    string = "Show the book one page at a time."
    help_EpubSetBookmark:              string = "Keep the current place of the book as a bookmark."
    help_EpubPrevious:                 string = "Go to the previous page."
    help_EpubNext:                     string = "Go to the next page."
    help_EpubZoomMenu:                 string = "Open the menu of zoom levels."
    help_EpubCompactColumn:            string = "Set the text in a narrow column."
    help_EpubComfortableColumn:        string = "Set the text in a comfortable column."
    help_EpubWideColumn:               string = "Set the text in a wide column."
    help_BinaryMenuGoTo:               string = "Go to a place of the file structure."
    help_BinaryToggleStructure:        string = "Show or hide the structure of the file."
    help_BinaryMenuBack:               string = "Go back to the previous place of the structure."
    help_BinaryMenuForward:            string = "Go forward to the next place of the structure."
    help_BinaryMenuCopyAll:            string = "Copy the whole structure to the clipboard."
    help_BinaryMenuCopyLine:           string = "Copy the selected line of the structure to the clipboard."
    help_BinaryMenuExpand:             string = "Expand the selected node of the structure."
    help_BinaryMenuCollapse:           string = "Collapse the selected node of the structure."
    help_SearchModeSearch:             string = "Look for the text and keep every line, with the matches marked."
    help_SearchModeFilter:             string = "Keep only the lines that match the text."
    help_VideoSetSpeed:                string = "Set the playback speed of the video."
    help_VideoSelectAudioTrack:        string = "Choose the audio track to play."
    help_VideoSelectProgram:           string = "Choose the program of the stream to watch."
    help_VideoSelectSubtitle:          string = "Choose the subtitles to show."
    help_VideoSetVolume:               string = "Set the volume of the video."
    help_VideoSubtitleStyle:           string = "Choose how the subtitles look and when they appear."
    help_VideoPlayPause:               string = "Play or pause the video."
    help_VideoStop:                    string = "Stop the video and return to its beginning."
    help_VideoSeekBackward:            string = "Jump back a few seconds."
    help_VideoSeekForward:             string = "Jump forward a few seconds."
    help_VideoPreviousFrame:           string = "Step back one frame."
    help_VideoNextFrame:               string = "Step forward one frame."
    help_VideoMute:                    string = "Mute or unmute the video."
    help_VideoSubtitles:               string = "Show or hide the subtitles."
    help_VideoLoadSubtitles:           string = "Load a subtitle file for the video."
    help_VideoGoToTime:                string = "Go to a time of the video."
    help_VideoGoToFrame:               string = "Go to a frame of the video by its number."
    help_VideoCopyTime:                string = "Copy the current time to the clipboard."
    help_VideoCopyFrame:               string = "Copy the current frame to the clipboard."
    help_VideoSaveFrame:               string = "Save the current frame as an image file."
    help_VideoInspectFrame:            string = "Show the details of the current frame."
    help_VideoLoopStart:               string = "Start a loop at the current time."
    help_VideoLoopEnd:                 string = "End the loop at the current time."
    help_VideoEditLoopRange:           string = "Type the start and the end of the loop."
    help_VideoUndoSeek:                string = "Return to the time before the last jump."
    help_VideoRedoSeek:                string = "Come back to the time a return to an earlier jump left."
    help_VideoChapters:                string = "Open the list of chapters."
    help_VideoGoToChapter:             string = "Go to a chapter of the video by its number."
    help_VideoSelectEdition:           string = "Choose which of the video’s chapter tables to follow."
    help_VideoPreviousChapter:         string = "Return to the start of the chapter, or to the one before it."
    help_VideoNextChapter:             string = "Skip to the start of the following chapter."
    help_VideoPlaybackHelp:            string = "Show the keys that control playback."
    help_VideoAudioTrack:              string = "Open the list of audio tracks."
    help_VideoProgram:                 string = "Open the list of programs of the stream."
    help_VideoTracks:                  string = "Open the list of audio tracks and subtitles."
    help_VideoSpeed:                   string = "Open the list of playback speeds."
    help_VideoOptions:                 string = "Open the playback options."
    help_SoundWaveformChannels:        string = "Choose which audio channels the waveform shows."
}

private const FrenchStringsName = "lang/fr/scope.tweak"
private const FrenchStrings     = #include("../datas/lang/fr/scope.tweak")

private var g_AppStrings: Gui.TextTable!{AppStrings}

// Returns the visible strings of Swag Scope in the active language.
func appStrings()->*const AppStrings => g_AppStrings.values()

// Returns the size `bytes` as a whole number of its largest unit, spelled in the active language.
func displaySize(bytes: u64)->String
{
    let text = appStrings()
    return StrConv.toDisplaySize(bytes, {text.size_Byte, text.size_Bytes, text.size_Kilo, text.size_Mega, text.size_Giga, text.size_Tera})
}

// Resolves the property page's compile-time field names in the current language.
private func resolveScopePropertyText(key: string)->maybe string
{
    let texts = appStrings()
    switch key
    {
    case "Online Movie Posters and Details":                         return texts.explore_OnlineMovies
    case "Online Music Covers and Details":                          return texts.explore_OnlineMusic
    case "TMDB first, then Apple and Wikipedia.":                    return texts.options_OnlineMovieHelp
    case "MusicBrainz and Cover Art Archive need no API key.":       return texts.ui_OnlineMusicHelp
    case "Configured TMDB Credentials":                              return texts.ui_TMDBCredentials
    case "Replace TMDB Read Access Token":                           return texts.ui_ReplaceTMDBToken
    case "Replace TMDB API Key":                                     return texts.ui_ReplaceTMDBKey
    case "Credential values are never shown. Enter a replacement below, or leave the fields empty to keep the current credentials.": return texts.ui_TMDBCredentialsHelp
    case "Saved credentials are not shown. Enter a replacement, or leave empty to keep the current value.": return texts.ui_TMDBCredentialHelp
    case "Remove Saved TMDB Credentials":                            return texts.ui_TMDBClear
    case "Remove the local token and key when this page closes.":    return texts.ui_TMDBClearHelp
    case "Document Theme":                                           return texts.options_DocumentTheme
    case "Reading Width":                                            return texts.options_ReadingWidth
    case "Zoom":                                                     return texts.options_Zoom
    case "Pitch Labels":                                             return texts.options_PitchLabels
    case "Keyboard Width":                                           return texts.options_KeyboardWidth
    case "Key Signature Highlight":                                  return texts.options_KeySignatureHighlight
    case "Follow Playback":                                          return texts.options_FollowPlayback
    case "Subtitle Font":                                            return texts.options_SubtitleFont
    case "Subtitle Size":                                            return texts.options_SubtitleSize
    case "Subtitle Effect":                                          return texts.options_SubtitleEffect
    case "Subtitle Position":                                        return texts.options_SubtitlePosition
    case "Subtitle Color":                                           return texts.options_SubtitleColor
    case "Subtitle Delay":                                           return texts.options_SubtitleDelay
    case "Movie Filename Pattern":                                   return texts.options_MoviePattern
    case "Both movie rules must match. Empty accepts any filename.": return texts.options_MoviePatternHelp
    case "Minimum Movie Duration":                                   return texts.options_MovieDuration
    case "Shorter videos use local frames without catalog requests. Zero accepts any duration.": return texts.options_MovieDurationHelp
    default:                                                         return resolveArgumentText(key)
    }
}

// Translates what the console says of an argument, declared by [[Core.CommandLine.ArgParams]].
private func resolveArgumentText(key: string)->maybe string
{
    let texts = appStrings()
    switch key
    {
    case "Draw the tracked changes, or read the text with every change accepted.":                            return texts.arg_MarkupShow
    case "Number of the tracked change, from 1, in the order of the list.":                                   return texts.arg_ChangeIndex
    case "Start of the name of a file or folder.":                                                            return texts.arg_JumpToNameName
    case "Folder or volume to index.":                                                                        return texts.arg_IndexRoot
    case "Rebuild an index that is already saved.":                                                           return texts.arg_IndexRefresh
    case "Name to find, or a folder path and the start of a name. End it with a slash to list the folder.":   return texts.arg_SearchText
    case "Most paths to return.":                                                                             return texts.arg_SearchLimit
    case "Index to search.":                                                                                  return texts.arg_SearchRoot
    case "One or more folders or volumes.":                                                                   return texts.arg_LocationPathPaths
    case "Section of places to fold or unfold.":                                                              return texts.arg_PlaceSectionSection
    case "Pinned folder to move.":                                                                            return texts.arg_PinPlacePath
    case "New place in the list, from 1.":                                                                    return texts.arg_PinPlacePosition
    case "Names and facts to look for. Without it, the current query is kept.":                               return texts.arg_QueryQuery
    case "Criterion to remove, as the query writes it, such as ext:md. Without it, the last one is removed.": return texts.arg_CriterionCriterion
    case "Web address to open in the browser.":                                                               return texts.arg_LinkUrl
    case "File to open in this window.":                                                                      return texts.arg_LinkPath
    case "Heading to show in that file.":                                                                     return texts.arg_LinkSection
    case "Key of a viewer that can show the current file.":                                                   return texts.arg_ViewerViewer
    case "Position of the first byte, from 0.":                                                               return texts.arg_OffsetOffset
    case "Number of bytes to highlight.":                                                                     return texts.arg_OffsetLength
    case "Number of the tab, from 1.":                                                                        return texts.arg_TabTab
    case "Number of the match in the search results, from 1.":                                                return texts.arg_SearchMatchMatch
    case "Characters to show on each side of a match: 12, 24 or 48.":                                         return texts.arg_SearchContextRadius
    case "Target of the heading, as the outline lists it.":                                                   return texts.arg_OutlineHeadingTarget
    case "Position to go to, written as this viewer shows it.":                                               return texts.arg_PositionPosition
    case "Page to go to. Without it, a prompt opens.":                                                        return texts.arg_PagePage
    case "Number of the column, from 1.":                                                                     return texts.arg_SortColumn
    case "Sort from the largest to the smallest. Without it, the order of a sorted column is reversed.":      return texts.arg_SortDescending
    case "Zoom, in whole percent.":                                                                           return texts.arg_ZoomPercent
    case "Folder that receives the attachments.":                                                             return texts.arg_MailExtractFolder
    case "Part of a name or of a path.":                                                                      return texts.arg_FilterText
    case "Extension with its dot, or nothing for the files that have none.":                                  return texts.arg_TypeFilterExtension
    case "Column that orders the file types.":                                                                return texts.arg_TypeSortColumn
    case "Index of the glyph.":                                                                               return texts.arg_GlyphGlyph
    case "Character, or its code point, such as U+0041.":                                                     return texts.arg_GlyphCharacter
    case "Unicode block, by name.":                                                                           return texts.arg_RangeBlock
    case "Unicode script, by name.":                                                                          return texts.arg_RangeScript
    case "Unicode block to check, by name.":                                                                  return texts.arg_CoverageBlock
    case "Unicode script to check, by name.":                                                                 return texts.arg_CoverageScript
    case "List the characters that share a glyph.":                                                           return texts.arg_CoverageAliases
    case "Text to check. Without it, the sample text is checked.":                                            return texts.arg_MissingText
    case "Range of characters to check, such as U+0600-U+06FF.":                                              return texts.arg_MissingRange
    case "Check the text of the clipboard.":                                                                  return texts.arg_MissingClipboard
    case "Number of the face, from 1. Without it, the list of faces opens.":                                  return texts.arg_FaceFace
    case "Position, as the viewer writes it.":                                                                return texts.arg_OffsetCommandPosition
    case "Select the bytes instead of highlighting them.":                                                    return texts.arg_OffsetCommandSelect
    case "Bytes on a row.":                                                                                   return texts.arg_HexRowWidth
    case "Bytes in a value.":                                                                                 return texts.arg_HexValueWidth
    case "How a value is written.":                                                                           return texts.arg_HexFormat
    case "Read the most significant byte first.":                                                             return texts.arg_HexBigEndian
    case "Channel to show alone, or the whole picture.":                                                      return texts.arg_ChannelChannel
    case "Part of the picture that is measured.":                                                             return texts.arg_InspectionArea
    case "Level under which shadows are marked, in percent.":                                                 return texts.arg_InspectionShadow
    case "Level above which highlights are marked, in percent.":                                              return texts.arg_InspectionHighlight
    case "Smallest zoom that shows the pixel grid, in percent.":                                              return texts.arg_InspectionGridZoom
    case "Zoom, from 2 to 6400 percent. Without it, a prompt opens.":                                         return texts.arg_ImageZoomPercent
    case "Groups in the distribution of each channel, up to 1024.":                                           return texts.arg_ReadHistogramBins
    case "Number of the row, from 1. Without it, the selected row is used.":                                  return texts.arg_StructureIndex
    case "Target an attribute rather than an element.":                                                       return texts.arg_StructureAttribute
    case "Width of the text.":                                                                                return texts.arg_ReadingWidth
    case "Look of the document.":                                                                             return texts.arg_ReadingTheme
    case "Number of the track to show, from 1, or all.":                                                      return texts.arg_MidiTrack
    case "What the colors of the notes tell apart.":                                                          return texts.arg_MidiMode
    case "How the pitches are written.":                                                                      return texts.arg_MidiPitchLabels
    case "Choice of keyboard width, from 0.":                                                                 return texts.arg_MidiKeyboardWidth
    case "Mark the notes of the key signature.":                                                              return texts.arg_MidiScaleHighlight
    case "Play the animation, or pause it.":                                                                  return texts.arg_AnimationPlaying
    case "Number of the camera, from 1, or 0 to move freely.":                                                return texts.arg_SceneCameraCamera
    case "Panorama to load. Without it, a file is asked for.":                                                return texts.arg_SkyFile
    case "Quality of the picture.":                                                                           return texts.arg_ModelTuningQuality
    case "Diagnostic picture to show.":                                                                       return texts.arg_ModelTuningDiagnostic
    case "Number of the animation clip, from 1.":                                                             return texts.arg_ModelTuningClip
    case "Setting to return to its original value.":                                                          return texts.arg_ModelTuningRestore
    case "XMP file to write.":                                                                                return texts.arg_ExportMetadataPath
    case "Folder that receives the files.":                                                                   return texts.arg_ExtractPath
    case "Grow the selection instead of moving it.":                                                          return texts.arg_CueNavigationExtend
    case "Kind of events to list. Without it, every event is listed.":                                        return texts.arg_LogEventsSeverity
    case "Position of the event in the file, in bytes.":                                                      return texts.arg_LogEventOffset
    case "Date and time, as the log writes them.":                                                            return texts.arg_LogTimeTime
    case "Number of the bookmark, from 1.":                                                                   return texts.arg_RenameBookmarkBookmark
    case "Index of the link, as the dependencies list it.":                                                   return texts.arg_FollowFlowLink
    case "Index of the counter track, from 0.":                                                               return texts.arg_CounterRangeTrack
    case "Start of the interval, in microseconds.":                                                           return texts.arg_CounterRangeStartUs
    case "End of the interval, in microseconds.":                                                             return texts.arg_CounterRangeEndUs
    case "Time a frame may take, in milliseconds.":                                                           return texts.arg_FrameAnalysisBudgetMs
    case "List only the frames that take longer.":                                                            return texts.arg_FrameAnalysisOverBudget
    case "Keep only the selected tracks.":                                                                    return texts.arg_OccurrenceFiltersSelectedTracks
    case "Keep only the measured interval.":                                                                  return texts.arg_OccurrenceFiltersMeasuredRange
    case "Shortest duration to keep, in microseconds.":                                                       return texts.arg_OccurrenceFiltersMinDurationUs
    case "Longest duration to keep, in microseconds.":                                                        return texts.arg_OccurrenceFiltersMaxDurationUs
    case "Name of an argument the event must have.":                                                          return texts.arg_OccurrenceFiltersArgumentKey
    case "Value that argument must have.":                                                                    return texts.arg_OccurrenceFiltersArgumentValue
    case "Drop the filters in force before these.":                                                           return texts.arg_OccurrenceFiltersReplacePredicates
    case "Index of the group, from 0.":                                                                       return texts.arg_GroupCollapseGroup
    case "Fold the group, or unfold it.":                                                                     return texts.arg_GroupCollapseCollapsed
    case "Part of the name or of the identifier of a track or process. Empty shows them all.":                return texts.arg_TrackFilterQuery
    case "Index of a visible track, from 0.":                                                                 return texts.arg_TrackSelectionTrack
    case "Index of the track, from 0.":                                                                       return texts.arg_SelectEventTrack
    case "Index of the event in its track, from 0.":                                                          return texts.arg_SelectEventEvent
    case "Bring the event into view.":                                                                        return texts.arg_SelectEventReveal
    case "Fit the view to the event.":                                                                        return texts.arg_SelectEventFrame
    case "Number of the loop, from 1. Without it, the loop at the playhead starts or stops.":                 return texts.arg_PlayLoopLoop
    case "Number of the chapter, from 1.":                                                                    return texts.arg_ChapterChapter
    case "Number of the edition, from 1.":                                                                    return texts.arg_EditionEdition
    case "Number of the audio track, from 1.":                                                                return texts.arg_AudioTrack
    case "Playback speed, such as 1.5.":                                                                      return texts.arg_SpeedRate
    case "Where the subtitles come from.":                                                                    return texts.arg_SubtitleSource
    case "Number of the subtitle track, from 1.":                                                             return texts.arg_SubtitleTrack
    case "Font of the subtitles.":                                                                            return texts.arg_SubtitleStyleFont
    case "Size of the subtitles.":                                                                            return texts.arg_SubtitleStyleSize
    case "Effect around the letters.":                                                                        return texts.arg_SubtitleStyleEffect
    case "Place of the subtitles in the picture.":                                                            return texts.arg_SubtitleStylePosition
    case "Color of the subtitles.":                                                                           return texts.arg_SubtitleStyleColor
    case "Delay of the subtitles, in seconds.":                                                               return texts.arg_SubtitleStyleDelay
    case "Volume, from 0 to 100.":                                                                            return texts.arg_VolumePercent
    case "Raise the volume with 1, or lower it with -1.":                                                     return texts.arg_VolumeStep
    case "Address of the cell, with or without its sheet, or a defined name.":                                return texts.arg_CellAddress
    case "Number of a visible sheet, from 1.":                                                                return texts.arg_SheetSheet
    case "Indexed folder or volume to inspect. Without it, every index is listed.":                           return texts.arg_IndexStatusRoot
    default: return null
    }
}

// Registers the Swag Scope string table and its embedded translations.
//
// The resource is published before the table is registered: [[Gui.registerStrings]] translates a
// table only after it can find that table's translation file.
func registerAppStrings(bundle: *Core.Resources.Bundle)
    where ends bundle.embedded
{
    bundle.addEmbedded(FrenchStringsName, FrenchStrings)

    // The file name here becomes `lang/<tag>/scope.tweak`, which must be the exact resource
    // name published above: a mismatch does not fail, it silently shows English.
    Gui.registerStrings!{AppStrings}(ref g_AppStrings, "scope")
    registerMediaInfoStrings(bundle)
    Gui.Properties.setTextResolver(ref resolveScopePropertyText)
}

#run
{
    expect Gui.validateStrings!{AppStrings}(cast(string, FrenchStrings), requireComplete: true)
}
