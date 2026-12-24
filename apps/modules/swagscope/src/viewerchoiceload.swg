using Core, Gui

// Everything the worker learns about one requested file, handed to the window in one move.
struct ViewerClassifiedFile
{
    absoluteFileName: String
    fileSize:         String
    choices:          Array!{ViewerPluginChoice}
    folderFiles:      Array!{String}
    isDirectory:      bool
    exists:           bool
    observed:         ViewerFileWatch.Observation
    privacy:          File.MountPrivacy
}

// Classifies one requested file without making the GUI thread open or probe it.
struct ViewerChoiceLoad
{
    using operation:  Viewer.BackgroundOperation
    index:            maybe *ViewerPluginRegistry
    fileName:         String
    result:           ViewerClassifiedFile
    includeNeighbors: bool
    reuseFolder:      bool
    request:          u64
    iconSize:         f32     // Size and display scale of the glyph the title shows for the viewer; zero when nothing shows one.
    iconScale:        f32
}

impl ViewerChoiceLoad
{
    // Classifies `fileName` on the worker task: its absolute path, existence, viewer choices, size
    // and metadata, and the sorted files of its folder. `owner` receives a [[Gui.TaskEvent]] when
    // the classification ends. A nonzero `iconSize` also draws the viewer glyphs of that size ahead
    // of the window that shows them.
    mtd start(index: *ViewerPluginRegistry, fileName: string, owner: maybe *Wnd = null, includeNeighbors = true, reuseFolder = false, request = 0_u64, iconSize = 0.0_f32, iconScale = 1.0_f32)
        where .index keeps index
        where .owner keeps owner
        where .task keeps owner
    {
        Swag.assert(not .started)

        // The operation is reusable. A completed result was moved to the window, so rebuild every
        // owning field before the worker appends the next folder and history snapshot.
        .result           = {}
        .index            = index
        .fileName         = fileName
        .includeNeighbors = includeNeighbors
        .reuseFolder      = reuseFolder
        .request          = request
        .iconSize         = iconSize
        .iconScale        = iconScale

        let operation = me
        .submit(func|operation|()
        {
            var pathErrorOutcome: Swag.Error
            var absolute:         #decltype(expect Path.absolute(operation.fileName))
            catch { absolute = try Path.absolute(operation.fileName) } into pathErrorOutcome
            let pathError = pathErrorOutcome.value()
            if pathError != null
            {
                absolute = operation.fileName
            }

            if operation.task.isCancelled()
            {
                return
            }

            operation.result.absoluteFileName = #move absolute
            operation.result.privacy          = File.MountPrivacy.query(operation.result.absoluteFileName)
            operation.result.isDirectory      = Directory.exists(operation.result.absoluteFileName)
            operation.result.exists           = operation.result.isDirectory or File.exists(operation.result.absoluteFileName)
            if operation.result.exists and not operation.result.isDirectory
            {
                operation.result.choices  = operation.index!.choices(operation.result.absoluteFileName, readLateTracks: operation.includeNeighbors)
                operation.result.observed = ViewerFileWatch.observe(operation.result.absoluteFileName)
                if operation.result.observed.availability == .Present
                {
                    operation.result.fileSize = displaySize(ViewerFileWatch.observedSize(ref operation.result.observed))
                    if operation.includeNeighbors and operation.result.observed.hasVersion
                    {
                        catch
                        {
                            let path = operation.result.absoluteFileName
                            let info = try File.info(path)

                            // File.info can describe the link itself. Only publish times from
                            // a regular entry that still agrees with the opened revision.
                            if not info.attributes.has(.ReparsePoint) and
                               operation.result.observed.version.sameVersion(try File.version(path))
                            {
                                operation.result.observed.info = info
                            }
                        }
                    }
                }
            }

            // Every glyph of a size comes from one sheet, drawn whole the first time it is asked for.
            if operation.iconSize > 0
            {
                for choice in operation.result.choices
                {
                    operation.index!.plugins[choice.pluginIndex].iconAtlas?.prepare(operation.iconSize, operation.iconScale)
                }
            }

            // A thumbnail needs only its document; rescanning the folder for every tile is quadratic.
            if not operation.includeNeighbors or operation.reuseFolder or operation.task.isCancelled()
            {
                return
            }

            let folder = Path.directoryName(operation.result.absoluteFileName)
            if not folder
            {
                return
            }

            operation.result.folderFiles = catch Directory.enumerateFilePaths(folder)
            {
                return
            }

            // All paths have the same folder prefix, including its trailing separator.
            let prefixLength = folder.count + cast(u64, not Path.isDirectorySeparator(folder[folder.count - 1]))
            operation.result.folderFiles.sort(func|prefixLength|(a, b) => Text.compareNames(a.toSlice()[prefixLength to], b.toSlice()[prefixLength to]))
        },
                owner)
    }

    // Hands the classification to the caller once the worker is done with it.
    mtd finish()->ViewerClassifiedFile
    {
        Swag.assert(.isDone())
        .wait()
        return #move .result
    }

    mtd opDrop()
    {
        .wait()
    }
}
