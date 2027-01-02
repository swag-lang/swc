#global internal

using Core, Core.Threading, Vulkan

/*
A device that watches its shader folder draws with the latest successful save
([[Gpu.VulkanDevice.watchShaders]]).

The device remembers the files each live stage embeds ([[SwagEntryMark]]). When the
watcher reads a save, the next submission sends the affected pipelines to the pipeline
lanes. A later submission installs the entire batch once every result is ready. A
failed batch keeps the previously published pipelines, and a newer save supersedes a
batch that is still cooking.
*/

// What a device did of the shader files that it watches, from [[Gpu.VulkanDevice.shaderReload]].
public struct ShaderReloadStatus
{
    public
    {
        folder:   String     // Folder whose shader files are watched, or empty when the device watches none.
        files:    u32        // Shader files the folder holds.
        saves:    u64        // Times at least one of them changed.
        pending:  u32        // Pipelines waiting for the current reload batch to finish.
        reloaded: u64        // Pipelines replaced by one built from the changed files.
        failed:   u64        // Pipelines whose new shaders failed compilation or interface validation.
        message:  String     // What the last save needs from its author: the messages of the compiler, a file per line, or empty.
    }
}

// A shader file of the watched folder.
struct ShaderFile
{
    path:    String
    text:    String     // As a stage holds it, with its last line break.
    changed: bool       // Another text came since the last submission looked.
}

// A file that the stages of the program hold, as it was embedded.
//
// `file` is only right for the folder of [[VulkanShaderReload.placed]].
struct EmbeddedShaderFile
{
    name: String     // Name after [[SwagFileMark]], which can differ from the one on the disk.
    text: String
    file: u32 = Swag.U32.Max     // Its file in the folder, or `U32.Max` for a text that comes from elsewhere.
}

// A stage of a live pipeline.
struct ReloadableStage
{
    stage: Vulkan.Shader.Stage
    entry: String          // Its first line, with the function and its arguments.
    files: Array!{u32}     // Its files, in [[VulkanShaderReload.embedded]].
}

// A live pipeline whose every stage is a text.
struct ReloadablePipeline
{
    name:        String
    stages:      Array!{ReloadableStage}     // Empty for a handle without such a pipeline.
    built:       u64      // Hash of the published texts, or zero for the program's texts.
    waiting:     bool     // A file changed since.
    retryOnSave: bool     // Another pipeline in the previous save prevented this one from publishing.
}

// A stage that a lane compiles again.
struct ReloadedStage
{
    stage: Vulkan.Shader.Stage
    text:  String
    host:  String     // The text that the program embeds, whose interface it fills.
}

// The files that the pipelines of a device hold, and the folder that it watches for them, if there is one.
//
// The device thread owns `embedded` and `pipelines`. `lock` guards the files, the status and `folder`, which any thread changes.
#[Swag.NoCopy]
struct VulkanShaderReload
{
    lock:        Swag.Mutex
    files:       Array!{ShaderFile}
    status:      ShaderReloadStatus
    reported:    Array!{String}      // First lines of the messages of the last save, which several variants of a shader repeat.
    hasChanged:  Swag.AtomicFlag     // A file has another text, which no submission has looked at.
    hasWaiting:  bool                // A pipeline waits for the end of the cook before.
    hasBatch:    bool                // A reload batch has jobs on the device.
    appliedSave: u64                // Last save considered for a batch.
    ended:       [2] u32             // Pipelines reloaded, then kept as they were, that the console does not tell yet.
    folder:      u32                 // Changes each time that the device starts or stops to watch a folder.
    placed:      u32                 // The `folder` that `embedded` tells the files of.

    embedded:  Array!{EmbeddedShaderFile}
    pipelines: Array!{ReloadablePipeline}     // By handle.

    startLock: Swag.Mutex     // One start or stop at a time.
    scanLock:  Swag.Mutex     // One reading of the folder at a time, so that an older text never replaces a newer one.
    watchLock: Swag.Mutex     // Guards `watcher` when the thread opens it again while the device closes.
    watcher:   Directory.Watcher
    thread:    Threading.Thread
    isWatched: bool
    saved:     Sync.Event     // Signaled after each reading that found a change.
}

// Returns the shader files under `root`: every source in a folder named `shaders`.
func readShaderFiles(root: string)->Array!{ShaderFile} fail
{
    var result: #returntype
    for entry in try Directory.enumerateFiles(root, ".swg", recurse: true)
    {
        let folder = Path.directoryName(entry.fullName)
        if (Path.fileName(folder) orelse "") != "shaders"
        {
            continue
        }

        // An editor can still hold the file, or have emptied it before it writes: the caller reads it again.
        let source = catch File.readAllBytes(entry.fullName) orelse Array!{u8}{}
        if source.isEmpty()
        {
            continue
        }

        let embedded = shaderText(source.toSlice())
        result.add({entry.fullName, String.join(embedded, "\n")})
        Memory.free(cast #unconst ([*] u8, embedded.buffer), source.count)
    }

    return result
}

// Returns which of `files` is the source of an embedded file, or `U32.Max` for none.
//
// The name in a stage can be shorter or longer than the one on the disk (`glass.swg` for `tracedreflections.glass.swg`), and two
// files can share it, so the text decides. A file that changed since the program was built has no equal text: it is then
// the one of a fitting name with the most lines in common.
func shaderFileOf(files: [..] const ShaderFile, name, text: string)->u32
{
    if Utf8.startsWith(name, SwagGeneratedFilePrefix)
    {
        return Swag.U32.Max
    }

    for file, index in files where file.text == text
    {
        return cast(u32, index)
    }

    var result = Swag.U32.Max
    var most   = 0_u64
    for file, index in files
    {
        let onDisk = Path.fileName(file.path) orelse ""
        if onDisk != name and
           not Utf8.endsWith(onDisk, String.join(".", name)) and
           not Utf8.endsWith(name, String.join(".", onDisk))
        {
            continue
        }

        let common = commonLines(file.text, text)
        if common > most
        {
            result = cast(u32, index)
            most   = common
        }
    }

    return result
}

// Returns how many distinct lines of `a`, blank ones aside, `b` has too.
private func commonLines(a, b: string)->u64
{
    var lines: HashSet!{string}
    for line in Tokenize.splitLines(b) where line.count > 1
    {
        lines.add(line)
    }

    var result = 0_u64
    for line in Tokenize.splitLines(a) where line.count > 1 and lines.contains(line)
    {
        lines.remove(line)
        result += 1
    }

    return result
}

// Returns the name of a structure that both texts declare in different ways, or nothing.
//
// The renderer fills the structures of the shaders, so a program keeps the ones that it was built with.
func changedStructure(before, after: string)->string
    where result from before
{
    let olds = Tokenize.splitLines(before)
    let news = Tokenize.splitLines(after)
    for line, index in olds where Utf8.startsWith(line, "struct ")
    {
        for other, place in news where other == line
        {
            // The body goes to the first line with nothing but a closing brace: a structure of a shader holds no other one.
            var step = 1_u64
            while index + step < olds.count and
                  place + step < news.count and
                  olds[index + step] == news[place + step] and
                  olds[index + step] != "}"
            {
                step += 1
            }

            let isSame = index + step < olds.count and
                         place + step < news.count and
                         olds[index + step] == news[place + step]
            if not isSame
            {
                return line["struct ".count until]
            }
        }
    }

    return ""
}

// Checks that the program can still draw with a stage whose text changed: `next` in place of `host`, the one that it embeds.
//
// `hostBytes` is the size of the push constants that the program gives to the pipeline.
func checkReloadedInterface(next, host: *const Vulkan.Shader.Reflection, hostBytes: u32) fail
{
    let bytes = next.pushConstants.offset + next.pushConstants.size
    let given = host.pushConstants.size ? host.pushConstants.offset + host.pushConstants.size : hostBytes
    if next.pushConstants.size and bytes != given
    {
        fail Errors.BadParameterError{Errors.mkString(Format.toString("the % stage needs % bytes of push constants, but the program gives %: rebuild the program",
                                                                      next.stage.name(),
                                                                      bytes,
                                                                      given))}
    }

    if next.pushConstants.size and host.pushConstants.size and next.pushLayout.toSlice() != host.pushLayout.toSlice()
    {
        fail Errors.BadParameterError{Errors.mkString(Format.toString("the % stage changed its push-constant layout. Rebuild the program to use it.", next.stage.name()))}
    }

    if next.workgroupSize != host.workgroupSize
    {
        fail Errors.BadParameterError{Errors.mkString(Format.toString("the % stage has groups of % x % x %, but the program starts groups of % x % x %: rebuild the program",
                                                                      next.stage.name(),
                                                                      next.workgroupSize[0],
                                                                      next.workgroupSize[1],
                                                                      next.workgroupSize[2],
                                                                      host.workgroupSize[0],
                                                                      host.workgroupSize[1],
                                                                      host.workgroupSize[2]))}
    }

    if next.stage != .Vertex
    {
        return
    }

    for input in next.inputs
    {
        var isGiven  = false
        var sameType = false
        for known in host.inputs where known.location == input.location
        {
            isGiven = true
            if known.typeLayout.toSlice() == input.typeLayout.toSlice()
            {
                sameType = true
                break
            }
        }

        if not isGiven
        {
            fail Errors.BadParameterError{Errors.mkString(Format.toString("the vertex stage reads the attribute %, but the program does not give it: rebuild the program", input.location))}
        }

        if not sameType
        {
            fail Errors.BadParameterError{Errors.mkString(Format.toString("the vertex attribute % changed its shader type. Rebuild the program to use it.", input.location))}
        }
    }
}

// Vulkan maintenance4 permits consuming the first components of a wider output vector.
func matchesVaryingType(output, input: [..] const u32, maintenance4: bool)->bool
{
    if output == input
    {
        return true
    }

    if not maintenance4 or output.count < 3 or not input.count or output[0] != Vulkan.Shader.Spv.OpTypeVector
    {
        return false
    }

    if input[0] == Vulkan.Shader.Spv.OpTypeVector
    {
        return input.count >= 3 and output[1] > input[1] and output[2 until] == input[2 until]
    }

    return output[2 until] == input
}

// Links separately compiled classic stages before passing their words to Vulkan.
func checkReloadedVaryings(outputs, inputs: [..] const Vulkan.Shader.InterfaceVariable, maintenance4: bool) fail
{
    for ref input in inputs
    {
        var match, hasOutput = false
        for ref output in outputs where output.location == input.location
        {
            hasOutput = true
            if matchesVaryingType(output.typeLayout.toSlice(), input.typeLayout.toSlice(), maintenance4)
            {
                match = true
                break
            }
        }

        if not hasOutput
        {
            fail Errors.BadParameterError{Errors.mkString(Format.toString("the fragment stage reads varying location % without a vertex output", input.location))}
        }

        if not match
        {
            fail Errors.BadParameterError{Errors.mkString(Format.toString("the vertex output and fragment input have incompatible types at varying location %", input.location))}
        }
    }
}

impl VulkanShaderReload
{
    // Milliseconds without a change after which a save is complete: an editor can write a file in several steps, or several files.
    const QuietMs = 30_u32

    // Readings of a save after which a file that stays unreadable is left alone.
    const MaxReadings = 20_u32

    // Starts to watch the files of `folder`, in place of the former one. After a failure, the device watches nothing.
    mtd start(folder: string) fail
        where ends .watcher
        where ends .thread
    {
        Sync.scopedLock(ref .startLock)
        .close()

        // Tests and fixtures have shaders too: the sources of a module are under `src`.
        let sources = Path.combine(folder, "src")
        let root    = try Path.absolute(Directory.exists(sources) ? sources : String.from(folder))

        // A run at compile time has no thread: it reads the folder again when it is asked to. The others watch before they read, so
        // that no change is lost in between.
        if not Swag.jit()
        {
            .watcher = try Directory.watch(root, {recurse: true})
        }

        defer #fail .watcher.close()
        var files = try readShaderFiles(root)
        if files.isEmpty()
        {
            fail Errors.FileNotFoundError{"the folder has no shader file"}
        }

        scope
        {
            Sync.scopedLock(ref .lock)
            .status = {folder: root, files: cast(u32, files.count)}
            .files  = #move files
            .folder += 1
            .hasChanged.raise()
        }

        if Swag.jit()
        {
            return
        }

        defer #fail .forgetFolder()
        if not .saved.isValid()
        {
            .saved.init()
        }

        try .thread.init(ref watchShaderFiles, me)
        try .thread.start()
        .isWatched = true
    }

    // Stops to watch the folder. The pipelines go on with the shaders that they have.
    mtd stop()
        where ends .watcher
        where ends .thread
    {
        Sync.scopedLock(ref .startLock)
        .close()
    }

    private mtd close()
        where ends .watcher
        where ends .thread
    {
        if .isWatched
        {
            .thread.safeForceEnd()
            scope
            {
                Sync.scopedLock(ref .watchLock)
                .watcher.cancel()
            }

            .thread.wait()
            .isWatched = false
        }

        .forgetFolder()
    }

    private mtd forgetFolder()
        where ends .files
    {
        Sync.scopedLock(ref .lock)
        if not .files.isEmpty()
        {
            .files.clear()
            .reported.clear()
            .status = {}
            .ended  = [0, 0]
            .folder += 1
            .hasChanged.raise()
        }
    }

    // Finds the files of the program again in a folder that was watched since. The caller holds `lock`, on the device thread.
    mtd place()
    {
        if .placed == .folder
        {
            return
        }

        .placed      = .folder
        .appliedSave = 0
        for ref embedded in .embedded
        {
            embedded.file = shaderFileOf(.files.toSlice(), embedded.name, embedded.text)
        }

        // The program can be older than the folder: its pipelines then take the texts of the folder at once.
        for ref pipeline in .pipelines
        {
            // One that has the shaders of a former folder takes those of this one too.
            pipeline.waiting     = pipeline.built != 0 and not .files.isEmpty()
            pipeline.retryOnSave = false
            for stage in pipeline.stages
            {
                for index in stage.files
                {
                    pipeline.waiting = pipeline.waiting or .isEdited(index)
                }
            }
        }
    }

    // Returns whether a file of the program has another text in the folder.
    private mtd isEdited(index: u32)->bool
    {
        let embedded = ref .embedded[index]
        return embedded.file != Swag.U32.Max and .files[embedded.file].text != embedded.text
    }

    private mtd watch() fail
        where ends .watcher
    {
        .watcher = try Directory.watch(.status.folder, {recurse: true})
    }

    // Opens a watcher that stopped again, and returns whether the thread goes on.
    private mtd watchAgain(thread: *const Threading.Thread)->bool
        where ends .watcher
    {
        Sync.scopedLock(ref .watchLock)
        if thread.requestEnd.isRaised()
        {
            return false
        }

        .watcher.close()
        catch .watch() as error
        {
            Sync.scopedLock(ref .lock)
            .report(Format.toString("'%' is no longer watched: %", .status.folder, Errors.message(error)))
            return false
        }

        return true
    }

    // Waits until the folder is quiet, then reads it, again while one of its files cannot be read.
    private mtd readSave()
        where ends .watcher
    {
        for _ in MaxReadings
        {
            for _ in MaxReadings
            {
                let batch = catch .watcher.next(QuietMs) orelse Directory.WatchBatch{status: .Cancelled}
                if batch.status != .Changes
                {
                    break
                }
            }

            if .scan()
            {
                return
            }
        }
    }

    // Reads the files again and keeps the texts that changed for the next submission. Returns whether it could read every known file.
    //
    // Any thread can call it.
    mtd scan()->bool
    {
        Sync.scopedLock(ref .scanLock)
        var root:   String
        var folder: u32
        scope
        {
            Sync.scopedLock(ref .lock)
            root   = .status.folder
            folder = .folder
        }

        if root.isEmpty()
        {
            return true
        }

        var found   = catch readShaderFiles(root) orelse Array!{ShaderFile}{}
        var known   = 0_u64
        var isSaved = false
        scope
        {
            Sync.scopedLock(ref .lock)
            if folder != .folder
            {
                return true
            }

            for ref next in found
            {
                var isKnown = false
                for ref file in .files where file.path == next.path
                {
                    isKnown = true
                    known   += 1
                    if file.text != next.text
                    {
                        file.text    = #move next.text
                        file.changed = true
                        isSaved      = true
                    }

                    break
                }

                if not isKnown
                {
                    known += 1
                    .files.add(#move deref next)
                }
            }

            .status.files = cast(u32, .files.count)
            if isSaved
            {
                .status.saves   += 1
                .status.message = ""
                .reported.clear()
                .hasChanged.raise()
            }
        }

        if isSaved and .isWatched
        {
            .saved.signal()
        }

        return known == .files.count
    }

    // Tells the developer what a save needs, once for all the pipelines that say the same. The caller holds `lock`.
    mtd report(message: string)
    {
        let text      = Latin1.trim(message)
        let lineEnd   = Utf8.indexOf(text, "\n")
        let firstLine = lineEnd == Swag.U64.Max ? text : text[0 until lineEnd]
        for line in .reported where deref line == firstLine
        {
            return
        }

        .reported.add(firstLine)
        if not .status.message.isEmpty()
        {
            .status.message += "\n"
        }

        .status.message += text
        Console.printf("prism shader reload: %\n", text)
    }

    // Returns the place of a file that a stage holds, in `embedded`.
    private mtd embed(name, text: string)->u32
    {
        for file, index in .embedded where file.name == name and file.text == text
        {
            return cast(u32, index)
        }

        .embedded.add({name, text, shaderFileOf(.files.toSlice(), name, text)})
        return cast(u32, .embedded.count - 1)
    }

    // Remembers the files of a new pipeline, whose stages are `shaders`. One with a stage that is no text, as a function of the program, is left alone.
    mtd track(id: u32, shaders: ShaderSources)
    {
        var pipeline = ReloadablePipeline{name: shaders.name}
        let stages: [5] struct {stage: Vulkan.Shader.Stage, source: StageSource} = [{.Task, shaders.task}, {.Mesh, shaders.mesh}, {.Vertex, shaders.vertex}, {.Fragment, shaders.fragment}, {.Compute, shaders.compute}]

        Sync.scopedLock(ref .lock)
        .place()
        for given in stages where not given.source.isEmpty()
        {
            let text = given.source.wholeText()
            if not isSwagStage(text)
            {
                pipeline.stages.clear()
                break
            }

            var split  = splitStage!{ShaderStageFile}(text)
            var result = ReloadableStage{stage: given.stage, entry: split.entry}
            for piece in split.files
            {
                let index = .embed(piece.name, piece.text)
                result.files.add(index)
                pipeline.waiting = pipeline.waiting or .isEdited(index)
            }

            pipeline.stages.add(#move result)
        }

        while .pipelines.count < id
        {
            .pipelines.add({})
        }

        .hasWaiting        = .hasWaiting or pipeline.waiting
        .pipelines[id - 1] = #move pipeline
    }

    mtd forget(id: u32)
    {
        if id <= .pipelines.count
        {
            .pipelines[id - 1] = {}
        }
    }

    // Returns the text of a stage, from the folder, or as the program embeds it.
    mtd textOf(stage: *const ReloadableStage, fromFolder: bool)->String
    {
        var result = stage.entry
        for index in stage.files
        {
            let embedded = ref .embedded[index]
            result += SwagFileMark
            result += embedded.name
            result += "\n"
            result += fromFolder and embedded.file != Swag.U32.Max ? .files[embedded.file].text : embedded.text
        }

        return result
    }

    // Marks the pipelines that hold a changed file. The caller holds `lock`.
    mtd takeChanges()
    {
        .place()
        let saved    = .status.saves != .appliedSave
        .appliedSave = .status.saves
        for ref pipeline in .pipelines
        {
            if saved and pipeline.retryOnSave
            {
                pipeline.waiting     = true
                pipeline.retryOnSave = false
            }

            for stage in pipeline.stages
            {
                for index in stage.files where .embedded[index].file != Swag.U32.Max
                {
                    pipeline.waiting = pipeline.waiting or .files[.embedded[index].file].changed
                }
            }
        }

        for ref file, index in .files where file.changed
        {
            file.changed = false
            var isUsed = false
            for embedded in .embedded where embedded.file == index
            {
                isUsed = true
                let name = changedStructure(embedded.text, file.text)
                if name.count
                {
                    .report(Format.toString("%: the structure '%' changed, but the program keeps the one that it was built with: rebuild the program if the renderer fills it", file.path, name))
                }
            }

            if not isUsed
            {
                .report(Format.toString("%: no pipeline of the device holds this file yet", file.path))
            }
        }
    }

    // Returns the messages of the compiler with the paths and the columns of the disk, for a pipeline of `stages`.
    //
    // A stage has other names for its files, and no indentation.
    mtd placeMessages(message: string, stages: [..] const ReloadableStage)->String
    {
        var result: String
        for line in Tokenize.splitLines(message) where line.count != 0
        {
            let parts = Tokenize.split(line, ":")
            var path  = ""
            if parts.count > 3
            {
                for stage in stages
                {
                    for index in stage.files where .embedded[index].name == parts[0] and .embedded[index].file != Swag.U32.Max
                    {
                        path = .files[.embedded[index].file].path
                    }
                }
            }

            if not path.count
            {
                result.appendFormat("%\n", line)
                continue
            }

            let row    = catch StrConv.parseU64(parts[1]) orelse {value: 0, eat: 0, ovf: false}
            let column = catch StrConv.parseU64(parts[2]) orelse {value: 0, eat: 0, ovf: false}
            let head   = parts[0].count + parts[1].count + parts[2].count + 3
            result.appendFormat("%:%:%:%\n", path, row.value, column.value + indentationOf(path, row.value), line[head until])
        }

        return result
    }

    // Returns the spaces before the line `row` of a file, or none when it cannot be read.
    private func indentationOf(path: string, row: u64)->u64
    {
        let text  = catch File.readAllText(path) orelse String{}
        let lines = Tokenize.splitLines(text)
        if row == 0 or row > lines.count
        {
            return 0
        }

        let line   = lines[row - 1]
        var result = 0_u64
        while result < line.count and (line[result] == ' ' or line[result] == '\t')
        {
            result += 1
        }

        return result
    }
}

private func watchShaderFiles(thread: *const Threading.Thread)
{
    discard Swag.setCurrentThreadName("Prism Shader Watch")
    let reload = cast(*VulkanShaderReload, unwrap thread.userParam)
    while not thread.requestEnd.isRaised()
    {
        // A watcher that lost changes can also have stopped: it says so at the next read.
        let batch = catch reload.watcher.next() orelse Directory.WatchBatch{status: .Cancelled}
        if batch.status == .Cancelled and not reload.watchAgain(thread)
        {
            return
        }

        reload.readSave()
    }
}

public impl VulkanDevice
{
    // Watches the shader files under `folder` and applies successful reload batches at submission boundaries.
    //
    // Pass the module folder that contains the shaders, such as `std/modules/prism`.
    // The next submission starts cooking the edited stages. Fails when the folder has
    // no shader file or the device cannot compile shaders. Any thread can call this method.
    mtd watchShaders(folder: string) fail
    {
        if not .compilesShaders()
        {
            fail Errors.BadParameterError{"the device does not compile shaders"}
        }

        try .reload.start(folder)
    }

    // Stops to follow the shader files. The pipelines go on with the shaders that they have. Any thread can call it.
    mtd unwatchShaders()
    {
        .reload.stop()
    }

    // Returns what the device did of the shader files that it watches ([[Gpu.VulkanDevice.watchShaders]]).
    mtd shaderReload()->ShaderReloadStatus
    {
        Sync.scopedLock(ref .reload.lock)
        return .reload.status
    }

    // Reads the watched shader files now, for a folder whose changes the system does not report, such as one on a network volume.
    //
    // The next submission starts to build the pipelines that hold a changed one. Does nothing when no folder is watched.
    mtd rescanShaders()
    {
        discard .reload.scan()
    }
}

impl VulkanDevice
{
    private mtd const compilesShaders()->bool => .shaderCache?.canCookStage() orelse false

    // Remembers the files of a new pipeline, when the device has the compiler, and returns its handle.
    mtd trackShaders(pipeline: PipelineHandle, shaders: ShaderSources)->PipelineHandle
    {
        if pipeline.isValid() and .compilesShaders()
        {
            .reload.track(resourceSlot(pipeline.id), shaders)
        }

        return pipeline
    }

    // Gives the pipelines whose files changed to the lanes, at the start of a submission.
    mtd pollShaderReload()
    {
        let reload = ref .reload
        if reload.hasBatch or (not reload.hasChanged.isRaised() and not reload.hasWaiting)
        {
            return
        }

        // Lowered first: a file read from now on raises it again.
        reload.hasChanged.reset()
        reload.hasWaiting = false
        Sync.scopedLock(ref reload.lock)
        reload.takeChanges()
        // A save starts as a batch once the existing cooks of its pipelines have finished.
        for pipeline, index in reload.pipelines where pipeline.waiting and .hasCook(.pipelines[index].handleId)
        {
            reload.hasWaiting = true
            return
        }

        for ref pipeline, index in reload.pipelines where pipeline.waiting
        {
            pipeline.waiting = false
            .queueReload(reload, pipeline, cast(u32, index + 1))
        }
    }

    private mtd hasCook(pipeline: u64)->bool
    {
        for job in .cookJobs where job.pipeline == pipeline and not job.cancelled
        {
            return true
        }

        return false
    }

    private mtd queueReload(reload: *VulkanShaderReload, pipeline: *ReloadablePipeline, id: u32)
    {
        // A pipeline whose first cook failed has no state to build another one from.
        let live = ref .pipelines[id - 1]
        if live.layout == cast(VkPipelineLayout, 0)
        {
            return
        }

        var stages: Array!{ReloadedStage}
        var built = 0_u64
        var host  = 0_u64
        for stage in pipeline.stages
        {
            let text  = reload.textOf(stage, fromFolder: true)
            let given = reload.textOf(stage, fromFolder: false)
            built = Hash.xxHash64(text, built)
            host  = Hash.xxHash64(given, host)
            stages.add({stage.stage, .stageOfDevice(stage.stage, text), .stageOfDevice(stage.stage, given)})
        }

        if built == (pipeline.built ? pipeline.built : host)
        {
            return
        }

        reload.status.pending += 1
        reload.hasBatch = true
        let job = Memory.new!{VulkanCookJob}()
        job.device     = me
        job.pipeline   = live.handleId
        job.reloaded   = #move stages
        job.folder     = reload.folder
        job.reloadSave = reload.status.saves
        job.shaderHash = built == host ? 0 : built
        with let state = ref job.state
        {
            state.name             = pipeline.name
            .attributes       = live.attributes
            .cullMode         = live.cullMode
            .frontFace        = live.frontFace
            .depthTest        = live.depthTest
            .depthWrite       = live.depthWrite
            .depthCompare     = live.depthCompare
            .colorWriteMasks  = live.colorWriteMasks
            .alphaToCoverage  = live.alphaToCoverage
            .blend            = live.blend
            .depthBias        = live.depthBias
            .slopeBias        = live.slopeBias
            .dynamicDepthBias = live.dynamicDepthBias
            .dynamicFrontFace = live.dynamicFrontFace
            .topology         = live.topology
            for variant in live.variants
            {
                .variants.add({variant.colors, variant.samples, variant.depth})
            }
        }

        .cookJobs.add(job)
        .cookIndex.add(job)
        .submitMaterialCook(job)
    }

    // Specializes an edited compute stage for the device's capabilities.
    private mtd stageOfDevice(stage: Vulkan.Shader.Stage, text: string)->String
    {
        if stage == .Compute and .shaderCache
        {
            return .shaderCache.specializeCompute(text, .caps.maxStorageBufferBytes, true)
        }

        return text
    }

    // Returns the SPIR-V of a stage: found in a tier, else compiled, on a pipeline lane.
    //
    // What it compiles is published to no tier: a set that is shipped or shared never holds a shader being written.
    private mtd reloadWords(source: Vulkan.Shader.Source)->Array!{u32} fail
    {
        let cache  = unwrap .shaderCache
        var cooked = cache.findStage(source)
        return cooked.origin == .Missing ? try cache.compileStage(source) : #move cooked.words
    }

    // Builds the pipeline of a job from the texts of the folder, on a pipeline lane.
    mtd buildReloaded(job: *VulkanCookJob)->VulkanPipeline fail
    {
        var words:     [cast(u32, Vulkan.Shader.Stage.Mesh) + 1] StageWords
        var hosts:     Array!{Vulkan.Shader.Reflection}
        var hostBytes: u32
        for stage in job.reloaded
        {
            words[cast(u32, stage.stage)] = {owned: try .reloadWords({stage.text, stage.stage, stage.stage.name()})}
            let host = try .reloadWords({stage.host, stage.stage, stage.stage.name()})
            hosts.add(try Vulkan.Shader.Reflection.parseForReload(host.toSlice()))
            let range = hosts.back().pushConstants
            hostBytes = Math.max(hostBytes, range.offset + range.size)
        }

        var outputs, inputs: Array!{Vulkan.Shader.InterfaceVariable}
        for stage, index in job.reloaded
        {
            var next = try Vulkan.Shader.Reflection.parseForReload(words[cast(u32, stage.stage)].toSlice())
            try checkReloadedInterface(ref next, ref hosts[index], hostBytes)
            if stage.stage == .Vertex
            {
                outputs = #move next.outputs
            }
            else if stage.stage == .Fragment
            {
                inputs = #move next.inputs
            }

            for binding in next.bindings where (binding.kind == .StorageImage and not .storageImages) or
                                               (binding.kind == .AccelerationStructure and not .rayQuery)
            {
                fail Errors.BadParameterError{Errors.mkString(Format.toString("the % stage reads '%', but the device has no table for it", stage.stage.name(), binding.name))}
            }
        }

        let compute  = ref words[cast(u32, Vulkan.Shader.Stage.Compute)]
        let mesh     = ref words[cast(u32, Vulkan.Shader.Stage.Mesh)]
        let fragment = ref words[cast(u32, Vulkan.Shader.Stage.Fragment)]
        if not compute.isEmpty()
        {
            return try .buildComputePipeline(deref compute, job.state.name)
        }

        if not mesh.isEmpty()
        {
            return try .buildMeshPipeline(ref job.state, ref words[cast(u32, Vulkan.Shader.Stage.Task)], mesh, fragment)
        }

        if not fragment.isEmpty()
        {
            try checkReloadedVaryings(outputs.toSlice(), inputs.toSlice(), .maintenance4)
        }

        return try .buildPipeline(ref job.state, ref words[cast(u32, Vulkan.Shader.Stage.Vertex)], fragment)
    }

    // Counts a reload that ended, before its pipeline takes the place of the former one, and reports why it does not.
    mtd endReload(job: *VulkanCookJob)
    {
        let reload = ref .reload
        Sync.scopedLock(ref reload.lock)
        if job.folder != reload.folder
        {
            return
        }

        reload.status.pending -= 1
        if job.reloadSave != reload.status.saves
        {
            return
        }

        if job.cancelled
        {
            reload.ended[1] += 1
        }
        else if job.result.cookError.isEmpty()
        {
            reload.status.reloaded += 1
            reload.ended[0]        += 1
        }
        else
        {
            reload.status.failed += 1
            reload.ended[1]      += 1
            let error = unwrap job.result.cookError.value()
            let text  = Errors.message(error)
            if error is Vulkan.Shader.CompileError
            {
                reload.report(reload.placeMessages(text, reload.pipelines[resourceSlot(job.pipeline) - 1].stages.toSlice()))
            }
            else
            {
                reload.report(Format.toString("'%': %", job.state.name, text))
            }
        }

        if reload.status.pending == 0 and not reload.hasWaiting
        {
            Console.printf("prism shader reload: pipelines reloaded: %, kept as they were: %\n", reload.ended[0], reload.ended[1])
            reload.ended = [0, 0]
        }
    }
}
