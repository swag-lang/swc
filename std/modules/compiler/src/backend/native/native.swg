#global #[Swag.StrictSafety]
#global public

using Core

// Selects what [[Compiler.buildNative]] produces.
enum NativeOutput: u8
{
    Object            // A relocatable object, for a linker
    Executable        // A program that the system can run
    SharedLibrary     // A library that a program loads while it runs, or is linked with
}

// Selects the format of the file, and with it the system and the calling convention.
enum NativeFormat: u8
{
    Elf     // Linux on x86-64
    Pe      // Windows on x86-64
}

// Tells where a host function comes from.
struct NativeImport
{
    public symbol:  maybe string     // Name in the library, or null for [[Compiler.IrHostFunction.name]]
    public library: maybe string     // Shared library to load, such as `libc.so.6`; an object ignores it, and a library can leave it out for a symbol of the program that loads it

    // Number of the Linux system call that the function is, or [[Compiler.NoValue]].
    //
    // The function then needs no library and has no symbol. It takes at most six integers, and
    // returns what the system does: an error is a small number below zero.
    public systemCall: u32 = NoValue
}

// Gives the bytes of a file to link with a program.
struct NativeArchive
{
    public name:  string     // Name that the imports refer to: a path, or the name of a library
    public bytes: [..] const u8
}

// Gives a source of the module to [[Compiler.buildNative]], for the debug information.
struct NativeSource
{
    #[Swag.View]
    public file: *const SourceFile     // Text; its path is the one that a debugger looks for
}

// Gives a function of the module a name that other files can refer to.
struct NativeExport
{
    public function: u32     // Index in [[Compiler.IrModule.functions]]
    public symbol:   maybe string     // Name for the linker, or null for [[Compiler.IrFunction.name]]
}

// Describes a program to Windows, which shows these texts with the properties of its file.
struct NativeResources
{
    public icon:        [..] const u8 = []     // Content of an `.ico` file, or nothing
    public name:        string        = ""     // Name of the application
    public description: string        = ""
    public company:     string        = ""
    public copyright:   string        = ""
    public fileName:    string        = ""     // Name that the file has at first
    public version:     u32
    public revision:    u32
    public build:       u32
}

impl NativeResources
{
    // Returns whether something other than the name of the file describes the program.
    mtd const hasVersion()->bool
    {
        return .version != 0 or
               .revision != 0 or
               .build != 0 or
               .name.count + .description.count + .company.count + .copyright.count != 0
    }
}

// Selects how [[Compiler.buildNative]] turns a module into a file.
struct NativeOptions
{
    public output: NativeOutput     // Kind of file
    public format: NativeFormat = #os == Swag.TargetOs.Windows ? .Pe : .Elf     // Format of the file

    // Function that the process runs, or [[Compiler.NoValue]] for an object that another file starts.
    //
    // It returns nothing or an integer, whose low bits are the exit code. On Windows it takes no parameter, as
    // the system gives the arguments to whoever asks for them. On Linux it takes no parameter, or an
    // `I32`, the number of arguments of the process, or this number then an `I64`, the address of the
    // argument addresses. An object with an entry defines `_start`.
    public entry: u32 = NoValue

    // Host function that ends the process, or [[Compiler.NoValue]] to ask the system directly.
    //
    // Without it, a Windows process lasts until its other threads end too.
    //
    // It receives the exit code as an `I32` and must not return. Name the `exit` of the C library here
    // when the program writes through its streams: nothing else flushes them.
    public exit: u32 = NoValue

    // Function that runs when a trap stops the program, or [[Compiler.NoValue]] for none.
    //
    // It receives three `I32`: the [[Compiler.IrTrap]], the [[Compiler.IrInst.position]] and the index
    // of the function that stopped. If it returns, or without it, the program runs an invalid
    // instruction, which Linux reports as the signal `SIGILL` and Windows as the exception `0xC000001D`.
    public trap: u32 = NoValue

    // Function that runs in the handler of a fault of the processor, or [[Compiler.NoValue]] to let the system end
    // the process. Only a program with an entry and a trap function has one.
    //
    // It receives the `I32` number of the signal, the `I64` addresses of what the system tells about it, of the
    // state of the thread and of a table, the `I32` number of its rows, and the `I64` address of the routine that
    // calls the trap function, which is the start of the code. A row holds an offset in the code, with the
    // [[Compiler.IrInst.position]] from there on in its upper half. The last one is the end of the code.
    public fault: u32 = NoValue

    // Functions that run when a shared library is loaded and unloaded, or when a program that holds an object starts
    // and ends, or [[Compiler.NoValue]].
    //
    // They take no parameter, and what they return is ignored. Windows runs those of a library while no other library can
    // be loaded: they must not wait for another thread.
    public initialize: u32 = NoValue
    public finalize:   u32 = NoValue

    public imports: [..] const NativeImport = []     // Origin of each host function, in the order of [[Compiler.IrModule.hosts]]
    public exports: [..] const NativeExport = []     // Functions that other files can refer to; the others stay private

    // Where the loader looks first for the libraries of a Linux file, or nothing; `$ORIGIN` is the directory of the file.
    public runPath: string = ""

    // Archives and objects of other languages, for an executable or a shared library.
    //
    // An import finds its function there when its [[Compiler.NativeImport.library]] is the name of an archive. Only
    // the objects that the program needs are taken. Their constructors run when the program calls the import
    // `Swag.startLinked`, which each archive offers. For Windows, their destructors run when it calls `Swag.stopLinked`
    // or `Swag.exitLinked`, which ends the process with the code it receives.
    public archives: [..] const NativeArchive = []

    // Shared libraries that define what the archives need, and for Windows other archives. The program loads the libraries
    // that define something.
    public libraries: [..] const NativeArchive = []

    // Bytes at the start of the module data that the program never writes, a multiple of 16.
    //
    // An executable protects them. An object does so only when they are the whole data: a linker could
    // move the rest away from them, and the data is one block.
    public constantSize: u64

    // Let the system choose the address of an executable. A shared library always does.
    //
    // Without imports, the program needs no loader: it writes its own addresses when it starts. Windows always
    // chooses.
    public isPositionIndependent: bool

    // Name of a shared library for the programs linked with it, such as `libscene.so.1` or `scene.dll`, or none.
    public libraryName: string = ""

    public loader:    string = "/lib64/ld-linux-x86-64.so.2"     // Program that loads the libraries of a Linux executable
    public hasWindow: bool     // Windows gives no console to the executable

    public resources: NativeResources     // What Windows shows about an executable

    // Sources of the module, for a debugger to show their lines, or none for no debug information.
    //
    // They are the ones that [[Compiler.IrInst.position]] counts from: the first byte of the first one
    // is zero, and one byte follows each of them. An instruction at position zero has no line of its own.
    // Windows keeps this information in another file: [[Compiler.NativeOptions.debugName]] is needed too.
    public sources: [..] const NativeSource = []

    // Name of the file that receives the debug information of a Windows program or library, such as `scene.pdb`.
    //
    // A debugger looks for it beside the program. An object has no debug information.
    public debugName: string = ""

    // Tell how to leave each function, for the exceptions of other languages, for `backtrace` and for a
    // debugger.
    public hasUnwind: bool = true

    public hasSymbols: bool = true     // Name the private functions too, for debuggers; without it, an executable has no symbol table
}

// Compiles `module` to the bytes of an object, an executable or a shared library, without any other tool.
//
// The same module and options always give the same bytes. The module must pass
// [[Compiler.verifyModule]]: nothing checks it here.
//
// - The code follows the C convention of the system. It has no state besides the module data.
// - Only the host functions that the program uses are imported. Their
//   [[Compiler.IrHostFunction.address]] is ignored.
// - No page can be both written and executed. The addresses of the imports are
//   protected once the loader has written them.
// - The functions of a shared library call each other directly: another library cannot replace them.
// - Nothing limits the stack. A program that exhausts it receives `SIGSEGV` from the system. The one of
//   [[Compiler.compileProgram]] says so before it ends.
//
// It fails when an option refers to a function that does not exist or has another signature, when two
// symbols have the same name, when an executable has no entry or imports a function from no library,
// or when the program does not fit in two gigabytes.
//
// With [[Compiler.NativeOptions.debugName]], `debugFile` receives the content of the file of this name.
//
// At most `workers` threads take part, or one per processor when it is zero. The bytes do not depend on
// their number.
//
// ```swag
// let options = NativeOptions{output: .Executable, entry: 0}
// let bytes   = try buildNative(ref module, options)
// discard try File.writeAllBytes("program", bytes.toSlice())
// ```
func buildNative(module: *const IrModule, options: NativeOptions, workers = 0_u32, debugFile: maybe *Array!{u8} = null)->Array!{u8} fail
{
    return try buildNativeAgain(module, options, workers, debugFile, null)
}

// Does it with the machine code that `kept` has, and gives it the one of this time.
internal func buildNativeAgain(module: *const IrModule, options: NativeOptions, workers: u32, debugFile: maybe *Array!{u8}, kept: maybe *X64.KeptPieces)->Array!{u8} fail
{
    try checkOptions(module, options)

    let isRelocatable = options.isPositionIndependent or options.output == .SharedLibrary
    let start         = X64.ProcessStart{options.entry, options.exit, options.initialize, options.finalize, isRelocatable, not isRelocatable and options.output == .Executable and options.format != .Pe}
    var program       = Native.Program{
        module: module,
        loader: options.loader,
        name: options.libraryName,
        output: options.output,
        initialize: options.initialize,
        finalize: options.finalize,
        isRelocatable: isRelocatable,
        hasUnwind: options.hasUnwind,
        sources: options.sources,
        debugName: options.debugName,
        runPath: options.runPath,
        debugFile: options.debugName.count and options.sources.count ? debugFile : null}
    let systemCalls = try collectSystemCalls(module, options)
    let isWindows   = options.format == .Pe
    let hasStart    = options.entry != NoValue or (isWindows and options.output == .SharedLibrary)
    program.code         = try X64.generateNative(module, X64.abiOf(isWindows ? .Windows : .SystemV), options.trap, hasStart ? ref start : null, systemCalls.toSlice(), workers, options.fault, kept)
    program.constantSize = options.constantSize
    program.hasSymbols   = options.hasSymbols
    program.hasWindow    = options.hasWindow
    program.resources    = ref options.resources
    let fault = Pe.faultOfIcon(options.resources.icon)
    if fault.count and options.resources.icon.count
    {
        try refuse(Format.toString("the icon cannot be used: %", fault))
    }

    try collectSymbols(ref program, options)
    var linked: Native.Linked
    if options.output != .Object and options.archives.count
    {
        if isWindows
        {
            try Pe.linkObjects(ref program, options.archives, options.libraries, ref linked)
        }
        else
        {
            try Elf.linkObjects(ref program, options.archives, options.libraries, ref linked)
        }
    }

    if options.output == .Object
    {
        return isWindows ? try Pe.writeObject(ref program) : try Elf.writeObject(ref program)
    }

    return isWindows ? try Pe.writeImage(ref program) : try Elf.writeImage(ref program)
}

// Writes the archive that lets a linker of Windows use a shared library, which [[buildNative]] wrote with these names.
//
// `library` is the name of the file of the library, and `symbols` lists the functions that it exports.
func buildImportLibrary(library: string, symbols: [..] const string)->Array!{u8} => Pe.writeImportLibrary(library, symbols)

// Writes a static library: an archive that holds an object, which [[buildNative]] wrote with these exported names.
//
// `name` is the name of the object in the archive.
func buildArchive(name: string, object: [..] const u8, symbols: [..] const string, format: NativeFormat)->Array!{u8}
{
    var names: Array!{Native.ArchiveName}
    for symbol in symbols
    {
        names.add(Native.ArchiveName{String.from(symbol), 0})
    }

    var member: Array!{u8}
    member.add(object)
    return Native.writeArchive(name, [member], ref names, format)
}

internal func refuse(message: String) fail
{
    fail Errors.BadParameterError{Errors.mkString(message.toString())}
}

private func checkName(symbol: string) fail
{
    if symbol.count == 0 or Utf8.contains(cast([..] const u8, symbol), 0_u8)
    {
        fail Errors.BadParameterError{"a symbol, a library or a loader has an empty name, or a zero byte in it"}
    }
}

// Checks that the options refer to functions of the module that they can use.
private func checkOptions(module: *const IrModule, options: NativeOptions) fail
{
    if options.entry != NoValue
    {
        if options.entry >= module.functions.count
        {
            try refuse(Format.toString("the entry function % does not exist", options.entry))
        }

        let function = ref module.functions[options.entry]
        let count    = function.paramCount
        if count > (options.format == .Pe ? 0_u32 : 2) or
           (count > 0 and function.values[0] != .I32) or
           (count > 1 and function.values[1] != .I64) or
           IrType.isFloat(function.returnType)
        {
            try refuse(Format.toString("the entry function `%` does not have the signature of an entry", function.name))
        }
    }
    else if options.output == .Executable
    {
        fail Errors.BadParameterError{"an executable needs an entry function"}
    }

    if options.output == .SharedLibrary
    {
        if options.entry != NoValue
        {
            fail Errors.BadParameterError{"a shared library has no entry function"}
        }
    }

    if options.output != .Executable
    {
        for index in [options.initialize, options.finalize] where index != NoValue
        {
            if index >= module.functions.count
            {
                try refuse(Format.toString("the function % that starts or ends the library does not exist", index))
            }

            if module.functions[index].paramCount
            {
                try refuse(Format.toString("the function `%` that starts or ends the library has parameters", module.functions[index].name))
            }
        }
    }

    let hasCalls = options.initialize != NoValue or options.finalize != NoValue
    if hasCalls and options.output == .Executable or options.libraryName.count and options.output != .SharedLibrary
    {
        fail Errors.BadParameterError{"only a shared library has a name, and an executable has no functions that start and end it"}
    }

    if options.trap != NoValue
    {
        if options.trap >= module.functions.count
        {
            try refuse(Format.toString("the trap function % does not exist", options.trap))
        }

        let function = ref module.functions[options.trap]
        var isValid  = function.paramCount == 3 and function.returnType == .Void
        for i in function.paramCount where function.values[i] != .I32
        {
            isValid = false
        }

        if not isValid
        {
            try refuse(Format.toString("the trap function `%` does not take three `I32` and return nothing", function.name))
        }
    }

    if options.fault != NoValue
    {
        if options.entry == NoValue or options.trap == NoValue
        {
            fail Errors.BadParameterError{"a fault function needs an entry function and a trap function"}
        }

        if options.fault >= module.functions.count
        {
            try refuse(Format.toString("the fault function % does not exist", options.fault))
        }

        const Types: [6] IrType = [.I32, .I64, .I64, .I64, .I32, .I64]
        let function = ref module.functions[options.fault]
        var isValid  = function.paramCount == Types.count and function.returnType == .Void
        for type, i in Types where isValid
        {
            isValid = function.values[i] == type
        }

        if not isValid
        {
            try refuse(Format.toString("the fault function `%` does not take what the handler gives", function.name))
        }
    }

    if options.exit != NoValue
    {
        if options.entry == NoValue
        {
            fail Errors.BadParameterError{"an exit function needs an entry function"}
        }

        if options.exit >= module.hosts.count
        {
            try refuse(Format.toString("the exit function % does not exist", options.exit))
        }

        let host = ref module.hosts[options.exit]
        if host.params.count != 1 or host.params[0] != .I32
        {
            try refuse(Format.toString("the exit function `%` does not take one `I32`", host.name))
        }
    }

    if options.constantSize > module.data.count or options.constantSize & 15
    {
        try refuse(Format.toString("the % constant bytes are not a multiple of 16 inside the % bytes of data", options.constantSize, module.data.count))
    }

    try checkName(options.loader)
    if options.libraryName.count
    {
        try checkName(options.libraryName)
    }
}

// Returns the system call that each host function is, if any.
private func collectSystemCalls(module: *const IrModule, options: NativeOptions)->Array!{u32} fail
{
    const MaxParameters = 6

    let imports = options.imports
    var result: #returntype
    result.resize(module.hosts.count)
    result.fill(NoValue)
    for ref host, i in module.hosts where i < imports.count
    {
        let number = imports[i].systemCall
        if number == NoValue
        {
            continue
        }

        if options.format == .Pe
        {
            try refuse(Format.toString("the host function `%` is a system call, which Windows programs cannot make", host.name))
        }

        var isValid = host.params.count <= MaxParameters and not IrType.isFloat(host.returnType)
        for type in host.params where IrType.isFloat(type)
        {
            isValid = false
        }

        if not isValid
        {
            try refuse(Format.toString("the host function `%` does not have the signature of a system call", host.name))
        }

        result[i] = number
    }

    return result
}

// Tells whether two names are those of one Windows library. The case has no meaning there, nor the extension.
private func isSameLibrary(first, second: string)->bool
{
    func stem(name: string)->[..] const u8
    {
        const Extension = ".dll"
        let bytes = cast([..] const u8, name)
        return Utf8.endsWith(bytes, Extension, .Latin1NoCase) ? bytes[until name.count - Extension.count] : bytes
    }

    return Latin1.compare(stem(first), stem(second), ignoreCase: true) == 0
}

// Tells whether `library` names one of the archives to link with.
internal func isArchive(archives: [..] const NativeArchive, library: string)->bool
{
    for ref it in archives where it.name == library
    {
        return true
    }

    return false
}

// Names the imports and the exports of the program, and makes the code refer to its imports.
private func collectSymbols(program: *Native.Program, options: NativeOptions) fail
{
    let module = program.module
    var names: HashTable!{string, u32}     // Import of each symbol, or `NoValue` for a definition
    if options.entry != NoValue
    {
        names.add("_start", NoValue)
    }

    for it in options.exports
    {
        if it.function >= module.functions.count
        {
            try refuse(Format.toString("the exported function % does not exist", it.function))
        }

        let symbol = it.symbol orelse module.functions[it.function].name.toString()
        try checkName(symbol)
        if names.contains(symbol)
        {
            try refuse(Format.toString("two functions have the symbol `%`", symbol))
        }

        names.add(symbol, NoValue)
        program.exports.add(Native.Export{symbol, it.function})
    }

    // The imports keep the order of the host functions.
    var isUsed: Array!{bool}
    isUsed.resize(module.hosts.count)
    for ref relocation in program.code.relocations where relocation.kind == .Import
    {
        isUsed[relocation.target] = true
    }

    let origins = options.imports
    var places: Array!{u32}
    places.resize(module.hosts.count)
    for ref host, i in module.hosts where isUsed[i]
    {
        let origin  = i < origins.count ? origins[i] : NativeImport{}
        let symbol  = origin.symbol orelse host.name.toString()
        var library = origin.library orelse ""
        for other in program.libraries where options.format == .Pe and isSameLibrary(library, other)
        {
            library = other
        }

        try checkName(symbol)
        let isLinked = options.output != .Object and isArchive(options.archives, library)
        if isLinked
        {
            // The functions of an archive are not known outside of the program.
            places[i] = NoValue
            for ref it, k in program.imports where it.symbol == symbol and it.library == library
            {
                places[i] = cast(u32, k)
            }

            if places[i] == NoValue
            {
                places[i] = cast(u32, program.imports.count)
                program.imports.add(Native.Import{symbol, library})
            }

            continue
        }

        let known = names.tryFind(symbol)
        if known
        {
            if known.value == NoValue
            {
                try refuse(Format.toString("the symbol `%` is both imported and defined", symbol))
            }

            let found = program.imports[known.value].library
            if found != library and not (options.format == .Pe and isSameLibrary(found, library))
            {
                try refuse(Format.toString("the symbol `%` is imported from two libraries", symbol))
            }

            places[i] = known.value
            continue
        }

        if options.output == .Executable and library.count == 0
        {
            try refuse(Format.toString("the host function `%` has no library", host.name))
        }

        if options.output != .Object and library.count
        {
            try checkName(library)
            if not program.libraries.contains(library)
            {
                program.libraries.add(library)
            }
        }

        places[i] = cast(u32, program.imports.count)
        names.add(symbol, places[i])
        program.imports.add(Native.Import{symbol, library})
    }

    for ref relocation in program.code.relocations where relocation.kind == .Import
    {
        relocation.target = places[relocation.target]
    }
}
