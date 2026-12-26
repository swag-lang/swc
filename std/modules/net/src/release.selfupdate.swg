#global public

using Core, Core.Errors

// The list that each release archive holds: one installed file per line, relative, with `/`.
private const FileListName = "files.txt"
private const WorkName     = ".update"

// What [[Net.selfUpdate]] needs to know.
struct SelfUpdateOptions
{
    public
    {
        source:      maybe ReleaseSource = null     // Where the latest release is described.
        application: string = ""     // The name that starts its archives, such as `myapp`.
        installed:   string = ""     // The running version, as the release spells it.
        directory:   string = ""     // The installation, or empty for the folder of the program.
    }
}

private struct SelfUpdateState
{
    source:      maybe ReleaseSource
    application: String
    installed:   String
    directory:   String
    release:     Release
    root:        String     // The folder of the prepared files.
}

// One program updates one installation. The steps run on several threads, and each one works on its own copy.
#[Swag.Level("SelfUpdate")]
private var g_SelfUpdateLock: Swag.Mutex
#[Swag.GuardedBy("g_SelfUpdateLock")]
private var g_SelfUpdate: SelfUpdateState
private var g_SelfUpdateCancellation: Http.Cancellation

private func selfState()->SelfUpdateState
{
    Sync.scopedLock(ref g_SelfUpdateLock)
    return g_SelfUpdate
}

// Returns the steps that replace the running installation with a newer release.
//
// An installation is a folder that holds `files.txt`, the list of its files that a release archive
// carries. Without it, as beside a program just built, the steps are not available and nothing is
// ever downloaded or replaced. A replacement that a previous run left unfinished is ended here.
//
// The archive is the asset named `<application>-<version>-<system>-x86_64.zip` on Windows or
// `.tar.gz` on Linux, with `-devmode` before the extension in a `devmode` build. It holds its files
// directly or under one folder.
//
// ```swag
// let steps = Net.selfUpdate({source: source, application: "myapp", installed: "1.2.0"})
// ```
func selfUpdate(options: SelfUpdateOptions)->Env.UpdateSteps
{
    var directory = String.from(options.directory)
    if directory.isEmpty()
    {
        let executable = catch Env.Process.currentExecutablePath() orelse String{}
        if not executable.isEmpty()
        {
            directory = String.from(Path.directoryName(executable.toString()) orelse "")
        }
    }

    var state = SelfUpdateState{source: options.source,
                                application: options.application,
                                installed: options.installed,
                                directory: directory}
    var result: Env.UpdateSteps
    result.available = state.source and
                       not directory.isEmpty() and
                       File.exists(Path.combine(directory, FileListName))
    scope
    {
        Sync.scopedLock(ref g_SelfUpdateLock)
        g_SelfUpdate = #move state
    }

    if not result.available
    {
        return result
    }

    discard catch Env.finishReplacement(directory)
    result.check    = func||()->String fail => try selfCheck()
    result.prepare  = func||(progress: *Env.UpdateProgress) fail { try selfPrepare(progress) }
    result.install  = func||() fail { try selfInstall() }
    result.cancel   = func||() { g_SelfUpdateCancellation.cancel() }
    result.openPage = func||() { discard Env.openUrl(selfState().release.pageUrl) }
    return result
}

private func selfAsset(state: *const SelfUpdateState)->maybe *const ReleaseAsset
{
    #static if #os == Swag.TargetOs.Windows
    {
        const System    = "windows"
        const Extension = ".zip"
    }

    #static if #os != Swag.TargetOs.Windows
    {
        const System    = "linux"
        const Extension = ".tar.gz"
    }

    let suffix = #cfg == "devmode" ? "-devmode" : ""
    var name   = Format.toString("%-%-%-x86_64", state.application, state.release.version, System)
    name += suffix
    name += Extension
    for ref asset in state.release.assets
    {
        if asset.name == name
        {
            return asset
        }
    }

    return null
}

private func selfCheck()->String fail
{
    var state  = selfState()
    let status = try checkForUpdate(unwrap state.source, state.installed)
    var result: String
    if status.isNewer
    {
        state.release = status.release
        if selfAsset(ref state)
        {
            result = state.release.version
        }

        Sync.scopedLock(ref g_SelfUpdateLock)
        g_SelfUpdate.release = #move state.release
    }

    return result
}

private func selfPrepare(progress: *Env.UpdateProgress) fail
{
    let state = selfState()
    let asset = selfAsset(ref state)
    if not asset
    {
        fail InvalidFormatError{"the release has no archive for this system"}
    }

    g_SelfUpdateCancellation.flag.reset()
    let work = Path.combine(state.directory, WorkName)
    if Directory.exists(work)
    {
        try Directory.delete(work.toString(), recurse: true)
    }

    try Directory.create(work)
    let archive = Path.combine(work, "archive")
    try downloadAsset(asset, archive, {
        progress: func|progress|(received, total: u64) { progress.report(received, total) },
        cancellation: ref g_SelfUpdateCancellation})

    let staged = Path.combine(work, "staged")
    #static if #os == Swag.TargetOs.Windows
    {
        var reader = try Compress.Zip.Reader.openFile(archive)
        try Compress.Zip.extract(ref reader, staged)
    }

    #static if #os != Swag.TargetOs.Windows
    {
        var gzip: Compress.Gzip
        let bytes = try gzip.decompress((try File.readAllBytes(archive)).toSlice())
        try Compress.Tar.extract(bytes.toSlice(), staged)
    }

    // An archive names one folder, or holds its files directly.
    var root = String.from(staged)
    if not File.exists(Path.combine(root, FileListName))
    {
        for ref folder in try Directory.enumerateDirectories(staged)
        {
            if File.exists(Path.combine(folder.fullName, FileListName))
            {
                root = String.from(folder.fullName)
            }
        }
    }

    if not File.exists(Path.combine(root, FileListName))
    {
        fail InvalidFormatError{"the archive does not list its files"}
    }

    Sync.scopedLock(ref g_SelfUpdateLock)
    g_SelfUpdate.root = #move root
}

private func selfInstall() fail
{
    let state     = selfState()
    let installed = try File.readAllText(Path.combine(state.directory, FileListName))
    let next      = try File.readAllText(Path.combine(state.root, FileListName))

    var kept: HashTable!{string, bool}
    for line in Tokenize.splitLines(next.toString())
    {
        kept.add(line, true)
    }

    let previous = Tokenize.splitLines(installed.toString())
    var removed: Array!{string}
    for line in previous
    {
        if line.count and not kept.contains(line)
        {
            removed.add(line)
        }
    }

    try Env.replaceInstallation(state.root, state.directory, removed.toSlice())
    discard catch Directory.delete(Path.combine(state.directory, WorkName).toString(), recurse: true)
}
