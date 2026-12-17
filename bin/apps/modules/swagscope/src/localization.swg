#global public

using Core, Gui

// Visible strings of Swag Scope.
//
// The name of the application is a proper name and the name of an encoding is its standard
// spelling, so neither is translated wherever it appears inside one of these sentences.
struct AppStrings
{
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
    scene_SwitchHint:           string = "Ctrl Tab next · Ctrl Shift Tab previous · release to open"
    scene_Files:                string = "% Files"
    scene_Videos:               string = "% Videos"
    scene_Layout:               string = "Layout"
    scene_Single:               string = "Single"
    scene_SideBySide:           string = "Side by Side"
    scene_Columns3:             string = "3 Columns"
    scene_ExplorerSetups:       string = "Explorer Layouts"
    scene_ExplorerFile:         string = "Folder / File"
    scene_ExplorerExplorerFile: string = "Folder / Folder / File"
    scene_ExplorerPane:         string = "Linked Pane"
    scene_FollowsExplorer:      string = "follows %"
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
    scene_LoadingComparison:    string = "Comparing files…"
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
    explore_Names:                 string = "Names"                           // Exploration control or status.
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
    explore_FilterByType:          string = "Filter by Type"                  // Tooltip of the file-kind menu in the explorer.
    explore_ListingOptions:        string = "Folder options"
    explore_View:                  string = "Choose View"            // Tooltip of the view choice in the window title bar.
    explore_Organization:          string = "Arrange Thumbnails"     // Tooltip of the thumbnail arrangement choice.
    explore_ShowTileCaption:       string = "Show thumbnail captions"
    explore_Columns:               string = "Columns"                            // Group of the columns the Details listing can show.
    explore_FitColumns:            string = "Fit to Width"                       // Command resizing the Details columns to fill the page.
    explore_ResetColumns:          string = "Reset Columns"                      // Command giving the Details listing its default columns back.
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
    explore_FilterSyntax:          string = "Add ext:pdf, size:>=1MB, or modified:>=2024-01-01. Sizes use binary KB, MB, GB, and TB."     // File facts accepted by the Explorer filter field.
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
    explore_Empty:                 string = "No files to show"                        // Exploration control or status.
    explore_NoMatches:             string = "No files match this filter."             // Empty filtered folder.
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
    explore_RevealArchive:         string = "Show Archive in Its Folder"              // Selects the archive that contains a virtual item.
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

    ui_OpenDefault:                    string = "Open with Default Application"               // Tooltip of the system-default application button.
    ui_CloseFile:                      string = "Close File"                                  // Tooltip of the close-file button.
    ui_Viewer:                         string = "Viewer"                                      // Tooltip of the viewer selector.
    ui_SameKind:                       string = "Only Files of the Same Kind"                 // Tooltip of the folder-navigation filter toggle.
    ui_Options:                        string = "Options"                                     // Tooltip of the button opening the options of a viewer.
    ui_PlayMode:                       string = "Play Mode"                                   // Tooltip of the play-mode button, and its row among the options.
    ui_PlayOnce:                       string = "Stop at the End"                             // Play-mode entry leaving a played file where it ended.
    ui_PlayRepeat:                     string = "Repeat the File"                             // Play-mode entry replaying the same file.
    ui_PlayFolder:                     string = "Play the Folder in Order"                    // Play-mode entry continuing with the next file of the same kind.
    ui_PlayShuffle:                    string = "Play the Folder Shuffled"                    // Play-mode entry continuing with a random file of the same kind.
    ui_PlaySlide:                      string = "Time per Picture"                            // Option choosing how long a still picture stays.
    ui_Recent:                         string = "Recent"                                      // Panel section listing what was read before.
    ui_ConfirmClearHistory:            string = "The whole file history will be cleared."     // Consequence stated before confirming that the recent list is emptied.
    ui_Folder:                         string = "Folder"                                      // Kind shown for a directory in the explorer.
    ui_FilterFiles:                    string = "Filter files by name"                        // Placeholder of the current-folder file filter.
    ui_FolderHistory:                  string = "Recent Folders"                              // Lens section listing previously opened folders.
    ui_MenuLocate:                     string = "Show This File in Its Folder"                // Panel menu entry selecting the file in the system file explorer.
    ui_MenuOpenDefault:                string = "Open with Default Application"               // File menu entry launching the registered system handler.
    ui_MenuOpenWith:                   string = "Open with Another Application…"              // Panel menu entry offering the system application chooser.
    ui_MenuCopyPath:                   string = "Copy Full Path"                              // Panel menu entry copying the complete file name.
    ui_MenuCopyName:                   string = "Copy File Name"                              // Panel menu entry copying the final path component.
    cmd_CopyFileFacts:                 string = "Copy File Properties"                        // Command copying exact byte size and UTC timestamps.
    ui_MenuForget:                     string = "Remove This File from the History"           // Panel menu entry dropping one file from the recent list.
    ui_GoToPage:                       string = "Go to Page"
    ui_GoToChapter:                    string = "Go to Chapter"
    ui_GoToSlide:                      string = "Go to Slide"
    ui_GoToSheet:                      string = "Go to Sheet"
    ui_GoToFrame:                      string = "Go to Frame"
    ui_PageReading:                    string = "p. % / %"        // Reading-line position of a page, as p. 3 / 12; it opens Go to Page.
    ui_LabelledPageReading:            string = "p. % (%)"        // Position of a page the document labels itself, as p. ii (3/7).
    ui_SlideReading:                   string = "slide % / %"     // Reading-line position of a slide.
    ui_ChapterReading:                 string = "ch. % / %"       // Reading-line position of a chapter.
    ui_FrameReading:                   string = "frame % / %"     // Reading-line position of a frame.
    ui_MoreSheets:                     string = "+%"              // Sheets the reading line has no room for, opened as a menu.
    ui_MoreSheetsTip:                  string = "More Sheets"
    ui_PageNumberRange:                string = "Enter a number from 1 to %."
    ui_PageNumberOrLabel:              string = "Enter a number from 1 to %, or a label such as %."
    ui_PreviousPage:                   string = "Previous Page"
    ui_NextPage:                       string = "Next Page"
    ui_SpeedNormal:                    string = "Normal"     // The source playback rate of a medium.
    ui_CloseSearch:                    string = "Close Search (Esc)"
    ui_Search:                         string = "Find in document"                                                  // Placeholder of the search field.
    ui_SearchPrevious:                 string = "Previous Match (Shift F3)"                                         // Tooltip of the previous-match button.
    ui_SearchNext:                     string = "Next Match (F3)"                                                   // Tooltip of the next-match button.
    ui_SearchCancel:                   string = "Cancel Search"                                                     // Tooltip of the button that stops a running file scan.
    ui_SearchOptions:                  string = "Search Options"                                                    // Tooltip of the search-options menu button.
    ui_SearchMode:                     string = "Search"                                                            // Shared query mode that finds occurrences.
    ui_FilterMode:                     string = "Filter"                                                            // Shared query mode that limits visible viewer rows.
    ui_SearchMatchCase:                string = "Match Case"                                                        // Search-options menu entry for case-sensitive matching.
    ui_SearchWholeWord:                string = "Match Whole Words"                                                 // Search-options menu entry for complete-word matching.
    ui_SearchRegularExpression:        string = "Use Regular Expression"                                            // Search-options menu entry enabling regexp syntax.
    ui_SearchInvalidRegularExpression: string = "Invalid regular expression"                                        // Status tooltip for regexp syntax that cannot be compiled.
    ui_NoMatch:                        string = "No match"                                                          // Status line when a search reached the end with nothing.
    ui_SearchUnselected:               string = "% found. Use Next or Previous to show a match."                    // Completed count before an occurrence is selected.
    ui_Searching:                      string = "Searching…"                                                        // Status line while a search scans the file.
    ui_SearchProgress:                 string = "Processed % of %"                                                  // Status tooltip naming the stable scanned and total file sizes.
    ui_SearchCancelled:                string = "Search cancelled after %"                                          // Status tooltip after the reader stops a file scan.
    ui_SearchStopped:                  string = "Search cancelled"                                                  // Status tooltip when there is no byte progress to report.
    ui_SearchReadFailed:               string = "Could not read the file for search"                                // Error when Find could not read its source.
    ui_SearchResultsLimited:           string = "Showing the first % matches"                                       // Status when the bounded file-search index reached its limit.
    ui_SearchRegexPatternLimit:        string = "This regular expression is too large to compile."                  // The pattern exceeded its source or expansion budget.
    ui_SearchRegexSourceLimit:         string = "Regular expression search supports files up to %."                 // The entire subject would exceed the retained input budget.
    ui_SearchRegexWorkLimit:           string = "The search stopped because the expression took too much work."     // The matcher ran out of steps or working space.
    ui_SearchRangeUnavailable:         string = "The selected byte range is no longer available"                    // Error when a captured search range cannot be read completely.
    ui_SearchResultLine:               string = "Line"                                                              // One-based source line column in the file search results.
    ui_SearchResultOffset:             string = "Byte Offset"                                                       // Byte position column in the file search results.
    ui_SearchResultText:               string = "Matched Text"                                                      // Source excerpt column in the file search results.
    ui_ShowSearchResultContext:        string = "Show Context"                                                      // Reveals the text around the selected match.
    ui_HideSearchResultContext:        string = "Hide Context"                                                      // Folds the text around the selected match.
    ui_SearchResultContextRadius:      string = "% Characters per Side"                                             // Amount of text to show on either side of one match.
    ui_SearchResultOverview:           string = "Click a bar to reveal its first match."                            // Whole-file search overview hint.
    ui_SearchResultsUnavailable:       string = "Search again to see matches in the current file."                  // Results whose source version is no longer available.
    ui_DropTitle:                      string = "Drop a file to view it"                                            // Invitation shown while no file is open.
    ui_Loading:                        string = "Loading…"                                                          // Status while a requested file is opening.
    ui_ComputingSha256:                string = "Calculating…"                                                      // Status while the file hash is being calculated.
    ui_SourceChangedForSha256:         string = "The file changed during calculation. Reopen it and try again."     // Reason an observed revision has no hash.
    ui_CopyingDocument:                string = "Copying the file…"                                                 // Status while the reader copies its source.
    ui_IndexingDocument:               string = "Reading document structure…"                                       // Status while the reader indexes the document.
    ui_ExtractingResources:            string = "Preparing book resources…"                                         // Status while the reader extracts local book resources.
    ui_ReadingFirstPage:               string = "Reading the first page…"                                           // Status while the reader decodes the first page.
    ui_ReadingImagePreview:            string = "Reading image preview…"                                            // Status while the reader looks for a small preview.
    ui_DecodingImage:                  string = "Decoding the image…"                                               // Status while the reader decodes the picture.
    ui_ReadingModel:                   string = "Reading the 3D model…"                                              // Status while the reader imports a model.
    ui_PreparingGraphics:              string = "Opening the 3D renderer…"                                          // Status while the renderer opens.
    ui_PreparingShaders:               string = "Preparing shaders and graphics pipelines…"                         // Status while the renderer prepares its programs.
    ui_PreparingNamedPipeline:         string = "Preparing the % pipeline…"                                         // Status while a named graphics pipeline is prepared.
    ui_PreparingHardwareProbePipeline: string = "Preparing hardware ray tracing for lighting probes…"               // Status while the GPU probe pipeline is prepared.
    ui_PreparingSoftwareProbePipeline: string = "Preparing software tracing for lighting probes…"                   // Status while the software probe pipeline is prepared.
    ui_PreparingAccelerationStructures: string = "Building ray tracing acceleration structures…"                   // Status while the renderer builds ray tracing geometry.
    ui_RestoringAccelerationStructures: string = "Restoring ray tracing acceleration structures…"                  // Status while the renderer loads cooked ray tracing geometry.
    ui_PreparingEnvironment:           string = "Preparing the lighting environment…"                               // Status while the renderer bakes the lighting environment.
    ui_PreparingMeshes:                string = "Preparing meshes…"                                                 // Status while the renderer cooks mesh resources.
    ui_PreparingTextures:              string = "Preparing textures…"                                               // Status while the renderer cooks texture resources.
    ui_PreparingFirstFrame:            string = "Preparing the first frame…"                                       // Status while the renderer prepares its first visible frame.
    home_Invite:                       string = "Drop a file or a folder to look at it"                             // Invitation beside the home actions, with or without recent files.
    home_VacantInvite:                 string = "Choose what this cell shows"                                       // Faint sentence above the two direct actions of an empty cell in a tiled tab.
    home_Continue:                     string = "Continue"                                                          // Section label of the home card when the last file can be taken up again.
    home_LastOpened:                   string = "Last Opened"                                                       // Section label of the home card when the last file has nothing to resume.
    home_Open:                         string = "Open"                                                              // Action of the home card when the last file has nothing to resume.
    home_OpenFile:                     string = "Open File…"                                                        // Direct action for choosing a file on either home page.
    home_StartOver:                    string = "Start Over"                                                        // Quiet action of the home card opening the last file from its start.
    home_ResumeAt:                     string = "Resume at %"                                                       // Action of the home card taking a recording up again at a time.
    home_ResumePage:                   string = "Resume at Page % of %"                                             // Action of the home card taking a paged document up again.
    home_ResumeShare:                  string = "Resume at % %%"                                                    // Action of the home card taking a document up again at a share read.
    home_PageShort:                    string = "p. % / %"                                                          // Page a document was left at, on a home tile.
    home_OpenSection:                  string = "Open"                                                              // Section label of the direct actions heading the home's places.
    home_Pinned:                       string = "Pinned"                                                            // Section label of the folders the reader pinned, among the home's places.
    home_Folders:                      string = "Folders"                                                           // Section label of the system's known folders, among the home's places.
    home_Drives:                       string = "Drives"                                                            // Section label of the volumes of the machine, among the home's places.
    home_RecentFolders:                string = "Recent Folders"                                                    // Section label of the folders explored lately, among the home's places.
    home_Unavailable:                  string = "unavailable"                                                       // Faint end of a home place row whose location did not answer.
    home_Places:                       string = "Places"                                                            // Command showing the home, the page of the places of the machine.
    home_Clear:                        string = "Clear"                                                             // Quiet menu button under the last files.
    home_RemoveRecent:                 string = "Remove from Recent Files"                                          // Tooltip for removing a home-page recent file.
    home_RemovePinnedFolder:           string = "Unpin this folder"                                                 // Tooltip for removing a pinned home-page folder.
    home_RemoveRecentTitle:            string = "Remove Recent File"                                                // Confirmation title before removing a home-page recent file.
    home_AskRemoveRecent:              string = "Remove this file from the recent-file list?"                       // Confirmation question before removing a home-page recent file.
    home_ClearMissing:                 string = "Remove Missing Files"                                              // Clear of the history entries whose file is gone.
    home_MissingTitle:                 string = "File not found."                                                   // Title of the question after a recent file is missing.
    home_AskForgetMissing:             string = "Remove it from the file history?"                                  // Question offering to drop the missing file from the history.
    home_ClearOlder:                   string = "Older Than a Month"                                                // Clear of the history entries last opened more than a month ago.
    home_ClearAll:                     string = "Clear All…"                                                        // Clear of the whole history, after a question.
    home_Yesterday:                    string = "yesterday"                                                         // When a file was last opened, the day before today.
    home_Weekdays:                     string = "Sun Mon Tue Wed Thu Fri Sat"                                       // When a file was last opened this week, from Sunday, separated by spaces.
    ui_Unsupported:                    string = "No viewer can show this file."                                     // No viewer claimed the file.
    ui_OpenStopped:                    string = "The file could not be shown."                                      // A viewer refused the file it claimed.
    ui_ViewerError:                    string = "This viewer could not decode the file."                            // Heading above a viewer's exact decoder error.
    ui_ViewAsChoice:                   string = "View as %"                                                         // Action under a viewer's failure showing the file in another viewer, named after it.
    ui_DefaultViewerChoice:            string = "% (Default)"                                                       // First viewer in the selector, restoring the file kind's original reader.
    ui_FailureNotFound:                string = "The file could not be found."                                      // A file that is gone, above the technical detail.
    ui_FailureUnreadable:              string = "The file could not be read."                                       // A file the system or a decoder could not read, above the technical detail.
    ui_FailureFormat:                  string = "The file contains invalid or incomplete data."                     // A malformed or incomplete file.
    ui_FailureUnsupported:             string = "Swag Scope does not support this file format or feature."          // An unsupported format, version, or feature.
    ui_FailureLimit:                   string = "The operation exceeds a supported limit."                          // The file or operation exceeded a decoder limit.
    ui_AboutViewers:                   string = "Supported viewers"                                                 // Heading of the compact about block listing what the application opens.
    ui_HintLens:                       string = "everything else"                                                   // What Ctrl Space opens, on the hint line of a window new to the reader.

    lens_File:            string = "File"               // Lens section of the commands acting on the open file.
    lens_Find:            string = "Find"               // Lens section of the search commands.
    lens_View:            string = "View"               // Lens section of the presentation commands.
    lens_Artwork:         string = "Media Artwork"      // Lens section of the media illustration source commands.
    lens_ViewAs:          string = "View As"            // Lens section listing the viewers that can show the open file.
    lens_Playback:        string = "Playback"           // Lens section of the play modes.
    lens_Folder:          string = "Folder"             // Lens section of the commands of the explored folder.
    lens_InFolder:        string = "In This Folder"     // Lens section listing the files beside the open one.
    lens_InFile:          string = "In This File"       // Lens section listing the lines of the open file that hold the query.
    menu_ThisFile:        string = "This File"          // Command menu submenu of the actions on the open file's path and history entry.
    cmd_OpenLink:         string = "Open Document Link"
    cmd_GoToStructure:    string = "Go to Structure Entry"
    cmd_GoToLine:         string = "Go to Line…"
    lens_GoToLine:        string = "Go to Line %"                   // Lens row going to the line typed after a colon.
    lens_GoToLineColumn:  string = "Go to Line %, Column %"         // Lens row going to the line and column typed as `:line:column`.
    lens_GoToPage:        string = "Go to Page %"                   // Lens row going to the page typed after a colon.
    lens_GoToOffset:      string = "Go to Offset %"                 // Lens row going to the byte offset typed after a colon.
    lens_GoToChapter:     string = "Go to Chapter %"                // Lens row going to the chapter typed after a colon.
    lens_GoToTime:        string = "Go to %"                        // Lens row moving playback to the instant typed after a colon.
    cmd_CopyTime:         string = "Copy Time %"                    // Lens command copying the instant a film or a recording stands at, as its clock writes it.
    cmd_Open:             string = "Open…"                          // Command choosing a file to open.
    cmd_OpenChosen:       string = "Open"                           // Command opening the item chosen in the explored folder.
    cmd_ExtractAll:       string = "Extract All…"                   // Command extracting the whole explored archive to a folder.
    cmd_Extract:          string = "Extract…"                       // Command extracting the chosen member or folder of the archive to a folder.
    cmd_Explore:          string = "Explore Folder"                 // Command showing the folder of the open file as a contact sheet.
    cmd_ReturnToExplorer: string = "Return to Explorer"             // Command returning to the folder after opening one of its files.
    cmd_Reload:           string = "Reload"                         // Command reading the open file again.
    cmd_Quit:             string = "Quit"                           // Command leaving Swag Scope.
    cmd_PreviousFile:     string = "Previous File"                  // Command opening the file before this one in its folder.
    cmd_NextFile:         string = "Next File"                      // Command opening the file after this one in its folder.
    cmd_ClearHistory:     string = "Clear History…"                 // Command emptying the list of recent files, after a confirmation.
    cmd_ClearCaches:      string = "Clear Caches"                   // Command removing stored previews and media lookup caches.
    cmd_Find:             string = "Find in Document"               // Command showing the find bar.
    cmd_FilterFiles:      string = "Filter Files"                   // Command showing the folder filter.
    cmd_FindNext:         string = "Next Match"                     // Command moving to the next occurrence.
    cmd_FindPrevious:     string = "Previous Match"                 // Command moving to the previous occurrence.
    cmd_Information:      string = "Information"                    // Command showing the sheet of readings about the open file.
    cmd_ComputeSha256:    string = "Calculate SHA-256"              // Command calculating the hash of the open file.
    cmd_CancelSha256:     string = "Cancel SHA-256 Calculation"     // Command stopping a calculation in progress.
    cmd_CopySha256:       string = "Copy SHA-256"                   // Command copying the complete hash to the clipboard.
    cmd_FullScreen:       string = "Full Screen"                    // Command filling the monitor with the document.
    cmd_EditLocation:     string = "Type a Location"                // Command turning the explored path into a field.
    cmd_GoToSearchMatch:  string = "Go to Search Match…"
    cmd_SearchResults:    string = "Search Results"            // Command opening the complete result list for the current text query.
    cmd_SearchProjection: string = "Matches Only"              // Command showing search matches in place of the source document.
    cmd_SortName:         string = "Sort by Name"              // Command ordering the explored folder by name.
    cmd_SortType:         string = "Sort by Type"              // Command ordering the explored folder by type.
    cmd_SortSize:         string = "Sort by Size"              // Command ordering the explored folder by size.
    cmd_SortModified:     string = "Sort by Date Modified"     // Command ordering the explored folder by modification date.
    cmd_SortAscending:    string = "Ascending Order"           // Command ordering the explored folder from its first item to its last.
    cmd_SortDescending:   string = "Descending Order"          // Command reversing the order of the explored folder.
    cmd_Options:          string = "Options…"                  // Command opening the options sheet of the viewer.
    cmd_Play:             string = "Play"                      // Command starting playback.
    cmd_Pause:            string = "Pause"                     // Command pausing playback.
    cmd_Stop:             string = "Stop"                      // Command stopping playback and going back to the start.
    cmd_SeekBackward:     string = "Back 10 Seconds"           // Command moving playback back by ten seconds.
    cmd_SeekForward:      string = "Forward 10 Seconds"        // Command moving playback forward by ten seconds.
    cmd_PreviousFrame:    string = "Previous Frame"            // Command stepping a film back by one picture.
    cmd_NextFrame:        string = "Next Frame"                // Command stepping a film forward by one picture.
    cmd_Mute:             string = "Mute"                      // Command silencing playback; checked while it is silent.
    cmd_PlayMode:         string = "Play Mode…"                // Command opening the play mode sheet.
    cmd_ZoomIn:           string = "Zoom In"                   // Command enlarging the document by one notch.
    cmd_ZoomOut:          string = "Zoom Out"                  // Command reducing the document by one notch.
    cmd_ZoomReset:        string = "Actual Size"               // Command showing the document at its own size.
    cmd_ZoomMenu:         string = "Zoom…"                     // Command opening the zoom levels of the viewer.
    board_Automatic:      string = "Automatic"                 // Organization choice reading the tile shape from the folder.
    board_Grid:           string = "Grid"                      // Organization choice arranging tiles in an even grid.
    board_Covers:         string = "Covers"                    // Organization choice arranging tiles as square covers.
    board_Posters:        string = "Posters"                   // Organization choice arranging tiles as upright posters.
    artwork_Online:       string = "Online Artwork"            // Media illustration source using online artwork when available.
    artwork_Local:        string = "Local Previews"            // Media illustration source using local frames and artwork without network lookups.
    sort_Name:            string = "By name"                   // Quiet sort menu of the explored folder, ordered by name.
    sort_Type:            string = "By type"                   // Quiet sort menu of the explored folder, ordered by type.
    sort_Size:            string = "By size"                   // Quiet sort menu of the explored folder, ordered by size.
    sort_Modified:        string = "By date"                   // Quiet sort menu of the explored folder, ordered by date.
    sort_Created:         string = "By creation"               // Quiet sort menu of the explored folder, ordered by creation date.
    sort_Accessed:        string = "By access"                 // Quiet sort menu of the explored folder, ordered by last access.
    sort_Attributes:      string = "By attributes"             // Quiet sort menu of the explored folder, ordered by attributes.
    sort_Dimensions:      string = "By dimensions"             // Quiet sort menu of the explored folder, ordered by picture size.
    sort_Lines:           string = "By lines"                  // Quiet sort menu of the explored folder, ordered by number of lines.

    dlg_TitleOpen:  string = "Open a File"     // Title of the open dialog.
    dlg_ButtonOpen: string = "Open"            // Confirmation button of the open dialog.
    dlg_AllFiles:   string = "All Files"       // Filter matching every extension.

    // What each command is for, shown by the lens under the command line.
    help_Open:                     string = "Open a file in Swag Scope."
    help_Explore:                  string = "Browse the folder of the current file."
    help_Print:                    string = "Print the current document."
    help_Close:                    string = "Close the current file."
    help_FullScreen:               string = "Show the window full screen, or leave full screen."
    help_GeneralOptions:           string = "Open the general options of Swag Scope."
    help_ViewerChoose:             string = "Choose which viewer shows the current file."
    help_TextSetZoom:              string = "Set the zoom of the text, as a percentage."
    help_TextBookmarkGoTo:         string = "Jump to a bookmark of the text."
    help_TextHistoryBack:          string = "Go back to the previous position in the text."
    help_TextHistoryForward:       string = "Go forward to the next position in the text."
    help_TextBookmarkAdd:          string = "Bookmark the current position in the text."
    help_TextBookmarkPrevious:     string = "Jump to the previous bookmark."
    help_TextBookmarkNext:         string = "Jump to the next bookmark."
    help_TextBookmarkClear:        string = "Remove every bookmark of the text."
    help_TextBookmarkRename:       string = "Rename a bookmark of the text."
    help_TextWrap:                 string = "Wrap long lines at the width of the window instead of scrolling sideways."
    help_TextNumbers:              string = "Show line numbers beside the text."
    help_TextBlanks:               string = "Show spaces and tabs as visible marks."
    help_TextTabWidth2:            string = "Show a tab as 2 columns wide."
    help_TextTabWidth4:            string = "Show a tab as 4 columns wide."
    help_TextTabWidth8:            string = "Show a tab as 8 columns wide."
    help_TextMonospace:            string = "Show the text in a monospace font."
    help_ViewerZoomIn:             string = "Zoom the view in."
    help_ViewerZoomOut:            string = "Zoom the view out."
    help_ViewerZoomReset:          string = "Show the content at its actual size."
    help_TextZoomMenu:             string = "Open the zoom choices of the text."
    help_TextOptions:              string = "Open the options of the text viewer."
    help_FileOpenSibling:          string = "Open another file of the same folder."
    help_ViewerRevealOffset:       string = "Go to a line of the text."
    help_Reload:                   string = "Read the file again from disk."
    help_PreviousFile:             string = "Show the previous file of the folder."
    help_NextFile:                 string = "Show the next file of the folder."
    help_InformationComputeSha256: string = "Calculate the SHA-256 hash of the file."
    help_FileOpenDefault:          string = "Open the file with the application the system associates with it."
    help_FileOpenWith:             string = "Choose another application to open the file with."
    help_FileLocate:               string = "Show the file in its folder."
    help_FileCopyPath:             string = "Copy the full path of the file to the clipboard."
    help_FileCopyName:             string = "Copy the name of the file to the clipboard."
    help_FileForget:               string = "Remove the file from the history of opened files."
    help_FileOpenLink:             string = "Open the document this link points to."
    help_SameKind:                 string = "When moving to another file, skip the files of a different kind."
    help_FileCopyFacts:            string = "Copy the properties of the file to the clipboard."
    help_ClearHistory:             string = "Forget every recently opened file."
    help_ExploreOpenPlace:         string = "Choose a place to browse."
    help_Places:                   string = "Choose a place to browse."
    help_ExploreOnlineMovies:      string = "Fetch movie posters and details from the internet for the files shown."
    help_ExploreOnlineMusic:       string = "Fetch music covers and details from the internet for the files shown."
    help_GoToLine:                 string = "Go to a line of the text."
    help_Find:                     string = "Search the document for a text."
    help_FindNext:                 string = "Go to the next match of the search."
    help_FindPrevious:             string = "Go to the previous match of the search."
    help_SearchMatch:              string = "Jump to one of the matches of the search."
    help_SearchMatchCase:          string = "Tell upper and lower case apart in the search."
    help_SearchWholeWord:          string = "Match only whole words in the search."
    help_SearchRegularExpression:  string = "Read the search as a regular expression."
    help_Information:              string = "Show the information panel of the file."
    help_PlayOnce:                 string = "Stop when the file ends."
    help_PlayRepeat:               string = "Play the file again when it ends."
    help_PlayFolder:               string = "When the file ends, play the next file of the folder."
    help_PlayShuffle:              string = "When the file ends, play a random file of the folder."
    help_About:                    string = "Show the version and the credits of Swag Scope."
    help_Quit:                     string = "Quit Swag Scope."
    help_Encoding:                 string = "Read the text of the file with this character encoding."
}

private const FrenchStringsName = "lang/fr/scope.tweak"
private const FrenchStrings     = #include("../datas/lang/fr/scope.tweak")

private var g_AppStrings: AppStrings

// Returns the visible strings of Swag Scope in the active language.
func appStrings()->*const AppStrings => ref g_AppStrings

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
    default:                                                         return null
    }
}

// Registers the Swag Scope string table and its embedded translations.
//
// The resource is published before the table is registered: [[Gui.registerStrings]] translates a
// table only after it can find that table's translation file.
func registerAppStrings(bundle: *Core.Resources.Bundle)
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
