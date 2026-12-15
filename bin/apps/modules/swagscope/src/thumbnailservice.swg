#global internal

using Core, Pixel, Gui

private const ThumbnailMaxSize: u32 = 320

// One reusable renderer, owned and called by one Explorer background operation at a time.
struct ThumbnailService
{
    registry: ViewerPluginRegistry
    renderer: ThumbnailRenderer
    models:   maybe *Viewers.Model.ThumbnailWorker
    ready:    bool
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

    mtd render(path: string)->Image fail
    {
        .prepare()

        var image   = try renderThumbnail(ref .registry, ref .renderer, path, .models)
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

// Uses a plugin decoder when it has one, otherwise renders a bounded source sample.
func renderThumbnail(registry: *const ViewerPluginRegistry,
                     renderer: *ThumbnailRenderer,
                     path: string,
                     models: maybe *Viewers.Model.ThumbnailWorker = null)->Image fail
{
    var pluginIndex: u64
    let knownPlugin = registry.namePlugin(path, ref pluginIndex)
    if knownPlugin and registry.plugins[pluginIndex].thumbnail
    {
        let plugin = ref registry.plugins[pluginIndex]
        let image  = models and plugin.key == "model" ?
                     try models.render(path, ThumbnailMaxSize) :
                     try plugin.thumbnail!(path, ThumbnailMaxSize)
        if image.isValid() or Swag.isCancelled()
        {
            return image
        }
    }

    let viewerName = knownPlugin ? registry.plugins[pluginIndex].staticName : "File"
    let textual    = knownPlugin and registry.plugins[pluginIndex].textual
    if not renderer.bodyFont
    {
        deref renderer = try ThumbnailRenderer.create()
    }

    return try renderer.render(path, viewerName, textual)
}
