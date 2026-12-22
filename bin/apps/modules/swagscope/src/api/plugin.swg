#global public
#global namespace Viewer

using Core, Gui

// Identifies the viewer contract this application publishes to its plugins.
//
// A descriptor whose version the host does not support is rejected before any of its callbacks
// runs. Increasing this value denotes an incompatible contract change.
const ApiVersion = 14_u32

// Prepares one plugin for the application it joined, before any other callback runs.
//
// A plugin publishes its embedded translations and registers its string tables here, so both
// its display name and the views it later creates read the language of the application around
// them. The host calls it once for every registered descriptor, before the first name is shown;
// calling it again is harmless.
alias PluginAttach = func(*Application)

// Creates one viewer synchronously through the host API.
//
// The callback creates presentation only. External I/O and decoding that can wait starts in the
// background, with progress and retirement exposed through [[Viewer.LifecycleApi]].
alias PluginCreate = func(Host)

// Bytes of a file the host reads before it asks any content probe.
//
// A few kilobytes carry every signature a format announces itself with and every encoding a text
// file uses. Reading more answers no better and delays the first screen.
const ProbeHeadSize = 4 * 1024_u64

// What a content probe is shown about the file being classified.
//
// The host opens the file once and hands the same beginning of it to every probe, because what a
// file is costs one read whatever the number of viewers asking. `head` is empty when the file
// could not be read at all, and shorter than [[Viewer.ProbeHeadSize]] when the file is.
struct ProbeContent
{
    public
    {
        fileName:    string            // Name of the file being classified.
        head:        [..] const u8     // Beginning of the file, at most `ProbeHeadSize` bytes.
        claimed:     bool              // Whether a viewer already offered itself for this file.
        claimedText: bool              // Whether every viewer that did reads the file as text.
    }
}

impl ProbeContent
{
    // Reports whether the file opens with `signature`, byte for byte.
    //
    // This is how a format that puts a magic number at offset zero recognizes itself. `signature`
    // is never empty: a format without a magic number is recognized some other way.
    mtd const startsWith(signature: string)->bool => Utf8.startsWith(.head, signature)

    // Reports whether the file opens with `marker`, past a byte-order mark and any leading blank,
    // and whatever the letter case.
    //
    // This is how a textual format that begins with a keyword rather than a signature recognizes
    // itself. `marker` is ASCII, because a format keyword always is.
    mtd const opensWith(marker: string)->bool
    {
        var start = 0_u64
        if .head.count >= 3 and .head[0] == 0xEF and .head[1] == 0xBB and .head[2] == 0xBF
        {
            start = 3
        }

        while start < .head.count and Latin1.isSpace(.head[start])
        {
            start += 1
        }

        if .head.count - start < marker.count
        {
            return false
        }

        for index in marker.count where Latin1.toLower(.head[start + index]) != Latin1.toLower(marker[index])
        {
            return false
        }

        return true
    }
}

// Performs content-aware discovery after named associations have been evaluated.
//
// This is what makes a misnamed or extensionless file reach the viewer that can show it. Probes
// run in registration order, so `claimed` reports whether any plugin already offered itself for
// the file, by name or through an earlier probe, and `claimedText` whether all of them read it as
// text. A last-resort reader declines what a format viewer took; a raw-source reader follows one.
//
// A probe must not reach GUI resources because the host may call it on a worker thread.
alias PluginProbe = func(ProbeContent)->bool

// Resolves a translated or otherwise dynamic viewer name on the GUI thread.
alias PluginName = func()->string

// Adds a viewer's saved options to the application's central options page.
//
// The callback is invoked without opening a document. It lends the grid its own long-lived
// settings storage, and uses `section` as the translated name of its section.
alias PluginOptions = func(*PropertiesCtrl, string)

// Names the host command that opens the central options page. A viewer sends it to give its reader
// the options of its section, which come first while it is shown.
const GeneralOptionsCommand = "scope.generalOptions"

// Adds the options of one open viewer, the window the plugin created, to the central options page.
//
// Called only for the viewer shown when the page opens; returns the translated name of the section
// it added, or an empty name when it added none. Its rows edit the viewer live:
// [[Viewer.PluginViewOptionsEnd]] then keeps or reverts what they changed.
alias PluginViewOptions = func(*Wnd, *PropertiesCtrl)->string

// Ends the editing that [[Viewer.PluginViewOptions]] started: the second argument is true when the
// options were saved, false when the reader cancelled them and the viewer returns to its former
// settings.
alias PluginViewOptionsEnd = func(*Wnd, bool)

// Produces an owned still image directly from file data, off the GUI thread and without creating a viewer.
//
// Use this when the format has a useful direct thumbnail decoder. The shared source renderer handles
// plugins without one. Failure leaves the file's type icon visible; the host bounds and caches the pixels.
// An empty image says the file has no picture of its own, such as a book without a cover, and lets
// the shared source renderer draw its preview instead.
//
// The second argument is the longest side the host keeps. A decoder that can produce its picture at
// that size directly — a vector drawing, a scaled decode — should, rather than producing it whole
// for the host to shrink; a larger result is still accepted. A time-based medium can label the
// image with its duration, in a text metadata record named [[Viewer.ThumbnailDurationTag]].
alias PluginThumbnail = func(string, u32)->Pixel.Image fail

// Names the metadata record of a thumbnail that carries the duration of its medium, in whole
// seconds written as decimal text. The host shows it on the tile, the way a media library labels a
// film, and the record travels with the cached picture.
const ThumbnailDurationTag = "Duration"

// Describes one viewer plugin independently of the host window implementation.
//
// The descriptor owns its strings and selectors for as long as it remains registered, and it is
// everything the host reads about a format: which files the viewer offers itself for, how it is
// named and drawn in the selector, and the one callback that builds it.
struct Plugin
{
    public
    {
        apiVersion:      u32  = ApiVersion              // Contract version implemented by every callback.
        key:             String                         // Stable lowercase identity persisted by the host.
        staticName:      String                         // Display name used when `resolveName` is null.
        resolveName:     maybe PluginName               // Optional dynamic or localized display-name provider.
        attach:          maybe PluginAttach             // Optional one-time preparation for the host application.
        iconAtlas:       maybe *IconAtlas               // Vector document the viewer glyph is rasterized from.
        iconIndex:       s32                            // Zero-based cell of that document, in grid order.
        late create:     PluginCreate                   // Synchronous presentation factory.
        probe:           maybe PluginProbe              // Optional content-aware discovery callback.
        thumbnail:       maybe PluginThumbnail          // Optional direct decoder; null uses the shared source renderer without creating a viewer.
        options:         maybe PluginOptions            // Optional saved settings shown even when this viewer is not active.
        viewOptions:     maybe PluginViewOptions        // Optional settings of the open viewer, shown first when it is active.
        endViewOptions:  maybe PluginViewOptionsEnd     // Keeps or reverts what `viewOptions` changed.
        matchNames:      bool = true                    // Whether non-wildcard selectors offer this plugin directly.
        textual:         bool                           // Whether this format's bytes are text a reader may also want raw.
        readsContent:    bool                           // Whether creation can use the bytes exposed by [[Viewer.Host.contentBytes]].
        realtime:        bool                           // Whether an open instance pauses background file indexing until it retires.
        edgeToEdge:      bool                           // Whether the document takes the whole window, beneath the lens strip.
        showReadingLine: bool = true                    // Whether the host keeps a line of file and viewer readings at the document's foot.
        smokeFixture:    String                         // Extension-qualified path in the test fixtures tree for application smoke review.
        selectors:       Array!{String}                 // Lowercase extensions, exact basenames, or `*` for fallback.
    }
}

impl Plugin
{
    // Returns the name the host currently shows for this plugin.
    mtd const displayName()->string
    {
        if .resolveName
        {
            return .resolveName()
        }

        return .staticName
    }

    // Adds every `;` separated selector of `list`.
    mtd addSelectors(list: string)
    {
        for selector in Tokenize.split(list, ';'_u8)
        {
            .selectors.add(selector)
        }
    }

    // Adds one selector per element of `list`.
    mtd addSelectors(list: [..] const String)
    {
        for selector in list
        {
            .selectors.add(selector)
        }
    }
}
