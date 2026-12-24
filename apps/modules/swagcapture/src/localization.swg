#global public

using Core, Gui

// Visible strings of Swag Capture.
//
// The declared values are the reference English wording, and each field is one
// translatable key. Translations live in `datas/lang/<tag>/capture.tweak`; a key a
// language file omits keeps its reference value. Read the active table through
// [[appStrings]]; never keep a copy across a language switch.
struct AppStrings
{
    // Alternative phrases for command discovery; semicolons separate complete phrases.
    search_Capture: string = "screenshot;screen grab;capture region"
    search_Export:  string = "export image;save screenshot"
    search_Library: string = "history;previous screenshots;gallery"

    ui_MenuFile:                  string = "File"
    ui_MenuCapture:               string = "Capture"
    ui_MenuCaptureSetup:          string = "Capture Setup"
    ui_AfterPictureCapture:       string = "After Image Capture"     // Heading of the destination choices in the hub.
    ui_HubMoreCaptures:           string = "More Captures"           // Opens the hub's additional targets.
    ui_HubLastCopied:             string = "Last Capture Copied"
    ui_HubBackToCaptures:         string = "Back to Capture"     // Returns to the compact hub.
    ui_MenuLinkedFile:            string = "Linked File"
    ui_MenuCaptureFile:           string = "Capture File"
    ui_MenuObject:                string = "Object"
    ui_MenuEdit:                  string = "Edit"
    ui_MenuImage:                 string = "Image"
    ui_MenuView:                  string = "View"
    ui_MenuAlign:                 string = "Align"
    ui_MenuArrange:               string = "Arrange"
    ui_AllCaptures:               string = "All Items"
    ui_ImageBadge:                string = "IMAGE"
    ui_CommaSeparatedTags:        string = "Tags separated by commas"
    ui_Search:                    string = "Search"
    ui_NoMatchingFonts:           string = "No matching fonts"     // Empty result of the font picker search.
    ui_BarView:                   string = "View"
    ui_Overlays:                  string = "Overlays"
    ui_ThumbnailSize:             string = "Thumbnail Size"     // Option choosing how large the thumbnails of the library are.
    ui_SortBy:                    string = "Sort By"            // Option choosing the order of the library.
    ui_FilterContent:             string = "Content"            // Filter on what kind of item the library shows.
    ui_FilterRating:              string = "Rating"             // Filter on the rating of the captures.
    ui_FilterLinks:               string = "Linked Images"      // Filters on the state of the images linked to captures.
    ui_BarFilter:                 string = "Filter"
    ui_BarFolders:                string = "Folders"
    ui_ApplyQuickStyle:           string = "Apply Quick Style"
    ui_RenameQuickStyle:          string = "Rename Quick Style…"                   // Names a quick style.
    ui_ReplaceQuickStyle:         string = "Replace with Current Style"            // Gives a quick style the style of the tool or the selection.
    ui_KeepCurrentQuickStyle:     string = "Keep Current Style as Quick Style"     // Saves the current tool or selection style as a preset.
    ui_QuickStyleTip:             string = "% · right-click to rename, replace or remove it"     // Tooltip of a quick style: its name, and what its menu offers.
    ui_QuickStyleName:            string = "Name of the quick style"               // Prompt of the quick-style rename dialog.
    dlg_TitleRenameQuickStyle:    string = "Rename Quick Style"                    // Title of the quick-style rename dialog.
    ui_RemoveQuickStyle:          string = "Remove Quick Style"
    ui_SectionEditor:             string = "Editor"
    ui_SectionApplication:        string = "Application"
    ui_DetailFile:                string = "File"
    ui_DetailLinkedImage:         string = "Linked Image"
    ui_DetailLinkedVideo:         string = "Linked Video"
    ui_DetailImageSize:           string = "Image Size"
    ui_DetailCapturedAt:          string = "Captured"
    ui_DetailApplication:         string = "Application"
    ui_DetailWindowTitle:         string = "Window"
    ui_DetailExecutable:          string = "Executable"
    ui_DetailWindowClass:         string = "Window Class"
    ui_DetailTags:                string = "Tags"
    ui_DetailRating:              string = "Rating"
    ui_DetailFileSize:            string = "File Size"
    ui_Width:                     string = "Width"
    ui_Height:                    string = "Height"
    ui_KeepRatio:                 string = "Keep Ratio"
    ui_Anchor:                    string = "Anchor"
    ui_AnchorVertical:            string = "Vertical Anchor"           // How the lines of a text stand down its box, in the mini-bar.
    ui_Frozen:                    string = "Selection frozen"          // Persistent status in the editor strip; clicking it releases the forms.
    ui_ShortcutsUnavailable:      string = "Shortcuts unavailable"     // Persistent status beside Capture when a global key is taken.
    ui_CaptureShortcuts:          string = "Capture shortcuts"         // Heading above the unavailable key names.
    ui_HubRecord:                 string = "Record"     // Section of the hub listing what records the screen.
    ui_Desktop:                   string = "Desktop"
    ui_MyImages:                  string = "My Images"
    ui_CommonImages:              string = "Images"
    ui_MyVideos:                  string = "My Videos"
    ui_CommonVideos:              string = "Videos"
    dlg_TitleOptions:             string = "Options"
    dlg_TitleDetails:             string = "Details"
    dlg_TitleLoadMedia:           string = "Open Media"
    dlg_TitleSaveAsImage:         string = "Save as Image"
    dlg_TitleSaveAsVideo:         string = "Save as Video"
    dlg_TitleExportCut:           string = "Export Video Cut"
    dlg_TitleChooseLibrary:       string = "Choose Library Folder"
    dlg_TitleBrowseFolder:        string = "Browse Image Folder"
    dlg_TitleEditTags:            string = "Edit Tags"
    dlg_TitleExportCaptures:      string = "Export Captures"
    dlg_TitleMoveCaptures:        string = "Move Captures"
    dlg_TitleResizeImage:         string = "Resize Image"
    dlg_TitleExpandImage:         string = "Expand Image"
    dlg_TitleExpandCapture:       string = "Expand Canvas"
    dlg_BtnCreate:                string = "Create"
    dlg_BtnResize:                string = "Resize"
    dlg_BtnLoad:                  string = "Load"
    dlg_BtnSave:                  string = "Save"
    dlg_BtnExport:                string = "Export"
    dlg_BtnMove:                  string = "Move"
    msg_RemoveAssociation:        string = "This will remove the image association."
    msg_DeleteCaptures:           string = "The selected captures move to the recycle bin, where they can be restored."
    msg_EraseTrash:               string = "This will permanently erase every capture in the recycle bin."
    msg_EraseSelected:            string = "The selected captures will be permanently erased."
    msg_OverwriteLinked:          string = "This will overwrite the original file."
    ui_DoNotAskAgain:             string = "Do not ask again"     // Option of a confirmation that turns it off.
    ui_CaptureName:               string = "Capture name"         // Field of the capture rename dialog.
    msg_FailedDuplicate:          string = "Failed to duplicate capture"
    msg_FailedLocateCapture:      string = "Failed to locate capture file"
    msg_FailedLocateLinked:       string = "Failed to locate linked image"
    msg_FailedLocateLinkedVideo:  string = "Failed to locate linked video"
    msg_MissingFrames:            string = "The recording media is missing or was replaced"
    msg_RecordingPlaybackFailed:  string = "The recording could not be played."
    msg_FailedSaveFile:           string = "Failed to save file"
    msg_FailedSaveCapture:        string = "Failed to save capture file: %"
    msg_FailedRename:             string = "Failed to rename capture"
    msg_FailedCopyCapture:        string = "Failed to copy capture"
    msg_FailedPinCapture:         string = "Failed to pin capture"
    msg_Saved:                    string = "Saved"                       // Toast after an image was written to a file, with its name.
    msg_Copied:                   string = "Copied to the clipboard"     // Toast after an image was copied.
    msg_Pinned:                   string = "Pinned on the screen"        // Toast after a capture was pinned on the screen.
    act_Show:                     string = "Show"                        // Action of the saved toast: shows the file in its folder.
    act_Pin:                      string = "Pin"                         // Pins the capture on the screen, from the in-place editor.
    act_InpEditor:                string = "Open in Editor"
    act_InpSave:                  string = "Save…"     // Saves the capture as an image file, from the in-place editor.
    act_InpCopy:                  string = "Copy"      // Copies the capture and closes the in-place editor.
    act_InpCopyAndQuit:           string = "Copy and Quit"
    act_InpDestinations:          string = "Capture Destinations"
    hint_Save:                    string = "save"                            // What Ctrl+S does in the in-place editor.
    hint_CalloutTail:             string = "Drag the point of the tail to aim it"     // Hint while the words of a callout are typed in place.
    hint_NewLine:                 string = "new line"                        // What Enter does while the words of a form are typed in place.
    hint_Nudge:                   string = "nudge"                           // What the arrows do to the selection.
    hint_NudgeFar:                string = "nudge ×10"                       // What the arrows held with Shift do to it.
    hint_Duplicate:               string = "duplicate"                       // What Ctrl+D does to the selection.
    hint_Delete:                  string = "delete"                          // What Delete does to the selection.
    hint_TypeWords:               string = "type the words"                  // What Enter does to a selected form with words.
    hint_Record:                  string = "record"                          // What Enter does to a zone waiting to be recorded.
    hint_KeepText:                string = "keep the text"                   // What Ctrl+Enter does while the words of a form are typed in place.
    ui_Common:                    string = "Common"                          // Section of the inspector holding what several objects share.
    ui_NoColor:                   string = "none"                            // Value of a colour row whose colour is fully transparent.
    ui_MediaPicture:              string = "Picture"                         // What an area capture keeps by default, named on the aiming overlay.
    ui_MediaAnimation:            string = "GIF"                             // An area capture kept as an animation, named on the aiming overlay.
    ui_MediaVideo:                string = "Video"                           // An area recorded to an MP4 file.
    ui_Mp4Video:                  string = "MP4 video"                       // File-dialog format for a video export.
    ui_AimCursor:                 string = "Cursor"                          // Option of the aiming overlay keeping the cursor in the capture.
    ui_AimScreen:                 string = "Screen %"                        // Monitor selected for video recording.
    ui_AimAllScreens:             string = "All screens"                     // Records the whole virtual desktop when chosen explicitly.
    ui_AimCountdown:              string = "Countdown"                       // Option of the aiming overlay counting down before a recording.
    ui_AimRate:                   string = "% fps"                           // Cadence shown on the recording bar.
    tip_AimRate:                  string = "Change recording frame rate"     // Action of the cadence control.
    ui_AimQuality:                string = "Quality: %"                      // Video quality shown on the recording bar.
    tip_AimQuality:               string = "Change video quality: Maximum keeps every pixel in a very large file, Balanced suits long recordings, Compact makes the smallest file"     // Action of the quality control.
    ui_AimNoSound:                string = "No sound in a GIF"               // Why the sound of a recording is out of reach on the aiming overlay.
    ui_AimMicrophone:             string = "Microphone"                      // Separate microphone track in a video recording.
    ui_AimSystemSound:            string = "System sound"                    // Separate system-output track in a video recording.
    ui_AimSoundUnavailable:       string = "Sound capture needs Windows"     // Platform limitation of native sound capture.
    ui_AimAnchored:               string = "Follow %"                        // The selected area follows the named window.
    tip_AimAnchored:              string = "Keep the area aligned with this window when it moves."
    ui_AimDetached:               string = "Fixed area"     // An area stays at screen coordinates while recording.
    ui_AimPictureDraft:           string = "Annotations kept for Picture"
    ui_AimRecord:                 string = "Record"              // Action of the aiming overlay starting a recording.
    ui_AimReady:                  string = "Ready to Record"     // The live-area preparation is waiting for Record.
    hint_AimWindow:               string = "hold for window"     // W temporarily aims at the window under the pointer.
    hint_AimAttach:               string = "follow window"       // A opts a drawn area into following its window.
    msg_FailedCaptureScreen:      string = "Failed to capture the screen"
    msg_TrayUnavailable:          string = "The notification area could not show the Swag Capture icon."
    msg_ResidentTitle:            string = "Swag Capture is still running."
    msg_ResidentText:             string = "Open the capture menu from the Swag Capture icon in the notification area."
    msg_FailedRecordScreen:       string = "The recording could not be written"
    msg_VideoKeptAfterError:      string = "Recording stopped after an error; the video file was kept"
    msg_RecoveredVideo:           string = "An interrupted video recording was restored to the library"
    msg_RecoveredVideos:          string = "% interrupted video recordings restored to the library"
    msg_FailedRecoverVideos:      string = "Could not check interrupted video recordings"
    msg_VideoStoppedForStorage:   string = "Recording stopped because the destination is nearly full"
    msg_VideoExportDifferentFile: string = "Choose another file for the exported video. The original belongs to this capture."
    tip_VideoPauseUnavailable:    string = "Pause is unavailable for video"
    ui_DroppedFrames:             string = "% frames were dropped"     // A toast after a recording whose cadence could not be kept.
    ui_DroppedCount:              string = "· % missed"                // A running count in the recording pill.
    tip_WaitingForWindow:         string = "Waiting for window"        // Pause command while an attached window is hidden.
    msg_FailedLoadFile:           string = "Failed to load file: %"
    msg_FailedOpenLibrary:        string = "Cannot open the library folder"
    msg_FailedSaveMetadata:       string = "Cannot save capture metadata"
    msg_FailedExportCaptures:     string = "Cannot export the selected captures"
    msg_ExportingCaptures:        string = "Exporting selected captures…"
    msg_RecordingEdited:          string = "The file was not replaced: the recording was edited meanwhile"
    msg_CopyingRecording:         string = "Preparing the recording to copy…"
    msg_ExportedCaptures:         string = "Selected captures exported"
    msg_FailedMoveCaptures:       string = "Some captures could not be moved. They are still where they were."
    msg_FailedDeleteCaptures:     string = "Some captures could not be deleted. They are still in the recycle bin."
    msg_FailedRestoreCaptures:    string = "Some captures could not be restored. They are still in the recycle bin."
    msg_ShortcutsUnavailableHelp: string = "Another app may own these keys. Restart Swag Capture to try again."
    msg_ResetStyles:              string = "This will reset the styles to the default values."     // Confirmation before restoring the default quick styles.
    dlg_TitleRenameCapture:       string = "Rename Capture"     // Title of the capture rename dialog.
    ui_Outline:                   string = "Outline"            // Label of the outline thickness slider.
    ui_PropFill:                  string = "Fill"               // Fill color swatch of the tool panel.
    ui_PropOutline:               string = "Outline"            // Outline color swatch of the tool panel.
    act_SetColor:                 string = "Set Color"
    act_SetStyleChoice:           string = "Set Style Choice"
    act_SetImageKind:             string = "Set Image Kind"
    act_SetStepNumber:            string = "Set Step Number"
    act_SetTextAlignment:         string = "Set Text Alignment"
    ui_PropColor:                 string = "Color"         // Stroke color swatch, for the forms that have no fill.
    ui_PropStart:                 string = "Start"         // Start cap of a line or an arrow.
    ui_PropEnd:                   string = "End"           // End cap of a line or an arrow.
    ui_PropDash:                  string = "Dash"          // Dash pattern of a stroke.
    ui_PropStyle:                 string = "Style"         // Section of the glyph choices: the kind of a shape, its dashes, the ends of a line.
    ui_PropPosition:              string = "Position"      // Category of the position and size rows.
    ui_PropTime:                  string = "Time"          // Category of an animation form's visible span.
    ui_PropSize:                  string = "Size"          // Size row of the position category.
    ui_ResetSteps:                string = "Reset"         // Restarts the numbered-step counter.
    ui_OneObject:                 string = "1 object"      // Detail of the inspector title when one object is selected.
    ui_Objects:                   string = "% objects"     // Inspector title when several objects are selected, with their count.

    // How many objects of one kind a selection holds, as "singular|plural" words around the count;
    // the inspector details a selection of several objects with them, such as "2 rectangles · 1 text".
    kind_Rectangle:               string = "Rectangle"     // Name of a rectangle in the layers of the inspector.
    kind_RoundRectangle:          string = "Rounded Rectangle"
    kind_Ellipse:                 string = "Ellipse"     // Name of an ellipse in the layers of the inspector.
    count_Rectangle:              string = "% rectangle|% rectangles"
    count_Ellipse:                string = "% ellipse|% ellipses"
    count_Arrow:                  string = "% arrow|% arrows"
    count_Line:                   string = "% line|% lines"
    count_Polygon:                string = "% polygon|% polygons"
    count_Text:                   string = "% text|% texts"
    count_Callout:                string = "% callout|% callouts"
    count_Draw:                   string = "% drawing|% drawings"
    count_Highlight:              string = "% highlight|% highlights"
    count_PixSel:                 string = "% selection|% selections"
    count_Step:                   string = "% step|% steps"
    count_Image:                  string = "% image|% images"
    count_Object:                 string = "% object|% objects"
    ui_NextObjects:               string = "new objects"               // Detail of the inspector title when nothing is selected: the tool's settings apply to what is drawn next.
    ui_LibraryEmpty:              string = "No captures here yet."     // Sentence of a library folder that holds nothing.
    ui_LibraryNoMatch:            string = "No capture matches the filters or the search."     // Sentence of a library page the filters emptied.
    lens_Tools:                   string = "Tools"                     // Lens section of the drawing tools.
    lens_Recent:                  string = "Recent"                    // Lens section of the recent captures.
    lens_Selection:               string = "Selection"                 // Lens section of the actions of the selected shapes, at rest.
    lens_LibraryLink:             string = "Library →"                 // Link ending the recent captures of the lens: opens the library.
    lens_Dates:                   string = "Dates"                     // Lens section of the dates the library can be narrowed to.
    hint_Cancel:                  string = "cancel"                    // What Escape does on the area overlay.
    act_OpenLens:                 string = "Search Commands"           // Opens the lens.
    act_ShowInspector:            string = "Properties"                // Folds or unfolds the inspector.
    act_ShowRecent:               string = "Recent Captures"           // Shows or hides the strip of recent captures.
    act_ResetSteps:               string = "Reset Step Numbers"        // Restarts the numbering of the step markers at 1.
    tip_PlayAnimation:            string = "Play"                      // Command of the timeline of an animation.
    tip_PrivateMedia:             string = "Private media from Swag Vault"
    tip_PauseAnimation:           string = "Pause"     // Command of the timeline of an animation.
    tip_TimelineContext:          string = "Right-click for timeline actions"     // Opens the timeline's context menu.
    tip_MarkVideoCut:             string = "Mark the start or end of the video cut"
    tip_VideoCutTimeline:         string = "Striped sections will be removed. Right-click for timeline actions."
    tip_PauseRecording:           string = "Pause"                                                         // Command of the recording pill.
    tip_ResumeRecording:          string = "Resume"                                                        // Command of the recording pill.
    tip_StopRecording:            string = "Stop and keep"                                                 // Command of the recording pill.
    tip_CancelRecording:          string = "Cancel the recording"                                          // Command of the recording pill.
    tip_AllQuickStyles:           string = "All Styles"                                                    // The chip opening every quick style of the tool.
    tip_AddQuickStyle:            string = "Keep the current style as a quick style"                       // The chip after the quick styles of the inspector.
    tip_QuickStyleActions:        string = "Right-click to rename, replace or remove this quick style"     // Actions available for an unnamed preset.
    ui_RecentColors:              string = "Recent"                                                        // Section of the colour popover: the colours used last.
    ui_Palette:                   string = "Palette"                                                       // Section of the colour popover: the palette.
    ui_Layers:                    string = "Layers"                                                        // Section of the inspector listing the objects of the capture.
    ui_PosX:                      string = "X"                                                             // Letter of the horizontal position of an object.
    ui_PosY:                      string = "Y"                                                             // Letter of the vertical position of an object.
    ui_PosW:                      string = "W"                                                             // Letter of the width of an object.
    ui_PosH:                      string = "H"                                                             // Letter of the height of an object.
    ui_TimeStart:                 string = "Start (s)"                                                     // Beginning of a form's visible span, in seconds.
    ui_TimeEnd:                   string = "End (s)"                                                       // End of a form's visible span, in seconds.
    hint_AllProperties:           string = "all properties"                                                // What the key of the folded inspector opens, on the hint line.
    hint_ToolSelect:              string = "Click an object to choose it, drag around several"             // Hint of the selection tool.
    hint_ToolShape:               string = "Drag to draw a rectangle or an ellipse"                        // Hint of the shape tool.
    hint_ToolArrow:               string = "Drag to draw an arrow"                                         // Hint of the arrow tool.
    hint_ToolLine:                string = "Drag to draw a line"                                           // Hint of the line tool.
    hint_ToolPolygon:             string = "Drag to draw the first edge"                                   // Hint of the polygon tool.
    hint_PolygonPoints:           string = "Click to add a point. Double-click to close the polygon."
    hint_ToolText:                string = "Drag to place a text"                     // Hint of the text tool.
    hint_ToolCallout:             string = "Drag to place a callout, then drag the point of its tail to aim it"     // Hint of the callout tool.
    hint_ToolDraw:                string = "Drag to draw freehand"                    // Hint of the drawing tool.
    hint_ToolHighlight:           string = "Drag over what to highlight"              // Hint of the highlight tool.
    hint_ToolImage:               string = "Drag to place a picture or an effect"     // Hint of the image tool.
    hint_ToolPixSel:              string = "Drag to choose pixels"                    // Hint of the pixel selection tool.
    hint_ToolFavorites:           string = "Pick a style, then drag to draw it"       // Hint of the favorites tool.
    hint_ToolStep:                string = "The next click places %"                  // Hint of the step tool, with the next number.
    act_CaptureMonitor:           string = "Capture Screen %"                         // Capture one screen, numbered from 1.
    act_CaptureMonitorSize:       string = "Capture Screen % · % × %"                 // Capture one screen, numbered from 1, with its size.
    act_ActualSize:               string = "Actual Size"
    act_Arrow:                    string = "Arrow"
    act_BigView:                  string = "Big View"
    act_Callout:                  string = "Callout"
    act_CaptureActiveWindow:      string = "Capture Active Window"
    act_CaptureArea:              string = "Capture Area"
    act_CopyAreaAndQuit:          string = "Copy Area and Quit"
    act_RecordAnimation:          string = "Record an Animation"         // Records a short animated picture of an area.
    act_RecordVideo:              string = "Record Video"                // Records an MP4 of an area, with selected sound tracks.
    act_RecordScreen:             string = "Record Screen"               // Chooses a monitor before recording an MP4.
    act_RecordActiveWindow:       string = "Record Active Window"        // Records the foreground window as an MP4.
    act_RecordMonitor:            string = "Record Screen %"             // Records one numbered screen.
    act_RecordMonitorSize:        string = "Record Screen % · % × %"     // Records one screen, with its size.
    act_RecordingScreenChoice:    string = "Choose Recording Screen…"
    act_StopRecording:            string = "Stop Recording"     // The same command while a recording runs.
    lens_Timeline:                string = "Timeline"           // Section of the lens holding the commands of an animation.
    act_PlayAnimation:            string = "Play"               // Plays an animation in the editor.
    act_PauseAnimation:           string = "Pause"              // Pauses an animation in the editor.
    act_PreviousFrame:            string = "Previous Frame"     // Steps the playhead back one frame.
    act_NextFrame:                string = "Next Frame"         // Steps the playhead forward one frame.
    act_SeekBackward:             string = "Back 10 Seconds"
    act_SeekForward:              string = "Forward 10 Seconds"
    act_ShowFromHere:             string = "Show From Here"           // The selected forms appear at the playhead.
    act_ShowUntilHere:            string = "Show Until Here"          // The selected forms disappear at the playhead.
    act_ShowAlways:               string = "Show All the Time"        // The selected forms show for the whole animation.
    act_TrimStart:                string = "Set Video Start Here"     // The kept part of a recording starts at the playhead.
    act_TrimEnd:                  string = "Set Video End Here"       // The kept part of a recording ends at the playhead.
    act_CutStart:                 string = "Start Here"
    act_CutEnd:                   string = "End Here"
    act_ExportCut:                string = "Export Cut…"
    act_ReplaceVideo:             string = "Replace…"
    act_ReplaceLinkedVideo:       string = "Replace Linked Video…"
    act_CancelCutExport:          string = "Cancel Export"
    ui_KeptDuration:              string = "Keep %"
    ui_ExportingCut:              string = "Exporting the cut…"
    ui_ExportingVideo:            string = "Converting video: % / % frames"
    ui_ExportingAnimation:        string = "Exporting animation: % / % frames"
    ui_CopyingVideo:              string = "Copying video: % / % bytes"
    ui_PreservingVideo:           string = "Keeping video passages: % / % frames"
    act_KeepAll:                  string = "Keep the Whole Recording"     // Undoes the trimming of an animation.
    act_CancelRecording:          string = "Cancel the Recording"         // Abandons the recording in progress.
    act_CaptureFullScreen:        string = "Capture Full Screen"
    act_CaptureLastArea:          string = "Capture Last Area"
    act_CaptureCursor:            string = "Capture Mouse Cursor"
    act_Clear:                    string = "Clear"
    act_ClearInsideImage:         string = "Clear Inside Image"
    act_CopyImage:                string = "Copy Image"     // Short name of Copy Image to Clipboard, in the top strip.
    act_CopyAnimation:            string = "Copy GIF"       // Short name of Copy Image to Clipboard for an animation.
    act_CopyAnimationToClipboard: string = "Copy the Animation as a GIF File"     // Copy Image to Clipboard for an animation.
    act_CopyVideo:                string = "Copy Video"
    act_CopyVideoToClipboard:     string = "Copy Video as an MP4 File"
    act_CopyImageToClipboard:     string = "Copy Image to Clipboard"
    act_Copy:                     string = "Copy"
    act_Cut:                      string = "Cut"
    act_DelayDuration:            string = "Delay Before Capture (%)"     // The capture menu entry, with the wait in force.
    act_DelayBefore:              string = "Delay Before Capture"
    count_Seconds:                string = "% Second|% Seconds"     // A wait before a capture, as the menu lists it.
    act_NoDelay:                  string = "No Delay"
    act_DeletePermanently:        string = "Delete Permanently"
    act_Delete:                   string = "Delete"
    act_DeleteCapture:            string = "Delete Capture"        // Full name of Delete for the whole capture, as the lens lists it beside Delete for the selection.
    act_DuplicateCapture:         string = "Duplicate Capture"     // Full name of Duplicate for the whole capture.
    act_DeselectAll:              string = "Deselect All Objects"
    act_FilterNoLinked:           string = "Doesn't Have Linked Image"
    act_ExpandCapture:            string = "Expand Canvas…"     // Grows the canvas around the picture.
    act_ExpandImage:              string = "Expand Image…"
    act_Draw:                     string = "Draw"
    act_Duplicate:                string = "Duplicate"
    act_EditInPlace:              string = "Annotate Capture in Place"
    act_EmptyRecycleBin:          string = "Empty Recycle Bin"
    act_Favorites:                string = "Favorites"
    act_Fill:                     string = "Fill"
    act_FileDetails:              string = "File Details"
    act_LibraryPrevious:          string = "Select Previous Library Item"
    act_LibraryNext:              string = "Select Next Library Item"
    act_LibraryAbove:             string = "Select Library Item Above"
    act_LibraryBelow:             string = "Select Library Item Below"
    act_LibraryFirst:             string = "Select First Library Item"
    act_LibraryLast:              string = "Select Last Library Item"
    act_SearchLibrary:            string = "Search Library"
    act_OpenSelected:             string = "Open"
    act_LocateImage:              string = "Show Image in Folder"
    act_EditTags:                 string = "Edit Tags…"
    act_ExportSelected:           string = "Export Selected…"
    act_MoveSelected:             string = "Move to Folder…"     // Moves the chosen captures of the library to another folder.
    act_FavoriteCapture:          string = "Favorite"
    act_Rating:                   string = "Rating"
    act_NoRating:                 string = "No Rating"
    act_Rating1:                  string = "1 Star"
    act_Rating2:                  string = "2 Stars"
    act_Rating3:                  string = "3 Stars"
    act_Rating4:                  string = "4 Stars"
    act_Rating5:                  string = "5 Stars"
    act_ShowRatings:              string = "Ratings"
    act_ShowLinkMarkers:          string = "Link Markers"
    act_BrowseFolder:             string = "Browse Another Folder…"     // Shows the images of any folder in the library page.
    act_OpenLibraryFolder:        string = "Back to Library"            // Shows the captures of the library again, after another folder.
    act_ChooseLibraryFolder:      string = "Change Library Folder…"     // Chooses the folder the library keeps its captures in.
    act_UseDefaultLibrary:        string = "Reset Library Folder"       // Keeps the captures in the default folder again.
    act_Application:              string = "Application"
    act_AllApplications:          string = "All Applications"
    act_Tags:                     string = "Tags"
    act_AllTags:                  string = "All Tags"
    act_ResetFilters:             string = "Clear Filters"
    act_FilterAllItems:           string = "All Items"
    act_FilterCaptures:           string = "Captures"
    act_FilterScreenCaptures:     string = "Screen Captures"
    act_FilterImportedCaptures:   string = "Imported Captures"
    act_FilterImages:             string = "External Images"
    act_FilterAnimations:         string = "Recordings"     // Library filter keeping GIF and video captures.
    act_FilterFavorites:          string = "Favorites Only"
    act_FilterAnyRating:          string = "Any Rating"
    act_FilterRating1:            string = "At Least 1 Star"
    act_FilterRating2:            string = "At Least 2 Stars"
    act_FilterRating3:            string = "At Least 3 Stars"
    act_FilterRating4:            string = "At Least 4 Stars"
    act_FilterRating5:            string = "5 Stars"
    act_SortCapturedAt:           string = "Capture Time"
    act_SortModified:             string = "Modified Time"
    act_SortName:                 string = "Name"
    act_SortApplication:          string = "Application"
    act_SortWindowTitle:          string = "Window Title"
    act_SortDimensions:           string = "Image Dimensions"
    act_SmallerImagesFirst:       string = "Smaller Images First"
    act_SortFileSize:             string = "File Size"
    act_FitToView:                string = "Fit to View"
    act_Flatten:                  string = "Flatten"
    act_FlattenAll:               string = "Flatten All"
    act_FlipImage:                string = "Flip Vertically"
    act_FreezeSelection:          string = "Freeze Selection"
    act_Group:                    string = "Group"
    act_MirrorImage:              string = "Flip Horizontally"
    act_FilterHasLinked:          string = "Has Linked Image"
    act_HideEditorBefore:         string = "Hide Editor Before Capture"
    act_HideOutsideBox:           string = "Hide Outside Box"
    act_Highlight:                string = "Highlight"
    act_InvertOrder:              string = "Invert Order"
    act_InvertSelection:          string = "Invert Selection"
    act_Library:                  string = "Library"
    act_Line:                     string = "Line"
    act_LocateCaptureFile:        string = "Locate Capture File"
    act_LocateLinkedImage:        string = "Locate Linked Image"
    act_LocateLinkedVideo:        string = "Locate Linked Video"     // Shows the MP4 of a video capture in the file explorer.
    act_MediumView:               string = "Medium View"
    act_Minimize:                 string = "Minimize to Notification Area"     // Hides the window and the hub; the icon stays.
    act_NudgeLeft:                string = "Nudge Left (% px)"
    act_NudgeRight:               string = "Nudge Right (% px)"
    act_NudgeUp:                  string = "Nudge Up (% px)"
    act_NudgeDown:                string = "Nudge Down (% px)"
    act_MoveBackward:             string = "Move Backward"
    act_MoveForward:              string = "Move Forward"
    act_NewFromClipboard:         string = "New from Clipboard"
    act_NoImageInClipboard:       string = "No image in the clipboard"
    act_NothingToPaste:           string = "Nothing to paste"
    act_NewImage:                 string = "New Image"
    act_OldestFirst:              string = "Oldest First"
    act_OpenImage:                string = "Open Image or Video…"
    act_Options:                  string = "Options…"
    act_PasteInsideImage:         string = "Paste Inside Image"
    act_Paste:                    string = "Paste"
    act_PixSel:                   string = "Pixel Selection"
    act_Polygon:                  string = "Polygon"
    act_Quit:                     string = "Quit"
    act_RecycleBin:               string = "Recycle Bin"
    act_Redo:                     string = "Redo"
    act_Rename:                   string = "Rename…"
    act_ResetRotation:            string = "Reset Rotation"
    act_RestoreDefaultStyles:     string = "Restore Default Styles"
    act_RestoreOriginal:          string = "Restore to Original"
    act_Restore:                  string = "Restore"
    act_SaveAsImage:              string = "Save as Image…"
    act_SaveImage:                string = "Save Image…"     // Short name of Save as Image, in the top strip.
    act_SaveVideo:                string = "Save Video…"
    act_SaveAsVideo:              string = "Save as Video…"
    act_SaveAsLinkedImage:        string = "Save as Linked Image…"
    act_SelectAll:                string = "Select All Objects"
    act_SelectSimilar:            string = "Select Similar Objects"
    act_Select:                   string = "Select"
    act_SendToClipboard:          string = "Send Capture to Clipboard"
    act_SendToEditor:             string = "Send Capture to Editor"
    act_SendToBack:               string = "Send to Back"
    act_ResizeImage:              string = "Resize Image…"
    act_RotateImageLeft:          string = "Rotate Image Left"
    act_RotateImageRight:         string = "Rotate Image Right"
    act_SendToFront:              string = "Send to Front"
    act_Shape:                    string = "Shape"
    act_SmartFill:                string = "Smart Fill"
    act_SmartMove:                string = "Smart Move"
    act_ShowEditor:               string = "Show Editor"
    act_ShowHub:                  string = "Show Capture Window"
    act_Similarity:               string = "Similarity"
    act_SmallView:                string = "Small View"
    act_SmallerFirst:             string = "Smaller First"
    act_SnapToForms:              string = "Snap to Forms"
    act_Step:                     string = "Step"
    act_Text:                     string = "Text"
    act_TrimCapture:              string = "Trim Canvas"     // Shrinks the canvas to what it shows.
    act_UnsavedLinked:            string = "Unsaved Linked Image"
    act_Undo:                     string = "Undo"
    act_Ungroup:                  string = "Ungroup"
    act_UnlinkImage:              string = "Unlink Image"
    act_UpToDateLinked:           string = "Up to Date Linked Image"
    act_UpdateLinkedImage:        string = "Update Linked Image"
    act_UpdateLinkedVideo:        string = "Update Linked Video"
    act_ZoomIn:                   string = "Zoom In"
    act_ZoomOut:                  string = "Zoom Out"
    act_AlignLeft:                string = "Left"
    act_AlignCenter:              string = "Center"
    act_AlignRight:               string = "Right"
    act_AlignTop:                 string = "Top"
    act_AlignMiddle:              string = "Middle"
    act_AlignBottom:              string = "Bottom"
    tip_SelectionActions:         string = "More selection actions"
    act_SizeMenu:                 string = "Image Size Options"
    act_ZoomMenu:                 string = "Zoom Options"
    tip_CaptureModes:             string = "Choose what to capture"
    tip_LibraryFolders:           string = "Browse a folder or choose where Swag Capture stores captures"
    tip_SmallRecent:              string = "Small Recent View"
    tip_MediumRecent:             string = "Medium Recent View"
    tip_BigRecent:                string = "Big Recent View"
    tip_ToolShape:                string = "Add circles and rectangle to the capture"
    tip_ToolArrow:                string = "Add arrows to the capture"
    tip_ToolLine:                 string = "Add lines to the capture"
    tip_ToolPolygon:              string = "Add polygons to the capture"
    tip_ToolText:                 string = "Add some text to the capture"
    tip_ToolDraw:                 string = "Add some free hand paint to the capture"
    tip_ToolHighlight:            string = "Highlight some parts of the capture"
    tip_ToolStep:                 string = "Add some steps"
    tip_ToolImage:                string = "Add some images/effects"
    tip_ToolPixSel:               string = "Pixel Selection"
    tip_ToolCallout:              string = "Add speech-bubble callouts to the capture"
    tip_ToolFavorites:            string = "Save multiple quick styles in one single location"
    tip_ToolSelect:               string = "Select forms"
    tip_ResetSteps:               string = "Reset the global step count to 1"
    tip_InpSave:                  string = "Save Capture as Image…"
    tip_InpEdit:                  string = "Open in Swag Capture Editor"
    tip_InpClose:                 string = "Cancel and Discard Capture"
    tip_InpDraw:                  string = "Free Draw Tool"
    tip_InpLine:                  string = "Draw Straight Line"
    tip_InpCircle:                string = "Draw Circle or Ellipse"
    tip_InpRect:                  string = "Draw Rectangle or Square"
    tip_InpArrow:                 string = "Draw Arrow"
    tip_InpText:                  string = "Add Text Annotation"
    tip_InpMarker:                string = "Highlight with Marker"
    tip_InpPixelate:              string = "Pixelate to Hide"     // The in-place tool that hides a part of the zone before it is copied.

    // Wording of the rows the property grid generates from reflection. A property attribute
    // carries a compile-time literal, so the declared English below *is* the key
    // [[resolvePropertyText]] matches: adding a labeled row means adding a `prop_` field
    // whose declared value repeats the attribute string exactly.
    prop_EndSize:     string = "End Size"         // Label of the end-cap size of a line.
    prop_Font:        string = "Font"             // Label of the font family.
    prop_Joins:       string = "Joins"            // Label of the stroke join style.
    prop_Kind:        string = "Kind"             // Label of the image-form kind.
    prop_Line:        string = "Line"             // Label of the straight-or-curved choice.
    prop_Opacity:     string = "Opacity"          // Label of the opacity slider.
    prop_Outline:     string = "Outline"          // Label of the outer contour slider.
    prop_Place:       string = "Place"            // Label of the image placement.
    prop_Rotate:      string = "Rotate"           // Label of the rotation slider.
    prop_Round:       string = "Round"            // Corner-rounding slider, and the join style using a circular arc.
    prop_Enlarge:     string = "Enlarge"          // Label of the slider that enlarges a text, by a percentage of its size.
    prop_Shadow:      string = "Shadow"           // Label of the drop-shadow choice.
    prop_Size:        string = "Size"             // Label of the font size.
    prop_StartSize:   string = "Start Size"       // Label of the start-cap size of a line.
    prop_Step:        string = "Numbering"        // Label of the step-numbering choice.
    prop_Strength:    string = "Strength"         // Label of the effect strength.
    prop_Weight:      string = "Weight"           // Label of how much bolder a text is drawn.
    prop_Style:       string = "Style"            // Label of the font style: regular, bold, italic or both.
    prop_Text:        string = "Text"             // Label of the edited text, and section of the settings of the words.
    prop_Shape:       string = "Shape"            // Section of the settings of the body of a shape.
    prop_Stroke:      string = "Stroke"           // Section of the settings of a stroke or an outline.
    prop_Ends:        string = "Ends"             // Section of the settings of the ends of a line.
    prop_Effects:     string = "Effects"          // Section of the shadow, the opacity, the scale and the rotation.
    prop_LineSpacing: string = "Line Spacing"     // Label of the room between the lines of a text.
    prop_Thickness:   string = "Thickness"        // Label of the stroke thickness.

    prop_Straight: string = "Straight"     // Line entry: a segment.
    prop_Bezier:   string = "Bezier"       // Line entry: a curve.
    prop_Small:    string = "Small"        // Shadow entry: a small one.

    prop_JoinNone:       string = "None"           // Join style with no explicit corner geometry; also no shadow.
    prop_JoinBevel:      string = "Bevel"          // Join style cutting the outer corner.
    prop_JoinMiter:      string = "Miter"          // Join style extending both edges.
    prop_JoinMiterBevel: string = "MiterBevel"     // Join style mitering when it can, beveling otherwise.

    prop_StyleRegular:    string = "Regular"        // Upright font style with normal weight.
    prop_StyleBold:       string = "Bold"           // Upright font style with bold weight.
    prop_StyleItalic:     string = "Italic"         // Slanted font style with normal weight.
    prop_StyleBoldItalic: string = "BoldItalic"     // Slanted font style with bold weight.

    prop_AlignLeftTop:     string = "LeftTop"         // Text alignment against the left or top edge.
    prop_AlignRightBottom: string = "RightBottom"     // Text alignment against the right or bottom edge.
    prop_Center:           string = "Center"          // Alignment or placement on the center, for text and for an image alike.

    prop_KindImage:    string = "Image"         // Image form showing a picture.
    prop_KindBlur:     string = "Blur"          // Image form blurring what it covers.
    prop_KindPixelate: string = "Pixelate"      // Image form pixelating what it covers.
    prop_KindZoom:     string = "Magnifier"     // Image form magnifying what it covers.
    prop_KindCapture:  string = "Snapshot"      // Image form holding a copy of the pixels it was drawn over.

    prop_PlaceFrame: string = "Frame"     // Image placement filling the frame.
    prop_PlaceFree:  string = "Free"      // Image placement left to the reader.

    prop_DrawCross:              string = "Draw Cross"                                                  // Label of [[CaptureOptions.drawCross]].
    prop_DrawCrossDesc:          string = "Show a large cross at the mouse position during capture"     // Description of [[CaptureOptions.drawCross]].
    prop_CaptureCursor:          string = "Capture Cursor"                                              // Label of [[CaptureOptions.captureCursor]].
    prop_CaptureCursorDesc:      string = "Include the mouse cursor in the captured image"              // Description of [[CaptureOptions.captureCursor]].
    prop_HideEditorBefore:       string = "Hide Editor Before"                                          // Label of [[CaptureOptions.hideEditorBefore]].
    prop_HideEditorBeforeDesc:   string = "Temporarily hide the editor before starting the capture"     // Description of [[CaptureOptions.hideEditorBefore]].
    prop_PictureDestination:     string = "Picture Destination"                                         // Label of [[CaptureOptions.pictureDestination]].
    prop_PictureDestinationDesc: string = "Choose what happens after an image capture"
    prop_PictureClipboard:       string = "Clipboard"                                              // Copy the image and finish the capture.
    prop_PictureInPlace:         string = "Annotate in Place"                                      // Open the on-screen annotation tools.
    prop_PictureEditor:          string = "Open Editor"                                            // Open the image in the main editor.
    prop_Delay:                  string = "Delay"                                                  // Label of [[CaptureOptions.delay]].
    prop_DelayDesc:              string = "Set the delay time, in seconds, before capturing"       // Description of [[CaptureOptions.delay]].
    prop_RecordCountdown:        string = "Countdown"                                              // Label of [[CaptureOptions.recordCountdown]].
    prop_RecordCountdownDesc:    string = "Count down three seconds before a recording starts"     // Description of [[CaptureOptions.recordCountdown]].
    prop_RecordRate:             string = "Recording Rate"
    prop_RecordRateDesc:         string = "Record ten, fifteen or twenty frames each second"
    prop_RecordMicrophone:       string = "Record Microphone"
    prop_RecordMicrophoneDesc:   string = "Record the microphone on its own video sound track"
    prop_RecordSystemSound:      string = "Record System Sound"
    prop_RecordSystemSoundDesc:  string = "Record system sound on its own video sound track"
    prop_RecordVideoQuality:     string = "Record Video Quality"
    prop_RecordVideoQualityDesc: string = "Set the quality used for recording and converted video exports"
    prop_QualityMaximum:         string = "Maximum"
    prop_QualityBalanced:        string = "Balanced"
    prop_QualityCompact:         string = "Compact"
    prop_RecordMaxSeconds:       string = "Maximum Recording Length"
    prop_RecordMaxSecondsDesc:   string = "Stop an animation after this many seconds"
    prop_RecordMaxDimension:     string = "Maximum Recording Size"
    prop_RecordMaxDimensionDesc: string = "Limit the longest side of a recorded animation"
    prop_ClipToSelection:        string = "Clip To Selection"                                                  // Label of [[EditorOptions.clipToSelection]].
    prop_ClipToSelectionDesc:    string = "Mask everything outside the selected capture area"                  // Description of [[EditorOptions.clipToSelection]].
    prop_ConfirmLinked:          string = "Confirm Linked Overwrite"                                           // Label of [[EditorOptions.confirmLinkedOverwrite]].
    prop_ConfirmLinkedDesc:      string = "Require confirmation before overwriting a capture-linked image"     // Description of [[EditorOptions.confirmLinkedOverwrite]].
    prop_EditBackColor:          string = "Edit Back Color"                                                    // Label of [[EditorOptions.editBackColor]].
    prop_EditBackColorDesc:      string = "Specify the background color of the capture editing window"         // Description of [[EditorOptions.editBackColor]].

    // What each command is for, shown by the lens under the command line.
    help_ScreenArea:               string = "Select a rectangle on the screen and capture it."
    help_ScreenCopyAreaAndQuit:    string = "Select a screen area, copy it to the clipboard, and quit Swag Capture."
    help_ScreenRecord:             string = "Select an area of the screen and record it as a short animated GIF."
    help_ScreenRecordVideo:        string = "Select an area of the screen and record it as an MP4 video."
    help_ScreenRecordScreen:       string = "Record the screen under the pointer as an MP4 video."
    help_ScreenRecordActiveWindow: string = "Record the foreground window as an MP4 video."
    help_ScreenLastArea:           string = "Capture the rectangle of the previous area capture again."
    help_ScreenDoIt:               string = "Take the capture that the capture control currently names."
    help_ScreenFullScreen:         string = "Capture the whole screen under the pointer."
    help_ScreenActiveWnd:          string = "Capture the foreground window."
    help_ScreenHideEditor:         string = "Hide the editor while a capture is taken, so that it does not appear in it."
    help_ScreenCaptureCursor:      string = "Include the mouse cursor in captures."
    help_ScreenToInPlace:          string = "After a capture, annotate it right where it was taken."
    help_ScreenToEditor:           string = "After a capture, open it in the editor."
    help_ScreenToClipboard:        string = "After a capture, copy it to the clipboard."
    help_MenuCapture:              string = "Choose what to capture."
    help_DelayDelay0:              string = "Capture at once, with no wait."
    help_DelayDelay3:              string = "Wait 3 seconds before each capture."
    help_DelayDelay5:              string = "Wait 5 seconds before each capture."
    help_DelayDelay10:             string = "Wait 10 seconds before each capture."
    help_FileOpenImage:            string = "Open an image or a video file from disk in the editor."
    help_FileNewImage:             string = "Start a new, empty image."
    help_FileNewFromClipboard:     string = "Start a new capture from the image on the clipboard."
    help_FileSaveAsImage:          string = "Save the capture as an image file that you choose."
    help_FileSaveAsLinkedImage:    string = "Save the capture as an image file that stays linked to it."
    help_FilePrint:                string = "Print the capture."
    help_FileRenameCapture:        string = "Rename the capture in the library."
    help_FileDupCapture:           string = "Make a copy of the whole capture in the library."
    help_FileCaptureFileLocation:  string = "Show the file of the capture in its folder."
    help_FileFileDetails:          string = "Show the details of the file of the capture."
    help_FileDeleteCapture:        string = "Delete the capture from the library."
    help_FileUpdateLinkedImage:    string = "Write the capture back to the image file it is linked to."
    help_FileLinkedFileLocation:   string = "Show the linked image file in its folder."
    help_FileUnlinkImage:          string = "Stop keeping the capture linked to its image file."
    help_WindowShowLibrary:        string = "Show the library of everything captured so far."
    help_ClipboardCopyAsImage:     string = "Copy the capture to the clipboard as an image."
    help_ClipboardDuplicate:       string = "Duplicate the selected objects."
    help_ClipboardCopy:            string = "Copy the selected objects to the clipboard."
    help_ClipboardCut:             string = "Cut the selected objects to the clipboard."
    help_ClipboardPaste:           string = "Paste the content of the clipboard into the capture."
    help_EditEditText:             string = "Edit the text of the selected text object."
    help_EditBold:                 string = "Make the selected text bold."
    help_EditItalic:               string = "Make the selected text italic."
    help_EditResetRotation:        string = "Set the rotation of the selected objects back to zero."
    help_HistoryDoUndo:            string = "Undo the last change."
    help_HistoryDoRedo:            string = "Redo the change that was undone."
    help_SelectionDeleteSelection: string = "Delete the selected objects."
    help_SelectionSelectAll:       string = "Select every object of the capture."
    help_SelectionSelectSameAll:   string = "Select every object of the same kind as the selection."
    help_SelectionDeSelectAll:     string = "Deselect every object."
    help_SelectionInvertSelection: string = "Select what is not selected, and deselect what is."
    help_SelectionFreeze:          string = "Lock the current selection so that it stays as it is."
    help_SelectionSnap:            string = "Make objects snap to the edges of other forms when they are moved."
    help_SelectionMoveLeft1:       string = "Move the selection 1 pixel to the left."
    help_SelectionMoveRight1:      string = "Move the selection 1 pixel to the right."
    help_SelectionMoveTop1:        string = "Move the selection 1 pixel up."
    help_SelectionMoveBottom1:     string = "Move the selection 1 pixel down."
    help_SelectionMoveLeft:        string = "Move the selection 10 pixels to the left."
    help_SelectionMoveRight:       string = "Move the selection 10 pixels to the right."
    help_SelectionMoveTop:         string = "Move the selection 10 pixels up."
    help_SelectionMoveBottom:      string = "Move the selection 10 pixels down."
    help_GroupGroup:               string = "Combine the selected objects into one group."
    help_GroupUngroup:             string = "Split the selected group back into its objects."
    help_AlignAlignLeft:           string = "Align the selected objects on their left edges."
    help_AlignAlignCenter:         string = "Center the selected objects on a vertical axis."
    help_AlignAlignRight:          string = "Align the selected objects on their right edges."
    help_AlignAlignTop:            string = "Align the selected objects on their top edges."
    help_AlignAlignMiddle:         string = "Center the selected objects on a horizontal axis."
    help_AlignAlignBottom:         string = "Align the selected objects on their bottom edges."
    help_AlignSendToFront:         string = "Bring the selected objects in front of all the others."
    help_AlignSendToBack:          string = "Send the selected objects behind all the others."
    help_AlignMoveForward:         string = "Move the selected objects one step forward."
    help_AlignMoveBackward:        string = "Move the selected objects one step backward."
    help_ImageRestoreOrg:          string = "Restore the image to what was captured, undoing its edits."
    help_ImageResizeImage:         string = "Change the size of the image, in pixels."
    help_ImageExpandImage:         string = "Add space around the image."
    help_ImageExpandCapture:       string = "Grow the canvas to add space around the picture."
    help_ImageTrimCapture:         string = "Shrink the canvas to what the picture shows."
    help_FlattenFlatten:           string = "Merge the selected objects into the image."
    help_FlattenFlattenAll:        string = "Merge every object into the image."
    help_ImageFlipImage:           string = "Flip the image upside down."
    help_ImageMirrorImage:         string = "Flip the image from left to right."
    help_ImageRotateImageRight:    string = "Rotate the image a quarter turn clockwise."
    help_ImageRotateImageLeft:     string = "Rotate the image a quarter turn counterclockwise."
    help_ToolPixSel:               string = "Select a rectangle of pixels in the image."
    help_QuickStyleApply:          string = "Apply the chosen quick style to the selected objects."
    help_QuickStyleRename:         string = "Rename the chosen quick style."
    help_QuickStyleReplace:        string = "Replace the chosen quick style with the style of the selection."
    help_QuickStyleRemove:         string = "Remove the chosen quick style."
    help_QuickStyleReset:          string = "Bring back the default quick styles."
    help_QuickStyleKeep:           string = "Keep the style of the selection as a new quick style."
    help_PropertiesColor:          string = "Set the color of the selected objects."
    help_PropertiesTextAlignment:  string = "Set how the text of the selected objects is aligned."
    help_PropertiesChoice:         string = "Set one style choice of the selected objects, such as the line width or the arrowhead."
    help_PropertiesImageKind:      string = "Set how the selected image object is drawn."
    help_PropertiesStepNumber:     string = "Set the number shown by the selected step marker."
    help_ToolSelection:            string = "Select, move and resize the objects of the capture."
    help_ToolArrow:                string = "Draw an arrow that points at something."
    help_ToolLine:                 string = "Draw a straight line."
    help_ToolDraw:                 string = "Draw freehand strokes."
    help_ToolHighlight:            string = "Mark an area with a translucent highlight."
    help_ToolShape:                string = "Draw a rectangle, an ellipse or another closed shape."
    help_ToolPoly:                 string = "Draw a polygon point by point."
    help_ToolText:                 string = "Write a text on the capture."
    help_ToolCallout:              string = "Add a text bubble that points at something."
    help_ToolStep:                 string = "Number the steps of a procedure with markers."
    help_ToolImg:                  string = "Place an image, a blur, a pixelation or a zoom on the capture."
    help_ToolFavorites:            string = "Pick one of the tools you use most."
    help_InPlaceTool:              string = "Choose what the in-place editor does with the area: draw, select or move."
    help_InPlaceColor:             string = "Set the color of the annotations drawn in place."
    help_InPlaceKind:              string = "Switch the area between a picture and a recording."
    help_InPlacePin:               string = "Keep the captured area pinned on screen."
    help_InPlaceEditor:            string = "Send the capture to the full editor."
    help_InPlaceSave:              string = "Save the capture to a file."
    help_InPlaceCopy:              string = "Copy the capture to the clipboard."
    help_InPlaceCopyAndQuit:       string = "Copy the annotated capture to the clipboard and quit Swag Capture."
    help_InPlaceRecord:            string = "Start recording the area."
    help_InPlaceFollowTarget:      string = "Make the area follow the window it was drawn over."
    help_InPlaceCancel:            string = "Leave the in-place editor without keeping the capture."
    help_InPlaceLens:              string = "Open the command lens of the in-place editor."
    help_ViewInspector:            string = "Show or hide the properties panel."
    help_ViewRecent:               string = "Show or hide the strip of recent captures."
    help_ViewClip:                 string = "Hide what lies outside the box of the capture."
    help_ZoomZoomIn:               string = "Zoom the view in."
    help_ZoomZoomOut:              string = "Zoom the view out."
    help_ZoomZoom1:                string = "Show the image at its actual size."
    help_ZoomZoomFit:              string = "Fit the whole image in the view."
    help_MenuSize:                 string = "Open the choices of image size."
    help_MenuZoom:                 string = "Open the zoom choices."
    help_OptionsOptions:           string = "Open the options of Swag Capture."
    help_OptionsShortcuts:         string = "Open the keyboard shortcuts editor."
    help_WindowMinimize:           string = "Hide the window in the notification area."
    help_WindowShowHub:            string = "Bring the capture window back."
    help_About:                    string = "Show the version and the credits of Swag Capture."
    help_WindowExit:               string = "Quit Swag Capture."
    help_ScreenN:                  string = "Capture the whole of this screen."
    help_RecordScreenN:            string = "Record this screen as an MP4 video."
}

private const FrenchStringsName = "lang/fr/capture.tweak"
private const FrenchStrings     = #include("../datas/lang/fr/capture.tweak")

private var g_AppStrings: AppStrings

// The reference English of every key, held apart from the live table.
//
// A language switch retargets [[appStrings]], and matching an attribute literal has to keep
// comparing against the wording the attributes declare. This table is never registered, so
// it keeps the values the struct declares for the whole run.
private var g_PropertyKeys: AppStrings

// Prefix of the fields that carry the wording of a generated property row.
private const PropertyKeyPrefix = "prop_"

// Returns the visible strings of Swag Capture in the active language.
func appStrings()->*const AppStrings => ref g_AppStrings

// Returns the active wording of a string declared by a property attribute.
//
// The grid builds its rows from compile-time attribute literals, so the literal is the key:
// the `prop_` field whose reference English repeats it answers with its wording in the
// active language. Answers `null` for a string no field claims, which is what leaves a
// symbol such as `"%"` or `"1 · 2 · 3"` alone.
func resolvePropertyText(key: string)->maybe string
{
    let type      = assume cast(*const Swag.TypeInfoStruct, #typeof(AppStrings))
    let reference = cast([*] const u8, ref g_PropertyKeys)
    let active    = cast([*] const u8, ref g_AppStrings)

    for field in unwrap type.fields where Utf8.startsWith(field.name() orelse "", PropertyKeyPrefix)
    {
        if deref cast(*const string, reference + field.offset) == key
        {
            return deref cast(*const string, active + field.offset)
        }
    }

    return null
}

// Registers the Swag Capture string table, its embedded translations, and its property resolver.
func registerAppStrings(bundle: *Core.Resources.Bundle)
    where ends bundle.embedded
{
    Gui.registerStrings!{AppStrings}(ref g_AppStrings, "capture")
    bundle.addEmbedded(FrenchStringsName, FrenchStrings)
    Gui.Properties.setTextResolver(ref resolvePropertyText)
}

// Build-time validation of the embedded translations: a mistyped key in a language
// file is a compile error with its line number, not a runtime fallback.
#run
{
    expect Gui.validateStrings!{AppStrings}(cast(string, FrenchStrings), requireComplete: true)
    checkPropertyKeysAreDistinct()
}

// Fails the build when two `prop_` fields declare the same reference English.
//
// [[resolvePropertyText]] matches on that English and answers with the first field that
// carries it, so a repeated one would silently give every site the wording of whichever
// field came first — the kind of defect that only shows up in the language nobody on the
// team reads. Two sites that genuinely say the same English word share one field instead.
private func checkPropertyKeysAreDistinct()
{
    var keys: AppStrings
    let type = assume cast(*const Swag.TypeInfoStruct, #typeof(AppStrings))
    let data = cast([*] const u8, ref keys)

    for field in unwrap type.fields
    {
        let name = field.name() orelse ""
        if not Utf8.startsWith(name, PropertyKeyPrefix)
        {
            continue
        }

        let value = deref cast(*const string, data + field.offset)
        for other in type.fields
        {
            if other.offset >= field.offset
            {
                break
            }

            if not Utf8.startsWith(other.name() orelse "", PropertyKeyPrefix)
            {
                continue
            }

            if deref cast(*const string, data + other.offset) != value
            {
                continue
            }

            let clash = Format.toString("property key [[%]] is declared by both [[%]] and [[%]]", value, other.name() orelse "", name)
            Swag.assert(false, clash)
        }
    }
}
