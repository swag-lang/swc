#global internal
#global namespace Canvas

using Core, Core.Threading

/*
Live editing of a script: while the compiler runs a script, the canvas watches its file, and draws with the shaders that were saved
last, without a restart.

A thread reads the stamp of the file. When it changes, it starts the compiler that runs the script as another process, which compiles
the shaders that the canvas uses and nothing else of the program. The next image replaces their pipelines. A text that does not
compile leaves the former ones, and the view shows the messages of the compiler.

The program around the shaders goes on as it started. A shader whose structures no longer are those that this program fills is
refused, until the script starts again.
*/

// A shader of the program, and what the last save of the script made of it.
struct LiveShader
{
    #[Swag.View]
    host:  maybe *const Swag.ShaderCode     // Shader that the program holds, which names it everywhere in the canvas.
    code:  Swag.ShaderCode = {name: "", words: []}     // Its new code, whose name and lists are those of `host`.
    words: Array!{u32}     // Words of `code`, or nothing when it has none.
    inputs:  Array!{Swag.Shader.Varying}     // Owned inputs referenced by the replacement.
    outputs: Array!{Swag.Shader.Varying}     // Owned outputs referenced by the replacement.
}

// What the compiler tells of a shader that it compiled alone.
struct LiveDescription
{
    stage:              u32
    workgroup:          [3] u32
    constantSize:       u32
    specializationSize: u32
    structures:         Array!{u64}
    constantLayout:     u64
    specializationLayout: u64
    inputs:               Array!{Swag.Shader.Varying}
    outputs:              Array!{Swag.Shader.Varying}
    hasVaryingInfo:        bool
}

// Watches the script that runs, and compiles its shaders again when it is saved.
//
// The thread that paints calls every function. `lock` guards what it shares with the thread that watches.
#[Swag.NoCopy]
struct LiveShaders
{
    script:   String     // File of the script.
    compiler: String     // Program that runs it.
    folder:   String     // Directory of the compiled modules.
    thread:   Threading.Thread
    lock:     Swag.Mutex
    known:    Array!{*const Swag.ShaderCode}     // Shaders that the canvas uses.
    made:     Array!{*LiveShader}     // Result of the last save, that the canvas did not take yet.
    message:  String                  // What the last save needs from its author, or empty.
    isSaved:  bool                    // The file is not the one that the program was made from.
    isNew:    bool                    // The canvas uses a shader that was not compiled since the last save.
    hasNews:  Swag.AtomicFlag         // `made` or `message` changed.
}

// Reads what the line of a shader tells in `result`. Returns whether it is the line of `name`.
func readDescription(line, name: string, result: *LiveDescription)->bool
{
    const Mark = "[swag.shader] "
    let nameAt = Utf8.indexOf(line, " name=")
    if not Utf8.startsWith(line, Mark) or
       nameAt == Swag.U64.Max or
       line[nameAt + 6 until line.count] != name
    {
        return false
    }

    func numbers(text: string)->Array!{u64}
    {
        var result: #returntype
        for word in Tokenize.split(text, ','_u8) where word.count != 0
        {
            let number = catch StrConv.parseU64(word) { continue }
            result.add(number.value)
        }

        return result
    }

    deref result = {}
    var hasInputs, hasOutputs: bool
    for field in Tokenize.split(line[Mark.count until nameAt], " ")
    {
        let equal = Utf8.indexOf(field, "=")
        if equal == Swag.U64.Max
        {
            continue
        }

        let key = field[0 until equal]
        let payload = field[equal + 1 until field.count]
        if key == "inputs"
        {
            hasInputs = readVaryings(payload, ref result.inputs)
            continue
        }

        if key == "outputs"
        {
            hasOutputs = readVaryings(payload, ref result.outputs)
            continue
        }

        let values = numbers(payload)
        let first  = values.isEmpty() ? 0_u32 : cast(u32, values[0] & 0xFFFFFFFF)
        switch key
        {
        case "stage":
            result.stage = first

        case "constants":
            result.constantSize = first

        case "specialization":
            result.specializationSize = first

        case "structures":
            result.structures = values

        case "constantlayout" where values.count == 1:
            result.constantLayout = values[0]

        case "specializationlayout" where values.count == 1:
            result.specializationLayout = values[0]

        case "workgroup" where values.count == 3:
            for value, i in values
            {
                result.workgroup[i] = cast(u32, value)
            }

        default:
            break
        }
    }

    result.hasVaryingInfo = hasInputs and hasOutputs
    return true
}

// Decodes the compiler's location and component word for each reflected varying.
private func readVaryings(text: string, result: *Array!{Swag.Shader.Varying})->bool
{
    const Interpolations: [5] Swag.Shader.Interpolation = [.Smooth, .Linear, .Sample, .Flat, .PerPrimitive]
    var position = 0_u64
    var havePosition = false
    for word in Tokenize.split(text, ','_u8) where word.count != 0
    {
        let parsed = catch StrConv.parseU64(word) { return false }
        let bits = parsed.value
        if havePosition
        {
            let width         = bits & 0xFF
            let lanes         = (bits >> 8) & 0xFF
            let kind          = (bits >> 16) & 0xFF
            let interpolation = bits >> 24
            if width != 32 or lanes == 0 or lanes > 4 or
               kind > cast(u8, Swag.Shader.VaryingKind.Integer) or
               interpolation >= Interpolations.count
            {
                return false
            }

            result.add({location: cast(u32, position & 0xFFFFFFFF),
                        arrayLength: cast(u32, position >> 32),
                        width: cast(u8, width),
                        lanes: cast(u8, lanes),
                        kind: kind == 0 ? Swag.Shader.VaryingKind.Float : .Integer,
                        interpolation: Interpolations[interpolation]})
            havePosition = false
        }
        else
        {
            position = bits
            havePosition = true
        }
    }

    return not havePosition
}

// Returns whether a program made for `host` can give its values to another version of this shader.
func fitsProgram(host: *const Swag.ShaderCode, next: *const LiveDescription)->bool
{
    if next.stage != cast(u32, host.stage) or
       next.constantSize != host.constantSize or
       next.specializationSize != host.specializationSize or
       next.constantLayout != host.constantLayout or
       next.specializationLayout != host.specializationLayout
    {
        return false
    }

    // The upper half names a structure, and the lower half is its layout.
    for former in host.structures
    {
        for structure in next.structures where structure >> 32 == former >> 32 and structure != former
        {
            return false
        }
    }

    return true
}

// Returns what a developer needs of the output of the compiler: its errors, without the lines about the command.
func messagesOf(output, script: string)->String
{
    let folder = String.join(Path.directoryName(script) orelse "", "/")
    var text   = String.from(output)
    text.replace("\\", "/")
    var plain = folder
    plain.replace("\\", "/")
    text.replace(plain, "")

    var result: #returntype
    for line in Tokenize.splitLines(text) where not Utf8.startsWith(line, "sema ") and not Utf8.startsWith(line, "command ")
    {
        result.append(line)
        result.append("\n")
    }

    return String.from(Latin1.trim(result))
}

impl LiveShaders
{
    // Milliseconds between two looks at the file.
    const LookMs = 60_u64

    // Starts to watch the script that this process runs, or returns null when it runs none.
    //
    // A run away from the machine, as a test, never edits its script.
    func openForScript()->maybe *LiveShaders
    {
        let script = Env.executablePath()
        if not Path.hasExtension(script, ".swgs") or Env.isSandboxed() or Env.isSmokeRun() or Swag.jit()
        {
            return null
        }

        let compiler = catch Env.Process.currentExecutablePath() orelse String{}
        if not Utf8.startsWith(Path.fileName(compiler) orelse "", "swc")
        {
            return null
        }

        let live: maybe *LiveShaders = catch open(script, compiler) { return null }
        return live
    }

    // Starts to watch `script`, that `compiler` runs. Release the result with [[close]].
    func open(script, compiler: string)->*LiveShaders fail
    {
        let result = Memory.new!{LiveShaders}()
        defer #fail Memory.delete(result)
        result.script   = script
        result.compiler = compiler
        result.folder   = Path.combine(Env.getSpecialDirectory(.Temp).toString(), Format.toString("swag-canvas-%", Env.Process.currentProcessId()).toString())
        try result.thread.init(ref watch, result)
        try result.thread.start()
        return result
    }

    // Stops the thread and releases everything.
    func close(live: *LiveShaders)
    {
        live.thread.safeForceEnd()
        live.thread.wait()
        for shader in live.made
        {
            Memory.delete(shader)
        }

        catch Directory.delete(live.folder, recurse: true)
        Memory.delete(live)
    }

    // Adds a shader to those that a save compiles again.
    mtd use(shader: *const Swag.ShaderCode)
    {
        Sync.scopedLock(ref .lock)
        if Slice.findLinear(.known.toSlice(), shader) == Swag.U64.Max
        {
            .known.add(shader)
            .isNew = true
        }
    }

    // Takes the shaders of the last save, which the caller then owns, and what it needs from its author. Returns whether there is
    // something new.
    mtd take(shaders: *Array!{*LiveShader}, message: *String)->bool
    {
        if not .hasNews.isRaised()
        {
            return false
        }

        Sync.scopedLock(ref .lock)
        .hasNews.reset()
        deref shaders = #move .made
        deref message = .message
        return true
    }

    // Waits for each save until the canvas closes.
    private func watch(thread: *const Threading.Thread)
    {
        discard Swag.setCurrentThreadName("Canvas Watch")
        let live = cast(*LiveShaders, unwrap thread.userParam)
        var last = live.stamp()
        while not thread.requestEnd.isRaised()
        {
            Thread.sleep(Time.Duration.fromMilliseconds(LookMs))
            let next = live.stamp()
            if next != last
            {
                // An editor can write a file in several steps: wait until it is the same at two looks.
                Thread.sleep(Time.Duration.fromMilliseconds(LookMs / 2))
                if live.stamp() != next or not next
                {
                    continue
                }

                last = next
                Sync.scopedLock(ref live.lock)
                live.isSaved = true
                live.isNew   = true
            }

            live.compile(thread)
        }
    }

    // Returns a number that changes with the file, or zero when it cannot be read.
    private mtd const stamp()->u64
    {
        let info = catch File.info(.script) { return 0 }
        let time = info.lastWriteTime
        return Hash.xxHash64(Format.toString("% % % % % % %", time.day, time.hour, time.minute, time.second, time.millisecond, info.size, info.identity)) | 1
    }

    // Compiles the shaders of the canvas, if the script was saved since.
    private mtd compile(thread: *const Threading.Thread)
    {
        var shaders: Array!{*const Swag.ShaderCode}
        scope
        {
            Sync.scopedLock(ref .lock)
            if not .isSaved or not .isNew
            {
                return
            }

            .isNew  = false
            shaders = .known
        }

        var words: Array!{String}
        for word in ["sema", "-f", .script.toString(), "-bc", #cfg, "--shaders-dir", .folder.toString()]
        {
            words.add(word)
        }

        for shader in shaders
        {
            words.add("--shader")
            words.add(argumentOf(shader))
        }

        var made: Array!{*LiveShader}
        let output = catch .run(thread, words.toSlice()) as error
        {
            .publish(ref made, Format.toString("%", Errors.message(error)))
            return
        }

        if thread.requestEnd.isRaised()
        {
            return
        }

        var refused: String
        var found = 0_u64
        for shader in shaders
        {
            for line in Tokenize.splitLines(output)
            {
                var next: LiveDescription
                if not readDescription(Latin1.trim(line), shader.name, ref next)
                {
                    continue
                }

                found += 1
                if not fitsProgram(shader, ref next)
                {
                    refused.append(Format.toString("'%' now takes other values than the running program gives: start the script again\n", shader.name))
                    break
                }

                let path  = Path.combine(.folder, Format.toString("%.spv", shader.name).toString())
                let bytes = catch File.readAllBytes(path) orelse Array!{u8}{}
                if bytes.isEmpty() or bytes.count & 3
                {
                    found -= 1
                    break
                }

                let live = Memory.new!{LiveShader}()
                live.host = shader
                live.words.resize(bytes.count / 4)
                Memory.copy(live.words.storage(), bytes.storage(), bytes.count)
                live.code           = deref shader
                live.code.words     = live.words.toSlice()
                live.code.workgroup = next.workgroup
                // The new words can access different resources with the same push layout.
                live.code.resources       = []
                live.code.hasResourceInfo = false
                // The replaced entry may have moved. The live description carries no source location.
                live.code.sourceFile   = ""
                live.code.sourceLine   = 0
                live.code.sourceColumn = 0
                // The old companion entry still executes the previous shader.
                live.code.parameterVariant = null
                live.inputs                = #move next.inputs
                live.outputs               = #move next.outputs
                live.code.inputs           = live.inputs.toSlice()
                live.code.outputs          = live.outputs.toSlice()
                live.code.hasVaryingInfo   = next.hasVaryingInfo
                made.add(live)
                break
            }
        }

        if made.count != shaders.count
        {
            for shader in made
            {
                Memory.delete(shader)
            }

            made.clear()
            let message = found == shaders.count ? String.from(Latin1.trim(refused)) : messagesOf(output, .script)
            .publish(ref made, message.isEmpty() ? "the compiler did not produce all shader files" : message.toString())
            return
        }

        .publish(ref made, "")
    }

    // Returns the value of `--shader` that names a shader.
    private func argumentOf(shader: *const Swag.ShaderCode)->String
    {
        let end    = Math.min(Utf8.indexOf(shader.name, "!{"), shader.name.count)
        var result = String.from(shader.name[0 until end])
        for argument, i in shader.arguments
        {
            result.append(i ? "," : ":")
            result.append(Format.toString("%", argument))
        }

        return result
    }

    private mtd run(thread: *const Threading.Thread, words: [..] const String)->String fail
    {
        let views   = CommandLine.argumentViews(words)
        var process = try Env.startProcess({fileName: .compiler, arguments: views.toSlice(), standardOutput: .Pipe, standardError: .Pipe, consoleWindow: false})
        while not try process.tryWaitForExit(Time.Duration.fromMilliseconds(LookMs))
        {
            if thread.requestEnd.isRaised()
            {
                try process.kill()
                discard try process.waitForExit()
            }
        }

        return String.join(process.standardOutput(), process.standardError())
    }

    // Gives the result of a save to the canvas.
    private mtd publish(made: *Array!{*LiveShader}, message: string)
    {
        Sync.scopedLock(ref .lock)
        for shader in .made
        {
            Memory.delete(shader)
        }

        .made    = #move deref made
        .message = message
        .hasNews.raise()
    }
}
