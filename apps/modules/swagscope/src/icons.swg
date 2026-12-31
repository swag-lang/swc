using Core, Gui

// Identifies a glyph of the application icon set (`datas/icons.svg`), in the grid order of the
// document. The set is rasterized on demand per size and scale through [[Gui.IconSet]], so every
// glyph stays sharp at any display density.
//
// Viewer glyphs follow this enum's order. Generic action glyphs come from [[Gui.ThemeIcons]], so an
// action keeps the same mark in every application.
enum ViewerIcons
{
    Html         // Markup document viewer.
    Code         // Source-code viewer.
    Markdown     // Markdown document viewer.
    Image        // Picture viewer.
    Video        // Movie player.
    Pdf          // PDF document viewer.
    Sound        // Waveform player.
    Font         // Type-specimen viewer.
    Binary       // Executable and archive inspector.
    Hex          // Raw byte viewer.
    Text         // Plain text viewer.
    Table        // Delimited-text table viewer.
    Midi         // Piano-roll viewer.
    Subtitle     // Timed subtitle viewer.
    Archive      // Compressed-archive browser.
    Comic        // Sequential comic-book reader.
    Epub         // Book with a declared reading spine.
    Docx         // Word document reading page.
    Xlsx         // Workbook sheet and cell reader.
    Pptx         // Presentation slide reader.
    Rtf          // Rich-text document reader.
    Odt          // OpenDocument text reading page.
    Ods          // OpenDocument workbook reading grid.
    Odp          // OpenDocument presentation reading canvas.
    Notebook     // Jupyter notebook cell reader.
    Odg          // OpenDocument drawing canvas.
    Model        // 3D scene viewer.
    Trace        // Performance timeline viewer.
    Shortcut     // Reader of a shortcut and where it leads.

    // Scope-specific document, layout and listing commands.
    SingleView
    GridThree
    GridFour
    GridAuto
    Compare
    OpenBeside
    EqualCells
    Names
    Details
    Captions
    ThreeColumns
    DocumentOutline
    LinkedExplorer
    LinkedViewer
    FolderView     // The folder form of a pane: the listing of one folder, never a folder itself.
    PaneMenu       // Commands for the current pane, with a downward chevron.

    // The sections of the 3D settings, whose words come from the renderer. Its picture settings
    // share the glyph of the picture viewer.
    SceneCamera
    SceneEnvironment
    SceneLighting
    ScenePerformance
    SceneOverlay
}

const ViewerIconValues: [29] ViewerIcons = [
    .Html, .Code, .Markdown, .Image, .Video, .Pdf, .Sound, .Font, .Binary, .Hex, .Text, .Table,
    .Midi, .Subtitle, .Archive, .Comic, .Epub, .Docx, .Xlsx, .Pptx, .Rtf, .Odt, .Ods, .Odp, .Notebook, .Odg, .Model, .Trace, .Shortcut]

private const IconsSvg = #include("../datas/icons.svg")

// The application icon document and the frames rasterized from it, shared by every window and by
// the headless test fixtures; parsed and rasterized once per process.
private var g_ViewerIcons:       IconAtlas
private var g_ViewerIconsParsed: bool

// Returns the parsed application icon document, parsing it on first use.
//
// Every built-in viewer names its glyph in this one document, the way a separately built plugin
// would name a cell of the document it embeds itself.
func viewerIcons()->*IconAtlas
{
    if not g_ViewerIconsParsed
    {
        expect g_ViewerIcons.setup(cast(string, IconsSvg))
        g_ViewerIconsParsed = true
    }

    return ref g_ViewerIcons
}

// One vector document a plugin named, and the frame textures the window uploaded it into.
//
// The document itself belongs to whoever embedded it. Only the textures belong here, and they are
// released with the window that created the renderer holding them.
struct ViewerPluginIcons
{
    atlas: maybe *IconAtlas
    icons: IconSet
}
