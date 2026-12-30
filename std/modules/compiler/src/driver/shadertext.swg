#global public
#global namespace Driver

using Core

// Version of the code that the compiler generates for shaders.
//
// Raise it with every change that gives other words to a shader, an optimization as well as a correction: the caches then
// compile their shaders again. The test of the reference shaders in `driver.shadertext.swg` fails when it is forgotten.
const ShaderVersion = 3_u32

// Holds one source of a [[Compiler.Driver.ShaderText]].
struct ShaderPiece
{
    public name: string     // Name shown in the messages
    public text: string     // Text
}

// Compiles shaders from sources that a program holds, while it runs.
//
// The sources are parsed once. Each shader is then a program of its own, made of the function that the caller names and of
// what it needs, so that the code of a generic one only has what its arguments ask for. Nothing is read from the disk:
// the runtime is already inside the compiler.
//
// ```swag
// var text: Driver.ShaderText
// text.load([{"blur.swg", source}])
// let wide = text.compile("blur", [16, 1])
// ```
#[Swag.NoCopy]
struct ShaderText
{
    private files:   Array!{SourceFile}
    private units:   Array!{SyntaxUnit}
    private message: String     // What is wrong with the syntax, or nothing
}

impl ShaderText
{
    // Names the code that the compiler generates for shaders, for the keys of the caches that keep it.
    //
    // It follows [[Compiler.Driver.ShaderVersion]] alone: another compiler that gives the same shaders has the same name, and
    // the caches keep what they hold.
    func identity()->String => Format.toString("swc-shaders/%", ShaderVersion)

    // Parses the sources, replacing the previous ones. Their text is copied.
    //
    // A mistake is reported by every [[Compiler.Driver.ShaderText.compile]].
    mtd load(pieces: [..] const ShaderPiece)
        where ends .files
        where ends .message
        where ends .units
    {
        .message = ""
        .files.clear()
        .units.clear()
        .files.reserve(pieces.count)
        .units.resize(pieces.count)
        for piece in pieces
        {
            .files.add(SourceFile.fromText(piece.name, piece.text))
        }

        for ref file, i in .files
        {
            .units[i].parse(file)
            appendMessages(ref .message, file, ref .units[i].diagnostics)

            // The lines are known from now on, so that several threads can ask for them.
            discard file.locationOf(0)
        }
    }

    // Compiles the function `name`, which has a shader stage attribute, for the generic arguments given by their bits.
    //
    // The entry point of the module is named `entryPoint`, or as the function without it.
    // [[Compiler.SpirvShader.failure]] has the messages when something is wrong, one per line. At most `workers` threads
    // take part, or one per processor when it is zero.
    //
    // Several threads can compile shaders of the same sources at once, and of others. A compilation only reads the sources,
    // makes everything else for itself, and waits for no other one. Its result does not depend on what runs beside it.
    mtd const compile(name: string, arguments: [..] const u64 = [], workers = 1_u32, entryPoint = "")->SpirvShader
    {
        if .message.length
        {
            return SpirvShader{name: name, failure: .message}
        }

        let owner = cast #unconst (*ShaderText, me)
        var messages: Array!{DiagnosticList}
        var sources:  Array!{LoweringSource}
        messages.resize(.units.count)
        for i in .units.count
        {
            sources.add(LoweringSource{ref owner.files[i], ref owner.units[i], messages: ref messages[i]})
        }

        var place = ShaderPlace{name: name}
        place.arguments.add(arguments)
        var program = lowerDevice(sources.toSlice(),
                                  {
                                      arch: .SpirV,
                                      shaders: [#move place],
                                      configuration: "release",
                                      workers: workers,
                                      contractsFloats: true,
                                      hasTests: false,
                                      isShaderText: true,
                                      skipsValues: true},
                                  ref Semantic.DeviceParts)
        var failure: String
        for i in messages.count
        {
            appendMessages(ref failure, ref owner.files[i], ref messages[i])
        }

        if program.errorCount != 0
        {
            return SpirvShader{name: name, failure: #move failure}
        }

        if program.module.device.shaders.isEmpty()
        {
            return SpirvShader{name: name, failure: Format.toString("no function '%' has a shader stage attribute\n", name)}
        }

        markConstants(ref program.module, workers)
        optimizeModule(ref program.module, .Full, workers)
        if entryPoint.count
        {
            program.module.functions[program.module.device.shaders[0].function].name = entryPoint
        }

        var result = compileShader(ref program.module, 0)
        if result.failure.length
        {
            result.failure = owner.placed(result)
        }

        return result
    }

    // Returns what a device refuses, with its place in the sources.
    private mtd placed(shader: *const SpirvShader)->String
    {
        var base = 0_u32
        for ref file in .files
        {
            let next = base + cast(u32, file.count()) + 1
            if shader.position < next
            {
                let place = file.locationOf(shader.position - base)
                return Format.toString("%:%:%: a shader cannot have %\n", file.path, place.line, place.column, shader.failure)
            }

            base = next
        }

        return Format.toString("a shader cannot have %\n", shader.failure)
    }
}

// Appends the messages of a source, one per line, without the warnings.
private func appendMessages(result: *String, file: *SourceFile, messages: *const DiagnosticList)
{
    if not messages.hasErrors()
    {
        return
    }

    for ref item in messages.items where item.severity != .Warning
    {
        let place = file.locationOf(item.start)
        result.append(Format.toString("%:%:%: %\n", file.path, place.line, place.column, item.message))
    }
}
