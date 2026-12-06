#global public
#global namespace Env

using Core.Errors

/*
Process-wide isolation from real machine state.

A test or a smoke run must not be able to reach the files, the settings or the desktop of
the person running it. The sandbox is what makes that structural rather than a matter of
each test remembering to redirect: once it is armed, [[Core.Env.getSpecialDirectory]] answers
inside the sandbox, every write outside it fails, and the system mutations an application
performs on startup are refused.

It is armed by the runtime from the process command line before any `#init`, `#premain` or
`#main` code runs, so an application needs no knowledge of it.

These guards apply to Core operations, not arbitrary native calls. They do not make a path
check and its later filesystem mutation atomic against another process changing the path.

A run may also be granted a *corpus*: one directory outside the root that stays writable, for a
test whose reference data lives with its source. See [[Core.Env.grantCorpus]].

> ATTENTION:
> A refused operation fails; it is never a silent no-op. Isolation that quietly does nothing
> produces the same wrong-but-green result the sandbox exists to prevent.
*/
private var g_SandboxRoot: String
private var g_CorpusRoot:  String
private var g_Sandboxed:   bool
private var g_DefaultRoot: bool
private var g_DeniedCount: u64

// Run argument the compiler passes to a generated executable to isolate it. Either on its
// own, letting the process pick a private root, or followed by '=' and an explicit one.
private const SandboxArg = "swag.sandbox"

// Run argument granting a corpus, as 'swag.sandbox.corpus=<directory>'. The compiler's 'test'
// command passes the module or workspace whose tests are running.
private const CorpusArg = "swag.sandbox.corpus"

// Run argument bounding a smoke run, as 'swag.smoke=<frames>'.
private const SmokeArg = "swag.smoke"

// Frames a smoke run renders when the argument carries no usable count.
private const DefaultSmokeFrames = 50_u32

// Default-root names the arming hook tries before giving up: the plain process-id name first,
// then the fallback siblings for when a leftover under a name refuses to clear.
private const MaxDefaultRootNames = 4_u32

// Returns the operating-system identifier of the running process.
internal func currentProcessId()->u32 => cast(u32, Process.currentProcessId())

internal func findRunArgumentIn(arguments: [..] const string, name: string)->{ found: bool, value: String }
{
    var result: #returntype
    for arg in arguments
    {
        if not Utf8.startsWith(arg, name)
        {
            continue
        }

        if arg.count == name.count
        {
            result.found = true
            return result
        }

        if arg[name.count] == '='
        {
            result.found = true
            result.value = String.from(arg[name.count + 1 to])
            return result
        }
    }

    return result
}

// Builds a private sandbox root for this process under the real temporary directory.
//
// The starting point is read from the machine rather than through [[Core.Env.getSpecialDirectory]],
// which answers inside the sandbox once one is armed. A process that also executes code at
// compile time runs this hook more than once, and a root computed through the redirection would
// nest a second one under the first, which [[Core.Env.enterSandbox]] rejects as a change of root.
// Reading the real directory makes the answer the same on every pass, which is what turns a
// repeated arming into the no-op it is meant to be.
//
// The name comes from the process id rather than a random value: this runs as the first init
// hook of the program, ahead of whatever seeds a generator, and it makes the folder easy to
// match to a run that failed. A nonzero `ordinal` names a sibling of that root: the fallback
// the arming hook adopts when the leftover under the plain name refuses to clear.
internal func defaultSandboxRoot(ordinal: u32 = 0)->String
{
    let name = ordinal != 0 ? Format.toString("run-%-%", currentProcessId(), ordinal) : Format.toString("run-%", currentProcessId())
    return Path.combine(realSpecialDirectory(.Temp).toString(), "swag-sandbox", name.toString())
}

// Removes what a dead run left at `root`, so the run adopting that name starts on an empty one.
internal func clearLeftoverDefaultRoot(root: string) fail
{
    if Directory.exists(root)
    {
        try Directory.delete(root, recurse: true)
    }
}

// Arms the sandbox before any application code runs, when the launcher asked for it.
//
// 'swc test' and 'swc smoke' hand the root down as a run argument, so isolation is a property
// of how the process was started rather than something an application opts into. This runs as
// a module init hook, ahead of every '#init', '#premain' and '#main' in the program.
#init
{
    let request = findRunArgument(SandboxArg)
    if request.found
    {
        var root      = request.value
        let isDefault = root.isEmpty()
        if isDefault
        {
            if g_Sandboxed
            {
                // A second arming pass adopts whatever the first pass picked: the default name
                // may have fallen back to a sibling, and recomputing it here would read as a
                // change of root.
                root = g_SandboxRoot
            }
            else
            {
                // The operating system reuses process ids and the default root is named after
                // this one, so a dead run whose id came around again may have left files here.
                // Adopting them would hand this run that run's state — the opposite of what the
                // sandbox promises — so the root has to start empty. Only the default root is
                // ever cleared: no live process can hold this id, while an explicit root belongs
                // to the launcher. The clear itself can still fail while a third party — an
                // indexer, a cleaner walking the temporary directory — holds handles inside the
                // leftover, and that hold says nothing about this run: fall back to a fresh
                // sibling instead of dying, leaving the leftover findable for the run it names.
                var adopted = false
                for attempt in MaxDefaultRootNames
                {
                    root    = defaultSandboxRoot(cast(u32, attempt))
                    adopted = true
                    catch clearLeftoverDefaultRoot(root.toString())
                    {
                        adopted = false
                    }

                    if adopted
                    {
                        break
                    }
                }

                if not adopted
                {
                    Swag.print("[swag.sandbox] cannot clear the leftover sandbox root at '", root.toString(), "', nor adopt a sibling\n")
                    abortUnsandboxed()
                }
            }
        }

        catch enterSandbox(root.toString())
        {
            // Continuing unsandboxed would let the run reach real machine state, which is
            // exactly what the caller asked to prevent. The message is the only trace left
            // before the run dies, so it names both roots: that is what tells an unusable
            // request apart from a second arming that disagrees with the first.
            Swag.print("[swag.sandbox] cannot arm the sandbox at '", root.toString(), "'")
            if g_Sandboxed
            {
                Swag.print(", already armed at '", g_SandboxRoot.toString(), "'")
            }

            Swag.print("\n")
            abortUnsandboxed()
        }

        g_DefaultRoot = isDefault
    }

    let corpus = findRunArgument(CorpusArg)
    if corpus.found
    {
        catch grantCorpus(corpus.value.toString())
        {
            // A grant that does not hold is worse than no grant at all: the run keeps going and
            // every recording it was launched to make is refused one by one, which reads as a
            // test failure rather than as a launcher mistake.
            Swag.print("[swag.sandbox] cannot grant the corpus at '", corpus.value.toString(), "'\n")
            abortUnsandboxed()
        }
    }
}

// Removes the private root once the run that picked it is over.
//
// This runs as a drop hook of the program's deepest dependency, after every other module's
// '#drop', so nothing can still write inside the root. Only the default root is removed — an
// explicit one belongs to the launcher — and only in a generated executable: hosted by the
// compiler, the module set may arm again later and expects the root it left. Best effort by
// design: a file still held open must not turn the run that owns it into a failure, and a root
// left behind is cleared by the next run that draws the same process id. A run that dies before
// its drop hooks keeps its root, which is what makes a failure findable afterwards.
#drop
{
    // Closed child owners can still write into the private root until the reaper joins them.
    shutdownProcessesNative()
    if not g_Sandboxed or not g_DefaultRoot or (Swag.runtimeFlags() & .FromCompiler)
    {
        return
    }

    discard catch Directory.delete(g_SandboxRoot.toString(), recurse: true)
}

// Stops a run that asked to be isolated and could not be.
private func abortUnsandboxed(loc = #callerlocation)
{
    Swag.panic("sandbox setup failed", loc)
}

// Names a category of machine state an application mutates outside its own files.
enum SystemMutation
{
    ApplicationRegistration     // Registering the application with the shell.
    FileAssociation             // Claiming a file extension.
    AutoStart                   // Starting with the session.
    GlobalHotKey                // Reserving a system-wide keyboard shortcut.
    TrayIcon                    // Placing an icon in the notification area.
}

// Arms the sandbox at `root`, which becomes the answer to every special-directory query.
//
// `root` is created when missing. Arming twice with the same root is accepted; changing an
// armed root is not, because code may already hold paths derived from the previous one.
func enterSandbox(root: string) fail
{
    if root.count == 0
    {
        fail BadParameterError{"a sandbox needs a root directory"}
    }

    let normalized = absolutePath(root)

    if g_Sandboxed
    {
        if normalized == g_SandboxRoot
        {
            return
        }

        fail BadParameterError{"the sandbox root cannot change once armed"}
    }

    // A sandbox root normally sits two or more levels below the temporary directory.
    try Directory.create(normalized, recurse: true)

    g_SandboxRoot = normalized
    g_Sandboxed   = true
}

// Grants `root` as the corpus: the one directory outside the sandbox a run may still write.
//
// A test keeps its reference data next to its own source, so recording one — creating a snapshot
// that does not exist yet, or leaving the produced one beside the reference it diverged from —
// means writing into the sources under test. The sandbox refuses that, and it is right to: the
// escape belongs to whoever launched the run, not to the test asking for it. `swc test` grants
// the module or workspace it is testing, and nothing else; the machine stays out of reach.
//
// `root` must already exist. Granting twice with the same root is accepted; changing a granted
// root is not, because code may already hold paths derived from the previous one.
func grantCorpus(root: string) fail
{
    if root.count == 0
    {
        fail BadParameterError{"a corpus needs a root directory"}
    }

    let normalized = absolutePath(root)

    if not g_CorpusRoot.isEmpty()
    {
        if normalized == g_CorpusRoot
        {
            return
        }

        fail BadParameterError{"the corpus root cannot change once granted"}
    }

    // Never created, unlike the sandbox root: a corpus is an existing source tree, and a missing
    // one means the launcher named the wrong place rather than a place still to make.
    if not Directory.exists(normalized)
    {
        fail FileNotFoundError{"the corpus root does not exist", fileName: normalized.toString()}
    }

    g_CorpusRoot = normalized
}

// Reports whether the process is isolated from real machine state.
func isSandboxed()->bool => g_Sandboxed

// Reports whether the process is a smoke run: the real program, bounded by its launcher.
//
// Code driving its own loop instead of [Gui.Application.run](std.gui.html#Gui_Application_run)
// asks this to know when to stop.
// Nothing else should branch on it: a smoke run must exercise the same paths as a real one.
func isSmokeRun()->bool => smokeFrames() != 0

// Returns how many frames a smoke run renders before stopping, or zero outside one.
//
// A smoke run proves the real program starts and keeps running; the bound belongs to whoever
// launched it, so an application never has to recognize that it is being exercised.
func smokeFrames()->u32
{
    let request = findRunArgument(SmokeArg)
    if not request.found
    {
        return 0
    }

    // A marker with no usable count still means a bounded run, so fall back rather than
    // returning zero, which would read as "not a smoke run" and let the program run forever.
    let frames = catch StrConv.toU32(request.value.toString()) orelse 0
    return frames != 0 ? frames : DefaultSmokeFrames
}

// Returns the sandbox root, or an empty string when the process is not sandboxed.
func sandboxRoot()->string => g_SandboxRoot.toString()

// Returns the corpus root, or an empty string when the run was granted none.
func corpusRoot()->string => g_CorpusRoot.toString()

// Returns how many system mutations have been refused so far.
//
// A smoke run reports this: an application that still reaches for the registry or the shell
// on startup is not yet isolated, even though nothing failed.
func deniedSystemMutations()->u64 => g_DeniedCount

// Reports whether `mutation` must be refused, recording it when so.
//
// Call this at the boundary that performs the mutation and return without doing anything
// when it answers true. This is the one place a refusal is silent to the caller, because
// the caller is std itself and the tally is what surfaces it.
internal func denySystemMutation(mutation: SystemMutation)->bool
{
    discard mutation
    if not g_Sandboxed
    {
        return false
    }

    g_DeniedCount += 1
    return true
}

// Reports whether `path` names `root` itself or something below it.
//
// Invalid platform path names are rejected before resolution. Both sides are resolved first. Windows normalizes separator style and case; Linux preserves
// case and treats backslashes as ordinary filename bytes. An invalid or unresolvable path
// contains nothing. Linux resolves existing symbolic links before comparing containment.
func isInsideDirectory(root: string, path: string)->bool
{
    if root.count == 0
    {
        return false
    }

    if not Path.isValidPathName(root) or not Path.isValidPathName(path)
    {
        return false
    }

    var full = absolutePath(path)
    var base = absolutePath(root)
    if full.isEmpty() or base.isEmpty()
    {
        return false
    }

    #static if WINDOWS
    {
        full = full.toLower()
        base = base.toLower()
    }

    let f = full.toString()
    let r = base.toString()

    if f.count < r.count
    {
        return false
    }

    if f[until r.count] != r
    {
        return false
    }

    // A prefix match is not containment: 'C:/tmp/sandboxed' starts with 'C:/tmp/sandbox'.
    if f.count == r.count
    {
        return true
    }

    return Path.isDirectorySeparator(r[r.count - 1]) or Path.isDirectorySeparator(f[r.count])
}

// Reports whether `path` is inside the sandbox, which is always true when no sandbox is armed.
func isInsideSandbox(path: string)->bool
{
    if not g_Sandboxed
    {
        return true
    }

    return isInsideDirectory(g_SandboxRoot.toString(), path)
}

// Reports whether `path` is inside the granted corpus, which is always false when none was granted.
func isInsideCorpus(path: string)->bool => isInsideDirectory(g_CorpusRoot.toString(), path)

// Returns the sandbox stand-in for a well-known system directory, creating it on demand.
//
// Each kind gets its own sub-folder, so an application that puts its data under the documents
// folder and its settings under the application-data folder still sees two distinct places.
internal func sandboxSpecialDirectory(what: SpecialDirectory)->String
{
    var kind   = what
    let name   = Reflection.enumName(SpecialDirectory, ref kind, fullyQualified: false)
    var result = Path.combine(g_SandboxRoot.toString(), name.toString())

    Path.normalize(ref result)
    if not Directory.exists(result)
    {
        discard catch Directory.create(result)
    }

    return result
}

// Fails when `path` would be written outside the sandbox and outside the granted corpus.
//
// Every operation in [[Core.File]] and [[Core.Directory]] that creates, modifies or removes
// something calls this first. Outside a sandbox it is a single boolean test. Operations that
// remove the final directory entry itself pass followFinalEntry=false; every parent is still checked.
internal func guardWrite(path: string, followFinalEntry = true) fail
{
    if not g_Sandboxed
    {
        return
    }

    if not Path.isValidPathName(path)
    {
        fail InvalidFileNameError{fileName: mkString(path)}
    }

    var checked = String.from(path)
    if not followFinalEntry
    {
        let full = try Path.absolute(path)
        let name = Path.fileName(full)
        if name != null and name != "." and name != ".."
        {
            let parent = Path.directoryName(full)
            if parent != null and (isInsideSandbox(parent) or isInsideCorpus(parent))
            {
                checked = parent
            }
        }
    }

    if isInsideSandbox(checked) or isInsideCorpus(checked)
    {
        if try containsReparsePoint(checked)
        {
            fail SandboxError{"refusing to write through a reparse point", path: absolutePath(path).toString()}
        }

        return
    }

    fail SandboxError{"refusing to write outside the sandbox", path: absolutePath(path).toString()}
}

// Reports whether an existing component of `path` is a reparse point.
internal func containsReparsePoint(path: string)->bool fail
{
    let full         = try Path.absolute(path)
    let fullPath     = full.toString()
    let rootLength   = cast(u64, Path.rootLength(fullPath))
    var segmentBegin = rootLength

    for index in fullPath.count where index >= rootLength
    {
        let c = index < fullPath.count ? fullPath[index] : 0_u8
        if c != '/' and index != fullPath.count - 1
        {
            continue
        }

        let end = c == '/' ? index : index + 1
        if end > segmentBegin
        {
            let prefix = fullPath[until end]
            var attributes: File.FileAttributes
            var outcome:    Swag.Error
            catch { attributes = try File.attributes(prefix) } into outcome
            let error = outcome.value()
            if error != null
            {
                if error is Errors.FileNotFoundError
                {
                    return false
                }

                try outcome.raise()
            }

            if attributes.has(.ReparsePoint)
            {
                return true
            }
        }

        segmentBegin = index + 1
    }

    return false
}
