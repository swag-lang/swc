#global public

using Core

// Selects what [[Compiler.buildNative]] produces.
enum NativeOutput: u8
{
    Object         // A relocatable object, for a linker
    Executable     // A program that the system can run
}

// Selects the format of the file, and with it the system and the calling convention.
enum NativeFormat: u8
{
    Elf     // Linux on x86-64
}

// Tells where a host function comes from.
struct NativeImport
{
    public symbol:  maybe string     // Name in the library, or null for [[Compiler.IrHostFunction.name]]
    public library: maybe string     // Shared library to load, such as `libc.so.6`; an object ignores it
}

// Gives a function of the module a name that other files can refer to.
struct NativeExport
{
    public function: u32     // Index in [[Compiler.IrModule.functions]]
    public symbol:   maybe string     // Name for the linker, or null for [[Compiler.IrFunction.name]]
}

// Selects how [[Compiler.buildNative]] turns a module into a file.
struct NativeOptions
{
    public output: NativeOutput     // Kind of file
    public format: NativeFormat     // Format of the file

    // Function that the process runs, or [[Compiler.NoValue]] for an object that another file starts.
    //
    // It returns nothing or an integer, whose low bits are the exit code. It takes no parameter, or an
    // `I32`, the number of arguments of the process, or this number then an `I64`, the address of the
    // argument addresses. An object with an entry defines `_start`.
    public entry: u32 = NoValue

    // Host function that ends the process, or [[Compiler.NoValue]] to ask the system directly.
    //
    // It receives the exit code as an `I32` and must not return. Name the `exit` of the C library here
    // when the program writes through its streams: nothing else flushes them.
    public exit: u32 = NoValue

    // Function that runs when a trap stops the program, or [[Compiler.NoValue]] for none.
    //
    // It receives three `I32`: the [[Compiler.IrTrap]], the [[Compiler.IrInst.position]] and the index
    // of the function that stopped. If it returns, or without it, the program runs an invalid
    // instruction, which Linux reports as the signal `SIGILL`.
    public trap: u32 = NoValue

    public imports: [..] const NativeImport = []     // Origin of each host function, in the order of [[Compiler.IrModule.hosts]]
    public exports: [..] const NativeExport = []     // Functions that other files can refer to; the others stay private

    // Bytes at the start of the module data that the program never writes, a multiple of 16.
    //
    // An executable protects them. An object does so only when they are the whole data: a linker could
    // move the rest away from them, and the data is one block.
    public constantSize: u64

    public loader:     string = "/lib64/ld-linux-x86-64.so.2"     // Program that loads the libraries of an executable
    public hasSymbols: bool   = true     // Name the private functions too, for debuggers; without it, an executable has no symbol table
}

// Compiles `module` to the bytes of an object or of an executable, without any other tool.
//
// The same module and options always give the same bytes. The module must pass
// [[Compiler.verifyModule]]: nothing checks it here.
//
// - The code follows the C convention of the system. It has no state besides the module data, and no
//   unwind information.
// - Only the host functions that the program uses are imported. Their
//   [[Compiler.IrHostFunction.address]] is ignored, and they cannot take a variable number of floats.
// - No page of an executable can be both written and executed. The addresses of the imports are
//   protected once the loader has written them.
// - Nothing limits the stack. A program that exhausts it receives `SIGSEGV` from the system.
//
// It fails when an option refers to a function that does not exist or has another signature, when two
// symbols have the same name, when an executable has no entry or imports a function from no library,
// or when the program does not fit in two gigabytes.
//
// ```swag
// let options = NativeOptions{output: .Executable, entry: 0}
// let bytes   = try buildNative(ref module, options)
// discard try File.writeAllBytes("program", bytes.toSlice())
// ```
func buildNative(module: *const IrModule, options: NativeOptions)->Array!{u8} fail
{
    try checkOptions(module, options)

    let start   = X64.ProcessStart{options.entry, options.exit}
    var program = Native.Program{module: module, loader: options.loader}
    program.code         = try X64.generateNative(module, X64.abiOf(.SystemV), options.trap, options.entry == NoValue ? null : ref start)
    program.constantSize = options.constantSize
    program.hasSymbols   = options.hasSymbols
    try collectSymbols(ref program, options)
    if options.output == .Object
    {
        return Elf.writeObject(ref program)
    }

    return try Elf.writeExecutable(ref program)
}

private func refuse(message: String) fail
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
        if count > 2 or
           (count > 0 and function.values[0] != .I32) or
           (count > 1 and function.values[1] != .I64) or
           X64.isFloat(function.returnType)
        {
            try refuse(Format.toString("the entry function `%` does not have the signature of an entry", function.name))
        }
    }
    else if options.output == .Executable
    {
        fail Errors.BadParameterError{"an executable needs an entry function"}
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
        let library = origin.library orelse ""
        try checkName(symbol)
        let known = names.tryFind(symbol)
        if known
        {
            if known.value == NoValue
            {
                try refuse(Format.toString("the symbol `%` is both imported and defined", symbol))
            }

            if program.imports[known.value].library != library
            {
                try refuse(Format.toString("the symbol `%` is imported from two libraries", symbol))
            }

            places[i] = known.value
            continue
        }

        if options.output == .Executable
        {
            if library.count == 0
            {
                try refuse(Format.toString("the host function `%` has no library", host.name))
            }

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
