using Core, Core.Errors, Gui

// The evidence that made a viewer available for a file.
enum ViewerChoiceSource
{
    Unknown
    FileName
    Extension
    Content
    Fallback
}

// One plugin offered for the current file and the basis on which it was offered.
struct ViewerPluginChoice
{
    pluginIndex: u64        // Index in [[ViewerPluginRegistry.plugins]].
    key:         String     // Stable identity copied from the plugin descriptor.
    source:      ViewerChoiceSource
    selector:    String     // Registered extension or exact filename, if matched.
}

// Viewer plugins available to Swag Scope, in selection order.
struct ViewerPluginRegistry
{
    plugins:   Array!{Viewer.Plugin}
    locations: Array!{LocationViewerEntry}

    // The first plugin registered for each selector, and the selectors made of several
    // extensions, such as `.tar.gz`, which only the end of a name tells.
    firstBySelector:   HashTable!{String, u64}
    compoundSelectors: Array!{String}
}

// The parts of a file name that select a viewer, lowered once: selectors are written in lower case.
private struct NameKey
{
    name:      String
    extension: String
}

private struct FileViewerKind
{
    extension: String
    plugins:   Array!{u64}
}

// Whether `selector` names several extensions at once, such as `.tar.gz`.
private func isCompoundSelector(selector: string)->bool => selector[0] == '.' and Utf8.contains(selector[1 to], ".")

private impl NameKey
{
    // An empty name has no part, so it selects no viewer but the wildcard one.
    func from(fileName: string)->NameKey
    {
        if not fileName.count
        {
            return {}
        }

        return {String.toLower(Path.fileName(fileName)), String.toLower(Path.extension(fileName))}
    }

    // Whether the name ends with the compound selector `suffix`, with something before it.
    mtd const hasCompoundExtension(suffix: string)->bool => suffix.count > .extension.count and
                                                            .name.count > suffix.count and
                                                            Utf8.endsWith(.name, suffix)

    // Returns matching name evidence, or `*` for the wildcard pass, or empty for a miss.
    mtd const matchingSelector(plugin: *const Viewer.Plugin, wildcard: bool)->string
    {
        for selector in plugin.selectors
        {
            var wanted: string
            if wildcard
            {
                wanted = "*"
            }
            else if (deref selector)[0] == '.'
            {
                let suffix = (deref selector).toString()
                if isCompoundSelector(suffix) and .hasCompoundExtension(suffix)
                {
                    return suffix
                }

                wanted = .extension
            }
            else
            {
                wanted = .name
            }

            if deref selector == wanted
            {
                return wanted
            }
        }

        return ""
    }
}

// Reads the beginning of a file, which is what every content probe decides from.
//
// A file that cannot be opened or read yields no bytes rather than an error: not being able to
// look inside says the same thing as looking and recognizing nothing.
private func readProbeHead(fileName: string, limit: u64)->Array!{u8}
{
    var result: #returntype
    var stream = catch File.openReadLive(fileName) { return result }

    result.resize(limit)
    var readErrorOutcome: Swag.Error
    var count: #decltype(expect stream.read(result.toSlice()))
    catch { count = try stream.read(result.toSlice()) } into readErrorOutcome
    let readError = readErrorOutcome.value()
    if readError != null
    {
        result.clear()
    }
    else
    {
        result.resize(count)
    }

    return result
}

// Creates the complete built-in plugin registry.
//
// Order is the whole content of this list: the first plugin whose selectors name a file is the one
// the reader gets, and the reading probes and the wildcard fallbacks follow in the order written
// here. A format that recognizes itself from its own bytes therefore has to be registered before
// the readers that answer for anything printable. Each descriptor comes from the viewer that
// implements it, so adding a format means adding one line here and nothing else.
func createViewerPluginRegistry()->ViewerPluginRegistry
{
    var result: #returntype
    expect result.register(Viewers.Html.viewerPlugin())
    expect result.register(Viewers.Code.viewerPlugin())
    expect result.register(Viewers.MarkdownText.viewerPlugin())
    expect result.register(Viewers.Notebook.viewerPlugin())
    expect result.register(Viewers.Captions.viewerPlugin())
    expect result.register(Viewers.Picture.viewerPlugin())
    expect result.register(Viewers.Film.viewerPlugin())
    expect result.register(Viewers.PdfDocument.viewerPlugin())
    expect result.register(Viewers.Sound.viewerPlugin())
    expect result.register(Viewers.Typeface.viewerPlugin())
    expect result.register(Viewers.Midi.viewerPlugin())
    expect result.register(Viewers.Trace.viewerPlugin())
    expect result.register(Viewers.Model.viewerPlugin())
    expect result.register(Viewers.Table.viewerPlugin())
    expect result.register(Viewers.Rtf.viewerPlugin())
    expect result.register(Viewers.Docx.viewerPlugin())
    expect result.register(Viewers.Odt.viewerPlugin())
    expect result.register(Viewers.Xlsx.viewerPlugin())
    expect result.register(Viewers.Ods.viewerPlugin())
    expect result.register(Viewers.Pptx.viewerPlugin())
    expect result.register(Viewers.Odp.viewerPlugin())
    expect result.register(Viewers.Odg.viewerPlugin())
    expect result.register(Viewers.Epub.viewerPlugin())
    expect result.register(Viewers.Comic.viewerPlugin())
    expect result.register(Viewers.Archive.viewerPlugin())
    expect result.register(Viewers.PlainText.viewerPlugin())
    expect result.register(Viewers.Binary.viewerPlugin())
    expect result.register(Viewers.Hex.viewerPlugin())
    expect result.register(Viewers.DiskUsage.locationPlugin())
    return result
}

impl ViewerPluginRegistry
{
    // Takes ownership of one plugin and registers it after validating the host-facing contract.
    mtd register(plugin: #move Viewer.Plugin) fail
    {
        if plugin.apiVersion != Viewer.ApiVersion
        {
            fail InvalidFormatError{Errors.mkString(Format.toString("viewer plugin '%' uses API version %, host needs %", plugin.key, plugin.apiVersion, Viewer.ApiVersion))}
        }

        if plugin.key.isEmpty()
        {
            fail InvalidFormatError{"viewer plugin key is missing"}
        }

        if plugin.key != plugin.key.toLower()
        {
            fail InvalidFormatError{Errors.mkString(Format.toString("viewer plugin key '%' is not lowercase", plugin.key))}
        }

        if plugin.staticName.isEmpty() and not plugin.resolveName
        {
            fail InvalidFormatError{Errors.mkString(Format.toString("viewer plugin '%' has no display name", plugin.key))}
        }

        if plugin.iconAtlas == null
        {
            fail InvalidFormatError{Errors.mkString(Format.toString("viewer plugin '%' has no icon document", plugin.key))}
        }

        if plugin.create == null
        {
            fail InvalidFormatError{Errors.mkString(Format.toString("viewer plugin '%' has no creation callback", plugin.key))}
        }

        if plugin.smokeFixture.isEmpty() or not Utf8.contains(plugin.smokeFixture.toString(), "/")
        {
            fail InvalidFormatError{Errors.mkString(Format.toString("viewer plugin '%' needs an extension-qualified smoke-fixture path", plugin.key))}
        }

        if plugin.selectors.isEmpty() and not plugin.probe
        {
            fail InvalidFormatError{Errors.mkString(Format.toString("viewer plugin '%' has no selector or content probe", plugin.key))}
        }

        for selector in plugin.selectors where selector.isEmpty()
        {
            fail InvalidFormatError{Errors.mkString(Format.toString("viewer plugin '%' has an empty selector", plugin.key))}
        }

        for current in .plugins where current.key == plugin.key
        {
            fail InvalidFormatError{Errors.mkString(Format.toString("viewer plugin key '%' is already registered", plugin.key))}
        }

        for selector in plugin.selectors where not .firstBySelector.contains(selector)
        {
            .firstBySelector.add(selector, .plugins.count)
            if isCompoundSelector(selector.toString())
            {
                .compoundSelectors.add(selector)
            }
        }

        .plugins.add(#move plugin)
    }

    // Prepares every registered plugin for the application that hosts it.
    //
    // A plugin publishes its translations here, before the selector has to name it and long before
    // the reader opens a file it can show.
    mtd attachTo(app: *Application)
    {
        for plugin in .plugins where plugin.attach
        {
            plugin.attach(app)
        }

        for entry in .locations where entry.plugin.attach
        {
            entry.plugin.attach(app)
        }
    }

    // Returns the plugin that stands for `fileName`, from its name alone.
    //
    // A list of files decorates a row per file, and reading the beginning of a file to decide
    // what it holds costs one open per row. That is invisible on a local disk and thirty
    // milliseconds a file across a network share, where a folder of six hundred films takes
    // twenty seconds of it before anything else in the window moves. A row therefore reads its
    // glyph from the name, which is what names are for; only the file a reader actually opens
    // is worth looking inside.
    //
    // The listing asks this of each of its files at every key of its filter, so the selectors are
    // looked up rather than compared one by one. The answer is that of [[NameKey.matchingSelector]]
    // over the plugins in order: a selector that names the file first, then the wildcard.
    mtd const namePlugin(fileName: string, pluginIndex: *u64)->bool
    {
        let key   = NameKey.from(fileName)
        var first = .firstPluginOf(key.extension)
        if key.name.count and key.name[0] != '.'
        {
            first = Math.min(first, .firstPluginOf(key.name))
        }

        for selector in .compoundSelectors where key.hasCompoundExtension(selector.toString())
        {
            first = Math.min(first, .firstPluginOf(selector))
        }

        if first == Swag.U64.Max
        {
            first = .firstPluginOf("*")
        }

        if first == Swag.U64.Max
        {
            return false
        }

        deref pluginIndex = first
        return true
    }

    // Returns the first plugin registered for `selector`, or `U64.Max`.
    private mtd const firstPluginOf(selector: String)->u64
    {
        let found = .firstBySelector.tryFind(selector)
        return found ? found.value : Swag.U64.Max
    }

    // Returns every viewer available for `fileName` in selection order.
    //
    // A movie container with playable sound alone goes to the sound viewer. For other files the
    // name is asked first, then the content, then the fallbacks. Reading the head is what makes
    // an extensionless note, a renamed archive or a Markdown page reach the viewer that can show it.
    mtd const choices(fileName: string, readLateMatroskaTracks = false, logicalName: string = "", bytes: maybe [..] const u8 = null)->Array!{ViewerPluginChoice}
    {
        var result:  #returntype
        var matched: Array!{bool}
        matched.resize(.plugins.count)
        let name = logicalName.count ? logicalName : fileName
        let key  = NameKey.from(name)

        let traceName = Viewers.Trace.canTryFile(name)
        let size      = traceName ? Viewers.Trace.ProbeLimit : Viewer.ProbeHeadSize
        var fileHead: Array!{u8}
        if bytes == null
        {
            fileHead = readProbeHead(fileName, size)
        }

        let source  = bytes orelse fileHead.toSlice()
        let head    = source[until Math.min(source.count, size)]
        var content = Viewer.ProbeContent{fileName: fileName, head: head[until Math.min(head.count, Viewer.ProbeHeadSize)], claimedText: true}

        if bytes == null and Viewers.Sound.hasMatroskaSound(fileName, content.head, readLateMatroskaTracks)
        {
            for plugin, index in .plugins where plugin.key == "sound"
            {
                result.add(ViewerPluginChoice{index, plugin.key, .Content})
                matched[index]      = true
                content.claimed     = true
                content.claimedText = false
                break
            }
        }

        // A proven trace is more specific than the generic source and archive viewers.
        for plugin, index in .plugins where plugin.key == Viewers.Trace.ViewerKey and Viewers.Trace.recognizes(head)
        {
            result.add(ViewerPluginChoice{index, plugin.key, .Content})
            matched[index]      = true
            content.claimed     = true
            content.claimedText = false
            break
        }

        // TypeScript sources and MPEG transport streams share `.ts`. The bytes tell them apart.
        if .namesTextAndMedia(ref key)
        {
            for plugin, index in .plugins where not matched[index] and
                                                plugin.matchNames and
                                                not plugin.textual and
                                                plugin.probe and
                                                key.matchingSelector(plugin, wildcard: false).count and
                                                plugin.probe(content)
            {
                result.add(ViewerPluginChoice{index, plugin.key, .Content})
                matched[index]      = true
                content.claimed     = true
                content.claimedText = false
                break
            }
        }

        for plugin, index in .plugins where plugin.matchNames and not matched[index]
        {
            let selector = key.matchingSelector(plugin, wildcard: false)
            if not selector.count
            {
                continue
            }

            let source = selector[0] == '.'_u8 ? ViewerChoiceSource.Extension : ViewerChoiceSource.FileName
            result.add(ViewerPluginChoice{index, plugin.key, source, selector})
            matched[index]      = true
            content.claimed     = true
            content.claimedText = content.claimedText and plugin.textual
        }

        for plugin, index in .plugins where not matched[index] and
                                            plugin.key != Viewers.Trace.ViewerKey and
                                            plugin.probe and
                                            plugin.probe(content)
        {
            result.add(ViewerPluginChoice{index, plugin.key, .Content})
            matched[index]      = true
            content.claimed     = true
            content.claimedText = content.claimedText and plugin.textual
        }

        for plugin, index in .plugins where not matched[index] and key.matchingSelector(plugin, wildcard: true).count
        {
            result.add(ViewerPluginChoice{index, plugin.key, .Fallback})
        }

        if traceName
        {
            for plugin, index in .plugins where not matched[index] and plugin.key == Viewers.Trace.ViewerKey
            {
                result.add(ViewerPluginChoice{index, plugin.key, .Fallback})
                break
            }
        }

        if bytes != null
        {
            for index in reversed(result.count) where not .plugins[result[index].pluginIndex].readsContent
            {
                result.removeAtOrdered(index)
            }
        }

        return result
    }

    // Whether a viewer of text and one of another kind both claim the name.
    private mtd const namesTextAndMedia(key: *const NameKey)->bool
    {
        var isText, isMedia = false
        for plugin in .plugins where plugin.matchNames and key.matchingSelector(plugin, wildcard: false).count
        {
            isText  = isText or plugin.textual
            isMedia = isMedia or not plugin.textual
        }

        return isText and isMedia
    }

    // Selects the same reader as opening the file. A named match is sufficient unless the
    // container may actually be audio, a JSON file may be a trace, the name belongs to text and to
    // media, or a reader was chosen explicitly.
    mtd const previewReader(path, logicalName, preferred: string)->string
    {
        if not preferred.count and
           not Path.hasExtension(logicalName, ".mkv") and
           not Path.hasExtension(logicalName, ".webm") and
           not Viewers.Trace.canTryFile(logicalName)
        {
            let name = NameKey.from(logicalName)
            if not .namesTextAndMedia(ref name)
            {
                for ref plugin in .plugins where plugin.matchNames and name.matchingSelector(plugin, wildcard: false).count
                {
                    return plugin.key
                }
            }
        }

        let offered = .choices(path, readLateMatroskaTracks: true, logicalName: logicalName)
        for ref choice in offered where choice.key == preferred
        {
            return .plugins[choice.pluginIndex].key
        }

        return offered.isEmpty() ? "" : .plugins[offered[0].pluginIndex].key.toString()
    }

    // Checks whether one viewer is offered without reading the file when its name suffices.
    mtd const offersViewer(fileName: string, pluginIndex: u64, probe = true)->bool
    {
        let plugin = ref .plugins[pluginIndex]
        let key    = NameKey.from(fileName)
        let named  = plugin.matchNames and key.matchingSelector(plugin, wildcard: false).count
        if named or key.matchingSelector(plugin, wildcard: true).count
        {
            return true
        }

        if not probe or not plugin.probe
        {
            return false
        }

        let choices = .choices(fileName)
        for choice in choices where choice.pluginIndex == pluginIndex
        {
            return true
        }

        return false
    }

    private mtd const fileViewerKind(fileName: string)->FileViewerKind
    {
        var result: #returntype
        var key = NameKey.from(fileName)
        for plugin, index in .plugins where plugin.matchNames and key.matchingSelector(plugin, wildcard: false).count
        {
            result.plugins.add(index)
        }

        result.extension = #move key.extension
        return result
    }

    private mtd const matchesKind(fileName: string, kind: *const FileViewerKind)->bool
    {
        if kind.plugins.isEmpty()
        {
            return String.toLower(Path.extension(fileName)) == kind.extension and not .explicitlySupports(fileName)
        }

        let key = NameKey.from(fileName)
        for index in kind.plugins where key.matchingSelector(ref .plugins[index], wildcard: false).count
        {
            return true
        }

        return false
    }

    // Reports whether two files share one explicitly registered viewer, or the same extension
    // when neither has a format-specific viewer.
    mtd const sharesViewer(a, b: string)->bool
    {
        let kind = .fileViewerKind(a)
        return .matchesKind(b, ref kind)
    }

    // Keeps files of the current file's kind in their original folder order.
    mtd const filesSharingViewer(fileName: string, files: [..] const String)->Array!{String}
    {
        var result: #returntype
        let kind = .fileViewerKind(fileName)
        for ref file in files where .matchesKind(deref file, ref kind)
        {
            result.add(deref file)
        }

        return result
    }

    // Reports whether `fileName` has an explicitly registered extension or exact name.
    mtd const explicitlySupports(fileName: string)->bool
    {
        let key = NameKey.from(fileName)
        for plugin in .plugins where plugin.matchNames and key.matchingSelector(plugin, wildcard: false).count
        {
            return true
        }

        return false
    }
}
