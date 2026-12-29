#global #[Swag.StrictSafety]
#global public

using Core, Pixel

// Identifies a glyph of the theme's vector icon set.
//
// The set is one vector document, `theme/icons.svg`. Every glyph is an outline on a 16-unit grid:
// a stroke of 1.4 with round caps and joins, and no fill except for a deliberate dot or a media
// triangle, so a glyph shown at 16 pixels carries exactly the weight the charter asks for. The
// theme rasterizes it on demand at the requested display size and the current atlas scale, so any
// size stays sharp on any display. The declaration order is the glyph order of the document grid.
enum ThemeIcons
{
    WndMinimize     // Window-caption minimize glyph.
    WndMaximize     // Window-caption maximize glyph.
    WndClose        // Window-caption close glyph.
    Search          // Search action glyph.

    // The chevron family: one open angle per direction, and the only marker the interface uses
    // to say "there is more this way". A drop-down, a submenu, a tree branch, a property row, a
    // sort order and the arrow of a menu button are all one of these four, so a reader learns
    // the shape once. Draw them at [[Gui.ThemeMetrics.chevron_Size]].
    ChevronUp          // Points up: an ascending sort, a value that grows.
    ChevronDown        // Points down: a drop-down, an expanded branch, a descending sort.
    ChevronLeft        // Points left: a step back, a panel that closes leftward.
    ChevronRight       // Points right: a submenu, a collapsed branch, a step forward.
    Picker             // Eyedropper or picker action glyph.
    Play               // Media play action glyph.
    Pause              // Media pause action glyph.
    Stop               // Media stop action glyph.
    SendToBack         // Send-to-back ordering action.
    SendBackward       // Send-backward ordering action.
    BringForward       // Bring-forward ordering action.
    BringToFront       // Bring-to-front ordering action.
    Plus               // Add action glyph.
    More               // Additional-actions glyph.
    Undo               // Undo action glyph.
    Redo               // Redo action glyph.
    Copy               // Clipboard copy action.
    Paste              // Clipboard paste action.
    Cut                // Clipboard cut action.
    RemoveAll          // Remove-all action glyph.
    Remove             // Remove action glyph.
    Options            // Sliders for local adjustments; application options use Settings.
    About              // About or information action.
    ZoomIn             // Zoom-in action glyph.
    ZoomOut            // Zoom-out action glyph.
    Save               // Save action glyph.
    SaveAs             // Save-as action glyph.
    Export             // Export action glyph.
    Download           // Download action glyph.
    OpenFile           // Open-file action glyph.
    Update             // Refresh or update action.
    Duplicate          // Duplicate action glyph.
    Quit               // Quit application action.
    Link               // Link action glyph.
    Sort               // Sort action glyph.
    Edit               // Edit action glyph.
    Filter             // Filter action glyph.
    Minimize           // Generic minimize action glyph.
    ParentFolder       // Up navigation toward the parent location.
    Question           // Question or confirmation status.
    Warning            // Recoverable warning status.
    Critical           // Critical error status.
    Information        // Informational status.
    HourGlass          // Waiting or in-progress status.
    Lock               // Closed padlock, for a protected or read-only object.
    Eye                // Reveals content while its action is held.
    Appearance         // Theme and language application settings.
    History            // Previously visited items or states.
    FullScreen         // Enter-full-screen action.
    ExitFullScreen     // Leave-full-screen action.
    SeekBackward       // Media seek toward an earlier position.
    SeekForward        // Media seek toward a later position.
    Volume             // Audible media volume.
    VolumeMute         // Muted media volume.
    FitView            // Fit the complete document inside its viewport.
    ActualSize         // Show content at its native size.
    Wrap               // Fold long text lines into the viewport.
    AudioTracks        // Choose one of several sound tracks.
    SearchPrevious     // Previous occurrence in a search result.
    SearchNext         // Next occurrence in a search result.
    MatchWholeWord     // Restrict a search to complete words.

    // The play modes of a folder of media: what happens once a file has been played through.
    PlayOnce          // Play the file to its end, then stop there.
    RepeatOne         // Play the same file again once it ends.
    RepeatAll         // Play the files of the folder in turn, around again past the last one.
    Shuffle           // Play the files of the folder in random order, each once before any comes again.
    OpenExternal      // Open content in another application or window.
    PlaybackSpeed     // Adjust the rate of media playback.
    ExploreFolder     // Browse the files of a folder as a gallery of previews.
    LineNumbers       // Show the number of each line beside a text.
    Settings          // Gear for application options or preferences.
    Folder            // A folder in a file listing.
    Dot               // A filled disc that fills its box: the tone dot of a notice or a status.
    Minus             // Subtract or step-down action glyph, the counterpart of `Plus`.

    // The pages of a file listing: one page, marked with what the file holds. Ask for them through
    // [[Gui.Theme.fileGlyph]], which reads the kind from the name.
    File                  // A file in a file listing, of no kind of its own.
    FileImage             // A picture.
    FileCode              // Source code, a script, or structured data.
    FileAudio             // A sound.
    FileVideo             // A film.
    FileArchive           // An archive of other files.
    Star                  // An outlined rating star.
    StarFilled            // A filled rating star.
    Outline               // Document heading hierarchy.
    MirrorHorizontal      // Reflect content left to right.
    MirrorVertical        // Reflect content top to bottom.
    FitWidth              // Fit the document width inside its viewport.
    MatchCase             // Match uppercase and lowercase letters exactly.
    RegularExpression     // Interpret a search as a regular expression.
    GoTo                  // Jump to a specified position in a document.
    SelectAll             // Select every item in the current content.
    MainMenu              // Opens the application's complete command menu.
    Whitespace            // Show the spaces and tabulations of a text.
    Histogram             // Show or use the distribution of image tones.
    CenterCrop            // Keep a crop centered on the image.
    ZoomLevels            // Choose a magnification from several levels.
    Grid                  // Arrange views in a grid.
    Columns               // Arrange two views side by side.
    Rows                  // Stack two views vertically.
    PlacePin              // Marks a location or the list of places.
    GroundGrid            // Show or hide the reference grid on the ground of a 3D scene.
    PathRoot              // Root menu of a navigation path.
}

// Extensions read as each kind of file, compared without case.
private const ImageExtensions    = [".png", ".jpg", ".jpeg", ".gif", ".bmp", ".tga", ".webp", ".svg", ".ico", ".tif", ".tiff", ".psd", ".qoi"]
private const CodeExtensions     = [".swg", ".swgs", ".c", ".cpp", ".h", ".hpp", ".cs", ".js", ".ts", ".py", ".rs", ".go", ".java", ".json", ".xml", ".html", ".css", ".sh", ".bat", ".ps1", ".lua", ".toml", ".yaml", ".yml"]
private const AudioExtensions    = [".wav", ".mp3", ".flac", ".ogg", ".aac", ".m4a", ".mka", ".opus", ".wv", ".ape", ".mid", ".midi"]
private const VideoExtensions    = [".mp4", ".mkv", ".avi", ".mov", ".webm", ".wmv", ".m4v", ".flv", ".mxf"]
private const ArchiveExtensions  = [".zip", ".7z", ".rar", ".tar", ".gz", ".bz2", ".xz"]
private const DocumentExtensions = [".pdf", ".epub", ".djvu", ".xps"]

// Reports whether `ext` is one of `list`, without case.
private func isExtensionOf(ext: string, list: [..] const string)->bool
{
    for candidate in list
    {
        if Utf8.compare(ext, candidate, .Latin1NoCase) == 0
        {
            return true
        }
    }

    return false
}

impl Theme
{
    // Creates an icon descriptor for a theme glyph displayed at `size` logical pixels.
    //
    // The frames behind a given size are rasterized once from the vector icon set, at
    // the current atlas scale, and shared by every icon of that size. Folder and file-kind
    // glyphs carry their theme color, honored by [[Gui.Icon.paint]] in every control.
    mtd icon(idx: ThemeIcons, size = 24_f32)->Icon
        where waits
    {
        var result = .res.icons.icon(cast(s32, idx), size, .res.atlasScale)
        switch idx
        {
        case .Folder:      result.color = .colors.fileKind_Folder
        case .FileImage:   result.color = .colors.fileKind_Image
        case .FileCode:    result.color = .colors.fileKind_Code
        case .FileAudio:   result.color = .colors.fileKind_Audio
        case .FileVideo:   result.color = .colors.fileKind_Video
        case .FileArchive: result.color = .colors.fileKind_Archive
        default:           break
        }

        return result
    }

    // Returns the glyph that stands for the kind of file `name` says it is, from its extension alone.
    //
    // A paged document has no glyph of its own: like a file of an unknown kind, it is
    // [[Gui.ThemeIcons]] `File`, told apart by the color [[Gui.Theme.fileGlyph]] gives it.
    func fileIcon(name: string)->ThemeIcons
    {
        let ext = Path.extension(name) orelse ""
        switch
        {
        case isExtensionOf(ext, ImageExtensions):   return .FileImage
        case isExtensionOf(ext, CodeExtensions):    return .FileCode
        case isExtensionOf(ext, AudioExtensions):   return .FileAudio
        case isExtensionOf(ext, VideoExtensions):   return .FileVideo
        case isExtensionOf(ext, ArchiveExtensions): return .FileArchive
        default: return .File
        }
    }

    // Returns the line glyph of a file named `name` at `size` logical pixels: a folder, or a page
    // marked with the kind its extension says — a picture, code, a sound, a film, a paged
    // document, an archive.
    //
    // A listing draws these rather than the colored icons of the system, so a row reads by its
    // name first and the glyph only says what kind of thing it is. A file kind carries its quiet
    // hue (`fileKind_*`), including folders. A plain file takes the ink
    // its row gives it. Defined kind colors stay the same on hovered and selected rows.
    mtd fileGlyph(name: string, isDirectory: bool, size = 16_f32)->Icon
        where waits
    {
        if isDirectory
        {
            return .icon(.Folder, size)
        }

        let kind   = fileIcon(name)
        var result = .icon(kind, size)
        if kind == .File and isExtensionOf(Path.extension(name) orelse "", DocumentExtensions)
        {
            result.color = .colors.fileKind_Document
        }

        return result
    }
}
