#global internal

using Core, Pixel, Gui

private const ThumbnailMaxSize: u32 = 320

// One reusable renderer, owned and called by one Explorer background operation at a time.
struct ThumbnailService
{
    registry: ViewerPluginRegistry
    models:   maybe *Viewers.Model.ThumbnailWorker
    ready:    bool
    palette:  ThumbnailPalette
}

impl ThumbnailService
{
    // Reports whether `path` is a picture, the one kind cheap enough to draw for a folder.
    mtd isPicture(path: string)->bool
    {
        .prepare()
        var pluginIndex: u64
        return .registry.namePlugin(path, ref pluginIndex) and .registry.plugins[pluginIndex].key == "image"
    }

    mtd render(path: string, selected: string = "")->Image fail
    {
        .prepare()

        var image   = try renderThumbnail(ref .registry, path, .models, .palette, selected)
        let largest = Math.max(image.width, image.height)
        if largest > ThumbnailMaxSize
        {
            let scale = cast(f32, ThumbnailMaxSize) / cast(f32, largest)
            image.resize(Math.max(1, cast(s32, cast(f32, image.width) * scale)),
                         Math.max(1, cast(s32, cast(f32, image.height) * scale)),
                         .Bilinear)
        }

        return image
    }

    private mtd prepare()
    {
        if not .ready
        {
            .registry = createViewerPluginRegistry()
            .ready    = true
        }
    }
}

// Uses the chosen reader's renderer, keeping its colors all the way to the tile.
func renderThumbnail(registry: *const ViewerPluginRegistry,
                     path: string,
                     models: maybe *Viewers.Model.ThumbnailWorker = null,
                     palette = ThumbnailPalette.Neutral,
                     selected: string = "")->Image fail
{
    let key = not selected.count ? registry.previewReader(path, path, "") : selected
    for ref plugin in registry.plugins where plugin.key == key
    {
        if thumbnailKindUsesTheme(key)
        {
            var colors: ThemeColors
            if palette == .Encre
            {
                colors.setDark()
            }
            else
            {
                colors.setLight()
            }

            return try renderThemedThumbnail(key, path, ThumbnailMaxSize, ref colors)
        }

        if models and key == "model"
        {
            return try models.render(path, ThumbnailMaxSize)
        }

        if plugin.thumbnail
        {
            return try plugin.thumbnail(path, ThumbnailMaxSize)
        }

        break
    }

    return {}
}

func thumbnailUsesTheme(registry: *const ViewerPluginRegistry, path: string)->bool
{
    var index: u64
    return registry.namePlugin(path, ref index) and thumbnailKindUsesTheme(registry.plugins[index].key)
}

func thumbnailKindUsesTheme(key: string)->bool
{
    switch key
    {
    case "code", "text", "hex", "binary", "json", "xml", "ini", "toml", "docx", "rtf",
         "html", "epub", "markdown", "notebook", "subtitle", "midi", "archive", "pptx",
         "odp", "odg", "xlsx", "ods", "table", "sound", "font", "trace", "shortcut":
        return true

    default: return false
    }
}

private func renderThemedThumbnail(key, path: string, side: u32, colors: *const ThemeColors)->Image fail
{
    using Viewers
    switch key
    {
    case "code", "text", "json", "xml", "ini", "toml": return try renderSourceThumbnail(path, side, colors, highlight: key != "text")
    case "hex":      return try Hex.renderThumbnail(path, side, colors)
    case "binary":   return try Binary.renderThumbnail(path, side, colors)
    case "docx":     return try Docx.renderThumbnail(path, side, colors)
    case "rtf":      return try Rtf.renderThumbnail(path, side, colors)
    case "html":     return try Html.renderThumbnail(path, side, colors)
    case "epub":     return try Epub.renderThumbnail(path, side, colors)
    case "markdown": return try MarkdownText.renderThumbnail(path, side, colors)
    case "notebook": return try Notebook.renderThumbnail(path, side, colors)
    case "subtitle": return try Captions.renderThumbnail(path, side, colors)
    case "midi":     return try Midi.renderThumbnail(path, side, colors)
    case "trace":    return try Trace.renderThumbnail(path, side, colors)
    case "shortcut": return try Shortcut.renderThumbnail(path, side, colors)
    case "archive":  return try Archive.renderThumbnail(path, side, colors)
    case "pptx":     return try Pptx.renderThumbnail(path, side, colors)
    case "odp":      return try Odp.renderThumbnail(path, side, colors)
    case "odg":      return try Odg.renderThumbnail(path, side, colors)
    case "xlsx":     return try Xlsx.renderThumbnail(path, side, colors)
    case "ods":      return try Ods.renderThumbnail(path, side, colors)
    case "sound":    return try Sound.renderThumbnail(path, side, colors)
    case "font":     return try Typeface.renderThumbnail(path, side, colors)
    case "table":    return try Table.renderThumbnail(path, side, colors)
    default:         return {}
    }
}
