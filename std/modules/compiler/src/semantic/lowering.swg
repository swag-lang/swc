#global public

using Core

// Chooses which mistakes of the program its code detects while it runs.
//
// A detected mistake is a [[Compiler.IrOp.Trap]]. Without its check, an arithmetic overflow wraps
// and a wrong index reaches other memory.
struct SafetyOptions
{
    public overflow: bool = true      // Integer arithmetic, shifts and conversions
    public bounds:   bool = true      // Indices and ranges
    public math:     bool = true      // Integer divisions by zero
    public nullness: bool = true      // `!` and `unwrap` applied to `null`
    public asserts:  bool = true      // `Swag.assert`; `Swag.require` always runs
    public cases:    bool = true      // `!` and `unwrap` applied to a payload that is not the active one
    public borrows:  bool = false     // Writes to a value that a call is using
}

// Configures [[Compiler.lowerSources]].
struct LoweringOptions
{
    public safety:          SafetyOptions                             // Mistakes the code detects. A device detects none
    public otherSafety:     SafetyOptions                             // The same for the code of the imported modules
    public arch:            CodeArch                  = .X86_64       // Machine of the code. A device only has the functions that it starts, and what they need
    public shaders:         [..] const ShaderPlace    = []            // Functions that the device starts, or nothing for all those with a shader stage attribute
    public system:          Swag.TargetOs             = #os           // Value of `#os`
    public hasTests:        bool                      = true          // Check the `#test` functions; they are left out without it
    public needsStart:      bool                                      // Without `#test` nor `#main`, leave out `#init` and `#drop`
    public modules:         [..] const LoweringModule = []            // Modules of the sources, or nothing for sources without a name
    public testFiles:       [..] const String         = []            // Texts of which the path of the tests to keep holds one, or nothing for all
    public testTags:        [..] const String         = []            // Tags of the tests to keep, or of those to leave out after `!`
    public hasNoSandbox:    bool                                      // The arguments of the program do not ask to isolate it
    public isDevmode:       bool                                      // The allocator of the program looks for its mistakes
    public contractsFloats: bool                                      // Round once a product and the sum that uses it, as [[Compiler.contractFloats]] does
    public showsVariables:  bool                                      // Describe the variables of the program in [[Compiler.IrModule.shown]] and [[Compiler.IrFunction.shown]], for a debugger
    public configuration:   string                    = "devmode"     // Value of `#cfg`
    public config:          maybe *const Swag.Build.Config            // What `Swag.compiler` gives at the start, or null for the default one
    public warnings:        Swag.Build.Warnings                       // How the warnings of the sources are reported, before what `config` states
    public cpu:             string                    = "x86_64"      // Value of `#cpu`
    public tags:            [..] const CompilerTag    = []            // What `#hastag` and `#gettag` find, besides what the compiler gives
    public isSetup:         bool                                      // The source is the `module.swg` of a module, which can import others
    public target:          Swag.TargetOs             = #os           // Value of `#os` in a setup, whose own code runs on `system`
    internal isShaderText:  bool                                      // The sources are the text of shaders alone, which use nothing of the runtime
    public skipsValues:     bool                                      // Leave out the analysis of the values, which only finds more mistakes
    public workers:         u32                                       // Largest number of threads, or zero for one per processor
    public isFile:          bool                                      // The program has a process of its own, or shares one that expects it
    public guardsTests:     bool                                      // A file that holds tests only runs them with the argument `swag.test`, and runs `#main` without it
    public isRuntime:       bool                                      // The sources are those of the runtime, which declare all that others find in it
    public tellsAdded:      bool                                      // The caller reports [[Compiler.LoweredProgram.addedError]]; otherwise the first source has this error
    public canStop:         bool                                      // Give up when the task of the caller is cancelled: the result then has an error and no code
    public describesLinks:  bool                                      // Fill [[Compiler.LoweredProgram.functions]] and [[Compiler.LoweredProgram.variables]]
    public isLoaded:        bool                                      // The file is a library that a program can load itself: it shares the context of that program
    internal facts:         maybe *Semantic.SourceFacts               // Receives what the sources of the module do not say by themselves
    public checksClauses:   bool                                      // Report the public functions of the module that do more than their clauses say
    internal proposal:      maybe *Semantic.ClauseProposal            // Receives the clauses that the signatures of the module lack
    public context:         u64                                       // First argument given to the host functions behind `Swag.print`
    public sourceRoot:      string = ""                               // Base directory for relative source names in emitted shader records
}

// Gives one parsed source to [[Compiler.lowerSources]].
struct LoweringSource
{
    public file:   *const SourceFile     // Text
    public syntax: *SyntaxUnit           // Its syntax, without errors; receives the messages
    public isHost: bool                  // Its functions have no body: the host provides them
    public module: u32                   // Its module in [[Compiler.LoweringOptions.modules]], which can be empty

    // Receives the messages instead of the syntax, which several programs then share. The lines of the
    // text must be known, by a call to [[Compiler.SourceFile.locationOf]].
    public messages: maybe *DiagnosticList

    // The setup of the module adds it with `#load`, so it can import and load too.
    public isLoaded: bool

    // It stands for a module that the other sources import: unless it is strict, its code names nothing of theirs.
    public isBelow: bool
}

impl LoweringSource
{
    // Returns the list that receives the messages.
    mtd const diagnostics()->*DiagnosticList => .messages orelse ref .syntax.diagnostics
}

// Describes one module of a program that is made of several.
struct LoweringModule
{
    public space:      string         = ""     // Namespace that holds its declarations, or nothing for a script
    public needs:      [..] const u32 = []     // Modules whose public declarations it can use, those behind them included
    public isImported: bool     // Another module needs it: only what the program uses is checked and written
    public isLibrary:  bool     // Its code is in a library, and its sources are what [[Compiler.writeInterface]] gives
}

// Names what makes a function run without being called by name.
enum EntryKind: u8
{
    Test      // `#test`
    Main      // `#main`
    Run       // `#run`, before the program starts
    Init      // `#init`, when the program starts, then `#premain`
    Drop      // `#drop`, when the program ends
    Stop      // What follows them when the code of the program goes away before the process ends
    Need      // `#init` of a module that another one needs, before any `#run`
    Ready     // Before each test, to forget what one that was stopped has left
}

// Refers to a function that runs without being called by name.
struct LoweredEntry
{
    public kind:     EntryKind            // When it runs
    public function: u32                  // Index in [[Compiler.IrModule.functions]]
    public position: u32                  // Position of its `#test`, as in [[Compiler.IrInst.position]], or zero
    public module:   u32    = NoValue     // For what starts or ends a module, its index in [[Compiler.LoweringOptions.modules]], or the largest value outside of any
    public tag:      string = ""          // Tag of a test, in the text of its source, or nothing
}

// Refers to the function that ends the variables of a module.
struct LinkedEnd
{
    public module:   u32     // Index of the module in [[Compiler.LoweringOptions.modules]]
    public function: u32     // Index in [[Compiler.IrModule.functions]]
}

// Describes a function that another program can call.
struct LinkedFunction
{
    public symbol:   String     // Name for the other programs, which no other function has
    public function: u32        // Index in [[Compiler.IrModule.functions]]
    public source:   u32        // Source that declares it
    public module:   u32        // Module that declares it
    public node:     u32        // Its declaration there
    public isKept:   bool       // The other programs need its code too
}

// Describes a variable that the programs of a process share.
struct LinkedVariable
{
    public key:    u64     // Number that stands for its name in every program
    public offset: u64     // Place in [[Compiler.IrModule.data]]
    public size:   u64     // Number of bytes
    public module: u32     // Module that declares it, or [[Swag.U32.Max]] for the runtime
}

// Holds the code of a program.
struct LoweredProgram
{
    public module:     IrModule                 // Code and data, only usable without errors
    public entries:    Array!{LoweredEntry}     // Functions that run without being called by name
    public errorCount: u32                      // Number of errors added to the sources
    public testGuard:  u32 = NoValue            // Function that tells whether to run the tests, or none to run them always

    // What the setup of a module imports, and where its configuration is in the data once its functions ran, or [[Compiler.NoSetup]].
    public imports:     Array!{LoweredImport}
    public configPlace: u64 = NoSetup

    // Error in what the compiler adds to the program, such as a source of the runtime, with its place there. Empty
    // without one, or without [[Compiler.LoweringOptions.tellsAdded]].
    public addedError: String

    // Functions whose code is not whole because of an error, which nothing can call.
    public broken: Array!{u32}

    public shaders: Array!{SpirvShader}     // Code of the functions that a device starts

    public linked: Array!{String}     // Names that `#foreignlib` gives, for the archives that [[Compiler.IrHostFunction.archive]] names

    // What the other programs of the process can use, with [[Compiler.LoweringOptions.describesLinks]].
    public functions:  Array!{LinkedFunction}
    public variables:  Array!{LinkedVariable}
    public ends:       Array!{LinkedEnd}
    public moduleKeys: Array!{u64}     // Number that stands for each module of [[Compiler.LoweringOptions.modules]] in every program, or zero

    public printed:     String             // What the code that ran at compile time printed
    public printedRuns: String             // The part of it that the `#run` functions of the program printed
    public included:    Array!{String}     // Paths of the files that `#include` read

    // What ran at compile time asked the system for what can change between two builds, such as a file or the environment.
    // Neither the memory, the threads nor the clock count.
    public asksSystem: bool

    // Errors that were not reported because something not supported yet was left out, which can be their only reason.
    public withheldNames, withheldOthers: u32

    // Calls that can omit checks in a standalone executable, either for private destinations or when no code holds a value.
    internal privateWriters: Array!{Semantic.PrivateWriter}
    internal borrowRelays:   Semantic.BorrowRelays     // Values that the callers of a function can already hold
    internal freeWrites:     [3] u32 = [NoValue, NoValue, NoValue]
    internal lentCount:      u32     // First functions of the module, whose code is in the memory of a file
}

impl LoweredProgram
{
    // Forgets which checks can go once all the calls are known, so that they all stay. These proofs name functions by their
    // index: call it when the indexes change before [[finishProgram]].
    internal mtd forgetProofs()
    {
        .privateWriters.clear()
        .borrowRelays = {}
        .freeWrites   = [NoValue, NoValue, NoValue]
    }
}

// Names a function of the sources by its declaration, or by its name.
struct ShaderPlace
{
    public name:      String          // Its name, or nothing for the declaration that the next two give
    public source:    u32             // Index in the sources
    public node:      NodeId          // Its declaration there
    public arguments: Array!{u64}     // Bits of its generic arguments, which are all constants
}

// A value given to the program by its name, for `#hastag` and `#gettag`.
struct CompilerTag
{
    public name: String     // Its name
    public kind: CompilerTagKind     // What its value is
    public text: String     // A text
    public bits: u64        // Any other value; a float has 64 bits
}

enum CompilerTagKind: u8
{
    Bool
    Integer      // An integer, negative when its last bit is set
    Unsigned     // An integer that needs 64 bits without a sign
    Float
    Text
}

// Refers to an `#import` of the setup of a module.
struct LoweredImport
{
    public name:     String     // Name of the module
    public location: String     // Where to find it, or nothing for the same workspace
    public start:    u32        // Range of the import in the source
    public length:   u32
}

// Stands for a setup that does not ask for the configuration of its module.
const NoSetup = Swag.U64.Max

// Names the functions the host provides for what the IR has no operation for.
//
// They appear in [[Compiler.IrModule.hosts]] when the program needs them, named `Swag.PrintText`
// and so on. The rounding ones take and return a 64-bit float. The printing ones take
// [[Compiler.LoweringOptions.context]] first.
enum RuntimeCall: u8
{
    PrintText         // An address, a count, and a byte that proves both ends can be read
    PrintSigned       // A signed 64-bit integer
    PrintUnsigned     // An unsigned 64-bit integer, or a rune
    PrintFloat        // A 64-bit float
    PrintBool         // `true` or `false`
    PrintAddress      // An address
    Context           // No function: its address is [[Compiler.LoweringOptions.context]]
}

// The limits of the numeric types and what the compiler words need, which every program finds in the
// `Swag` namespace.
private const LimitsText = """

    namespace Swag
    {
    var __isInterpreted: u64
    enum TargetOs { Windows, Linux }
    enum TargetArch { X86_64, SpirV }
    enum CompilerCommand { Test, Format, Build }
    #[Swag.EnumFlags]
    enum SafetyWhat: u16
    {
    BoundCheck = 0x0001, Overflow = 0x0002, Math = 0x0004, DynCast = 0x0008, Switch = 0x0010, Bool = 0x0020
    NaN = 0x0040, Unreachable = 0x0080, Null = 0x0100, Memory = 0x0200, Expect = 0x0400, Lifecycle = 0x0800
    Assert = 0x1000, Assume = 0x2000, ValueBorrow = 0x4000, None = 0x0000, All = 0xFFFF
    }
    enum Operator
    {
    Add, Sub, Mul, Div, Mod, BitAnd, BitOr, BitXor, Shl, Shr, Not, Pos, Neg, BitNot, AddAssign, SubAssign
    MulAssign, DivAssign, ModAssign, BitAndAssign, BitOrAssign, BitXorAssign, ShlAssign, ShrAssign
    }
    impl Operator
    {
    mtd symbol()->string
    {
    const Symbols = ["+", "-", "*", "/", "%", "&", "|", "^", "<<", ">>", "not", "+", "-", "~",
    "+=", "-=", "*=", "/=", "%=", "&=", "|=", "^=", "<<=", ">>="]
    return Symbols[cast(u32, me)]
    }
    }
    struct BaseError { message: maybe string }
    struct SystemError
    {
    using base: BaseError
    errorID:    u64
    }
    struct SourceCodeLocation
    {
    fileName, funcName: maybe string
    lineStart, colStart, lineEnd, colEnd: u32
    }
    namespace S8
    {
    const Min = -128_s8
    const Max = 127_s8
    }
    namespace S16
    {
    const Min = -32768_s16
    const Max = 32767_s16
    }
    namespace S32
    {
    const Min = -2147483648_s32
    const Max = 2147483647_s32
    }
    namespace S64
    {
    const Min = -9223372036854775808_s64
    const Max = 9223372036854775807_s64
    }
    namespace U8
    {
    const Min = 0_u8
    const Max = 255_u8
    }
    namespace U16
    {
    const Min = 0_u16
    const Max = 65535_u16
    }
    namespace U32
    {
    const Min = 0_u32
    const Max = 4294967295_u32
    }
    namespace U64
    {
    const Min = 0_u64
    const Max = 18446744073709551615_u64
    }
    namespace F32
    {
    const Min = -3.40282347e+38_f32
    const Max = 3.40282347e+38_f32
    const MinNormal = 1.17549435082228750797e-38_f32
    const NaN = cast #bit (f32, 0x7F800001)
    const Inf = cast #bit (f32, 0x7F800000)
    const NegInf = cast #bit (f32, 0xFF800000)
    const MantBits = 23
    const ExpBits = 8
    const Bias = -127
    }
    namespace F64
    {
    const Min = -1.7976931348623157e+308_f64
    const Max = 1.7976931348623157e+308_f64
    const MinNormal = 2.2250738585072014e-308_f64
    const NaN = cast #bit (f64, 0x7FF8000000000001)
    const Inf = cast #bit (f64, 0x7FF0000000000000)
    const NegInf = cast #bit (f64, 0xFFF0000000000000)
    const MantBits = 52
    const ExpBits = 11
    const Bias = -1023
    }
    }

    """

// `runHook` reads these fields of a description without the declarations of the runtime.
#assert(#offsetof(Swag.TypeInfo.kind) == 44 and Swag.TypeInfoKind.Struct == cast(Swag.TypeInfoKind, 14))
#assert(#offsetof(Swag.TypeInfoStruct.opDrop) == 72 and #offsetof(Swag.TypeInfoStruct.opPostCopy) == 80)

// What stands behind the errors in flight, and what the code of a program calls whatever it does.
const FailureText = """

    namespace Swag
    {
    struct Error
    {
    kind: u64
    origin: u64
    #[Swag.Align(16)]
    content: [496] u8
    texts: u64
    text: [760] u8
    }
    impl Error
    {
    mtd const isEmpty()->bool => .kind == 0
    mtd const value()->maybe any
    {
    if .kind == 0 { return null }
    if .kind == 1 { return sharedOf(me).value() }
    settleError(cast(*Error, cast(u64, me)))
    let words = [cast(*const void, ref .content[0]), cast(*const void, .kind)]
    return deref cast(*const maybe any, ref words)
    }
    mtd opDrop() { dropError(me) }
    mtd opPostCopy()
    {
    if .kind == 1
    {
    discard Swag.atomicAdd(cast(*u64, .origin), 1)
    return
    }
    settleError(me)
    if .kind != 0 { runHook(.kind, 1, ref .content[0]) }
    }
    mtd reset() { dropError(me) }
    mtd capture(error: maybe any)
    {
    var made: [160] u64
    let other = cast(*Error, ref made)
    other.kind = 0
    if error != null
    {
    keepError(other, error)
    shareError(other)
    }
    replaceError(me, other)
    }
    mtd const raise() fail { if .kind != 0 { fail unwrap .value() } }
    }
    func lengthOf(text: maybe [*] const u8)->u64
    {
    var count = 0_u64
    if text != null { while text[count] != 0 { count += 1 } }
    return count
    }
    func equalTexts(left, right: maybe string)->bool => (left orelse "") == (right orelse "")
    #[Swag.Inline]
    func multiplyWide(left, right, first, second: u64, high: *u64)->u64
    {
    var top: u64
    let low = Swag.mulWide(left, right, ref top)
    let sum = low + #wrap first
    top += sum < first ? 1 : 0
    let total = sum + #wrap second
    top += total < second ? 1 : 0
    deref high = top
    return total
    }
    // Returns how much of a text goes into `room` bytes without a part of a character at its end. A text that is not UTF-8 is cut
    // at the byte.
    func keptLength(text: [*] const u8, count, room: u64)->u64
    {
    if count <= room { return count }
    var start = room
    for _ in 3
    {
    if start == 0 or (text[start] & 0xC0) != 0x80 { break }
    start -= 1
    }
    return text[start] >= 0xC0 ? start : room
    }
    func keepError(target: *Error, error: any)
    {
    let words  = cast([*] const u64, ref error)
    let source = cast([*] const u8, words[0])
    let size   = cast([*] const u32, words[1])[8]
    Swag.assert(size <= 496)
    for i in size { target.content[i] = source[i] }
    target.kind = words[1]
    target.origin = cast(u64, target)
    target.texts = textsOf(words[1])
    let fields = cast([*] u64, ref target.content[0])
    var used = 0_u64
    for i in 62
    {
    if (target.texts >> cast(u32, i)) & 1 == 0 or fields[i] == 0 { continue }
    let text  = cast([*] const u8, fields[i])
    let count = keptLength(text, fields[i + 1], 760 - used)
    for j in count { target.text[used + j] = text[j] }

    // An empty text shows no place either, neither where it was made nor here.
    fields[i]     = count != 0 ? cast(u64, ref target.text[used]) : cast(u64, "".buffer)
    fields[i + 1] = count
    used += count
    }
    runHook(words[1], 1, ref target.content[0])
    }
    // An error that a program captures is in a block that its copies share: `kind` is then one, and `origin` the
    // address of the block. It starts with the number of owners and the allocator, before the error.
    func sharedOf(target: *const Error)->*Error => cast(*Error, target.origin + 32)
    func shareError(target: *Error)
    {
    let allocator = Swag.getContext().defaultAllocator
    if allocator == null
    {
        return
    }
    settleError(target)
    var request: AllocatorRequest
    request.size      = 32 + #sizeof(Error)
    request.alignment = 16
    allocator.alloc(ref request)
    let block  = cast([*] u64, unwrap request.address)
    let source = cast([*] const u64, target)
    block[0] = 1
    deref cast(*IAllocator, ref block[1]) = allocator
    for i in 160 { block[i + 4] = source[i] }
    settleError(cast(*Error, ref block[4]))
    target.kind   = 1
    target.origin = cast(u64, block)
    }
    func releaseShared(place: u64)
    {
    if Swag.atomicAdd(cast(*u64, place), Swag.U64.Max) != 1
    {
        return
    }
    dropError(cast(*Error, place + 32))
    let allocator = deref cast(*const IAllocator, place + 8)
    var request: AllocatorRequest
    request.address   = cast(*void, place)
    request.size      = 32 + #sizeof(Error)
    request.alignment = 16
    allocator.free(ref request)
    }
    func textsOf(kind: u64)->u64 => kind & 0
    func runHook(kind, which: u64, address: *void)
    {
    const InfoKind = 44
    const InfoHooks = 9
    const StructKind = 14
    if cast([*] const u8, kind)[InfoKind] != StructKind
    {
        return
    }
    let hook = ref cast([*] const u64, kind)[InfoHooks + which]
    if deref hook != 0 { (deref cast(*const func(*void), hook))(address) }
    }
    func dropError(target: *Error)
    {
    let kind = target.kind
    if kind == 0
    {
        return
    }
    if kind == 1
    {
    target.kind = 0
    releaseShared(target.origin)
    return
    }
    settleError(target)
    target.kind = 0
    runHook(kind, 0, ref target.content[0])
    }
    func replaceError(target, other: *Error)
    {
    let left  = cast([*] u64, target)
    let right = cast([*] u64, other)
    for i in 160
    {
    let word = left[i]
    left[i]  = right[i]
    right[i] = word
    }
    dropError(other)
    }
    func settleError(target: *Error)
    {
    let address = cast(u64, target)
    if target.kind == 1
    {
        return
    }
    if target.origin == 0 or target.origin == address
    {
        return
    }
    let fields = cast([*] u64, ref target.content[0])
    for i in 62
    {
    if (target.texts >> cast(u32, i)) & 1 != 0 and fields[i + 1] != 0
    {
    fields[i] = fields[i] + #wrap (address - #wrap target.origin)
    }
    }
    target.origin = address
    }
    func reportError(target: *Error)
    {
    let error = target.value()
    if error == null
    {
        return
    }
    if error is BaseError as base
    {
    let message = base.message
    if message != null { Swag.print("error: ", message, "\\n")
        return
    }
    }
    if error is string as text { Swag.print("error: ", deref text, "\\n")
        return
    }
    Swag.print("error: nothing handles an error of the program\\n")
    }
    func keepCastError(target: *Error)
    {
    catch { fail BaseError{"source value cannot be converted to the requested type"} } into deref target
    }
    }

    """

// Returns whether something starts a program: a `#test` or its `#main`.
private func hasStart(entries: [..] const LoweredEntry)->bool
{
    for entry in entries where entry.kind == .Test or entry.kind == .Main
    {
        return true
    }

    return false
}

// Checks parsed sources together and writes their code.
//
// The messages are added to the syntax units, which must have no error yet. Nothing is kept: every
// result is returned. The addresses of the host functions are left empty in the module, for the
// caller to set by name.
//
// It needs a thread with 8 MiB of stack, as the first thread of a program has. With less, a source that nests a lot can
// use it all.
//
// The machine parameters of a function follow those of the source, except that:
// - a string or a slice is an address, then a count;
// - a struct or an array is the address of a value the function does not change;
// - a result of one of these types is written at an address given before every argument;
// - a function that can fail then takes the address of a `Swag.Error`, whose first word is zero, and
//   writes its error there.
//
// The position of an instruction counts the bytes from the start of the first source, each source
// being followed by one more byte. With a single source, it is an offset in its text.
func lowerSources(sources: [..] const LoweringSource, options: LoweringOptions = {})->LoweredProgram
{
    var lowering = Lowering{parts: ref Semantic.WholeParts}
    lowering.start(sources, options)
    return lowering.finish()
}

// Checks the sources of shaders as [[Compiler.lowerSources]] does, for options that leave out the analysis of the values.
//
// With [[Semantic.DeviceParts]], the program of the caller does not hold the code that only a processor needs.
internal func lowerDevice(sources: [..] const LoweringSource, options: LoweringOptions, parts: maybe *const Semantic.ProgramParts)->LoweredProgram
{
    Swag.assert(options.skipsValues and options.arch == .SpirV)
    var lowering = Lowering{parts: parts}
    lowering.start(sources, options)
    return lowering.finish()
}

// Checks sources together in two steps, so that the program can start after the first one.
#[Swag.NoCopy]
internal struct Lowering
{
    program: Semantic.Program
    parts:   maybe *const Semantic.ProgramParts     // [[Semantic.WholeParts]], unless the sources are those of shaders

    private
    {
        limits:  SourceFile     // What the compiler declares
        syntax:  SyntaxUnit
        sources: [..] const LoweringSource = []
        options: LoweringOptions
        end:     u32     // Position after the sources of the imported modules
    }
}

// Tells how a program without all of its functions finds the others when they come.
//
// The data of the program has one address for each of them, which is null until then.
internal struct ProgramSplit
{
    slots:    Array!{u32}      // Slot of each function plus one, or zero for one that never changes
    isAbsent: Array!{bool}     // Its code is not there; the other ones with a slot only change
    count:    u32              // Number of slots
    slotData: u64              // Offset of their addresses in the data
    calls:    u64              // Offset of a byte for each function, which it can set when it runs
    keys:     Array!{u64}      // [[Semantic.functionKey]] of each function
}

internal impl Lowering
{
    // Checks everything, and writes the functions that are not in `later`. The arguments must stay alive.
    mtd start(sources: [..] const LoweringSource, options: LoweringOptions, later: maybe *const HashSet!{u64} = null)
        where .program.facts keeps options
        where .program.proposal keeps options
        where .sources keeps sources
        where ends .program.ends
        where ends .program.placed
        where ends .program.units
    {
        .startImports(sources, options, later)
        .startOwn(sources, options)
    }

    // Checks the imported modules alone: what the program always needs of them, then what is in `use`.
    //
    // Of the sources of the program itself, only the names that change the code of the imported modules matter.
    mtd startImports(sources: [..] const LoweringSource, options: LoweringOptions, later: maybe *const HashSet!{u64} = null, use: maybe *const Semantic.ImportUse = null)
    {
        .sources = sources
        .options = options
        var own = options.isRuntime ? Semantic.glueText() : String.from(LimitsText)
        if not options.isRuntime
        {
            own.append(FailureText)
        }

        .limits = SourceFile.fromText("swag", own.toString())
        .syntax.parse(ref .limits, {allowReserved: true})

        let program = ref .program
        program.clear()
        program.parts       = .parts
        program.later.keys  = later
        program.checks      = Semantic.checksOf(options.safety)
        program.otherChecks = Semantic.checksOf(options.otherSafety)
        program.context     = options.context
        program.system      = options.system
        program.machine     = targetFor(options.arch)
        program.module.arch = options.arch
        program.workers     = options.workers
        if program.machine.isDevice
        {
            // A device cannot tell a mistake: a test would only give the driver a path that is never taken.
            const NoTests = SafetyOptions{overflow: false, bounds: false, math: false, nullness: false, asserts: false, cases: false}
            program.checks      = Semantic.checksOf(NoTests)
            program.otherChecks = program.checks
        }

        program.hasTests     = options.hasTests
        program.isShaderText = options.isShaderText
        program.sourceRoot   = options.sourceRoot
        program.testFiles.add(options.testFiles)
        program.testTags.add(options.testTags)
        program.isFile          = options.isFile
        program.canStop         = options.canStop
        program.guardsTests     = options.isFile and options.guardsTests and not options.isRuntime
        program.isSetup         = options.isSetup
        program.config          = cast(u64, options.config)
        program.target          = options.target
        program.tags            = tagsOf(options)
        program.hasRuntime      = options.isRuntime
        program.contractsFloats = options.contractsFloats
        program.showsVariables  = options.showsVariables
        program.describesLinks  = options.describesLinks
        program.isLoaded        = options.isLoaded and options.isFile
        program.facts           = options.facts
        program.proposal        = options.proposal
        program.checksClauses   = options.checksClauses
        program.configuration   = options.configuration
        program.cpu             = options.cpu
        program.warnings        = 0
        Semantic.setWarnings(ref program.warnings, ref options.warnings)
        if let config = options.config
        {
            Semantic.setWarnings(ref program.warnings, ref config.warnings)
        }

        // The limits come first, so that declaring them again is an error in the source that does it.
        var base = 0_u32
        program.units.reserve(sources.count + 1 + Semantic.LibrarySources)
        program.units.add({ref .limits, ref .syntax, 0, true, true, true})

        // The imported modules are checked first, without the others.
        let first = importedCount(sources, options.modules)
        for ref source in sources[0 until first]
        {
            .addSource(source, ref base)
        }

        program.units[0].base = LibraryBase
        if options.workers != 1 and options.modules.count > 1 and use == null
        {
            // The modules that others need are large enough to use the whole runtime.
            program.library.runtime.start(program)
        }

        Semantic.addModules(program, options.modules)
        if first != 0
        {
            // Some names of the program change the code of the modules that it imports.
            for ref source in sources[first until sources.count]
            {
                Semantic.scanText(program, source.file.text(), isLazy: false)
            }

            Semantic.lowerImports(program)
            if use != null
            {
                use.ask(program)
            }
        }

        .end = base
    }

    // Checks the sources of the program itself, after [[startImports]] with the same arguments. Those of the imported
    // modules can be at another place since then.
    mtd startOwn(sources: [..] const LoweringSource, options: LoweringOptions)
        where .program.facts keeps options
        where .program.modules keeps options
        where .program.proposal keeps options
        where .program.units keeps sources
        where .sources keeps sources
        where ends .program.ends
        where ends .program.placed
        where ends .program.units
    {
        let program = ref .program
        let first   = importedCount(sources, options.modules)
        var base    = .end

        // Nothing holds the address of a source between both parts, and nothing moves them after this.
        program.units.reserve(program.units.count + sources.count - first + Semantic.LibrarySources)
        .sources              = sources
        .options              = options
        program.context       = options.context
        program.config        = cast(u64, options.config)
        program.facts         = options.facts
        program.proposal      = options.proposal
        program.checksClauses = options.checksClauses
        program.workers       = options.workers

        // These are views of what the program that lowered the imports was asked, which may be gone.
        program.sourceRoot = options.sourceRoot
        program.testFiles.clear()
        program.testFiles.add(options.testFiles)
        program.testTags.clear()
        program.testTags.add(options.testTags)
        for i in first
        {
            program.units[i + 1].messages = sources[i].messages
        }

        for ref module, i in options.modules
        {
            program.modules[i].needs = module.needs
        }

        let start = first == 0 ? 0_u32 : cast(u32, program.units.count)
        for ref source in sources[first until sources.count]
        {
            .addSource(source, ref base)
            let unit = ref program.units[program.units.count - 1]
            if unit.module != Semantic.NoModule
            {
                unit.place = program.modules[unit.module].space
            }
        }

        Semantic.lowerProgram(program, start)
        if program.machine.isDevice
        {
            Semantic.lowerShaders(program, options.shaders)
        }

        Semantic.lowerEnds(program, .isSplit())
        Semantic.compileShaders(program, sources, options)
    }

    private mtd addSource(source: *const LoweringSource, base: *u32)
    {
        let options   = ref .options
        let hasModule = source.module < options.modules.count
        let isLazy    = hasModule and options.modules[source.module].isImported or .program.machine.isDevice
        .program.placed.add(cast(u32, .program.units.count))
        .program.units.add({source.file, source.syntax, deref base, source.isHost, options.isRuntime, isLazy, hasModule ? source.module : Semantic.NoModule, messages: source.messages, isLoaded: source.isLoaded, isBelow: source.isBelow})
        deref base += cast(u32, source.file.count()) + 1
    }

    // Writes what [[start]] left, and returns the whole program. `keys` receives [[Semantic.functionKey]] for each
    // function.
    mtd finish(keys: maybe *Array!{u64} = null)->LoweredProgram
    {
        if .isSplit()
        {
            Semantic.lowerLater(ref .program)
            Semantic.lowerEnds(ref .program)
            Semantic.compileShaders(ref .program, .sources, .options)
        }

        Semantic.checkAssertionEffects(ref .program)

        var writers: Array!{Semantic.PrivateWriter}
        var relays:  Semantic.BorrowRelays
        Semantic.settleBorrows(ref .program, ref writers, ref relays)
        var result = .conclude()
        result.privateWriters = #move writers
        result.borrowRelays   = #move relays
        if keys != null
        {
            deref keys = .keys()
        }

        Semantic.describeShown(ref .program)
        Semantic.noteFieldTypes(ref .program)
        if .options.describesLinks and result.errorCount == 0
        {
            Semantic.describeLinks(ref .program, ref result)
        }

        Semantic.settleEnds(ref .program, ref result, .isSplit())
        if result.errorCount == 0 and .program.isFile
        {
            result.freeWrites = Semantic.freeWrites(ref .program)
        }

        result.included    = #move .program.included
        result.asksSystem  = .program.asksSystem
        result.linked      = #move .program.linked
        result.printed     = #move .program.printed
        result.printedRuns = #move .program.printedRuns
        result.shaders     = #move .program.shaderCode
        result.module      = #move .program.module
        if .program.machine.isDevice
        {
            Semantic.keepShaders(ref result.module)
        }

        return result
    }

    // Copies the program as it is after [[start]]. What [[finish]] adds to it has no effect on the indexes of its
    // functions and on the places of its data.
    mtd split(split: *ProgramSplit)->LoweredProgram
    {
        let program = ref .program
        Semantic.checkAssertionEffects(program)
        Semantic.settleBorrows(program)
        var result = .conclude(.isSplit())
        let count  = program.module.functions.count
        split.slots.resize(count)
        split.isAbsent.resize(count)
        split.keys.resize(count)
        split.keys = .keys()
        for index in program.later.items where program.function(index).bodyState == .Waiting
        {
            let target = program.function(index).target
            if split.slots[target] == 0
            {
                split.count            += 1
                split.slots[target]    = split.count
                split.isAbsent[target] = true
            }
        }

        // The strict checkers ask for the end of types that the program does not end, whose code comes with the second part.
        var unwritten: Array!{u32}
        for ref info in program.functions where info.bodyState == .Waiting and
                                                info.target < count and
                                                info.kind != .Host and
                                                info.kind != .Foreign and
                                                program.module.functions[info.target].blocks.isEmpty()
        {
            unwritten.add(info.target)
            if .isSplit() and split.slots[info.target] == 0
            {
                split.count += 1
                split.slots[info.target]    = split.count
                split.isAbsent[info.target] = true
            }
        }

        // What ends the variables is not whole before all the functions that can use some.
        for ref end in program.ends where end.waiting != 0
        {
            let target = program.function(end.function).target
            split.count            += 1
            split.slots[target]    = split.count
            split.isAbsent[target] = true
        }

        // These depend on all the functions of the program.
        for ref info, i in program.functions where split.count != 0 and
                                                   info.target != NoValue and
                                                   Semantic.looksForTypes(program, cast(u32, i))
        {
            split.count += 1
            split.slots[info.target] = split.count
            program.module.functions[info.target].isKept = true
        }

        if not .isSplit()
        {
            Semantic.settleEnds(program, ref result, false)
        }

        split.slotData = program.addData(cast(u64, split.count) * 8, 8, isVariable: true)
        split.calls    = program.addData(count, 1, isVariable: true)
        result.module  = program.module
        for target in unwritten
        {
            let function = ref result.module.functions[target]
            function.isKept = .isSplit()
            function.code.clear()
            function.code.add(IrInst{op: .Trap, dst: NoValue, a: NoValue, b: NoValue, imm: Semantic.trapNumber(.Unreachable)})
            function.blocks.add(IrBlock{first: 0, count: 1})
        }

        result.included   = program.included
        result.asksSystem = program.asksSystem
        result.linked     = program.linked
        result.printed    = #move program.printed
        return result
    }

    // Returns whether [[start]] left functions for later.
    mtd const isSplit()->bool => not .program.later.items.isEmpty()

    // Returns the number of functions of the program.
    mtd const count()->u64 => .program.owners.count

    // The arguments of a generic function can be in the data of the module, which must still be there.
    private mtd keys()->Array!{u64}
    {
        var result: #returntype
        result.reserve(.program.owners.count)
        for owner in .program.owners
        {
            result.add(Semantic.functionKey(ref .program, owner))
        }

        return result
    }

    // Looks for the last mistakes and lists what the program runs, in a result without its code.
    private mtd conclude(isSplit = false)->LoweredProgram
    {
        let program = ref .program
        let sources = .sources
        let options = ref .options
        var result: LoweredProgram
        if options.canStop and Swag.isCancelled()
        {
            result.errorCount = 1
            return result
        }

        if not options.skipsValues
        {
            let report = unwrap program.parts!.report
            report(program, options.workers)
        }

        if program.library.contextUnit != 0
        {
            Semantic.linkTraps(program, sources)
        }

        // What the compiler declares is not seen by the caller, but must not fail in silence.
        for ref unit in program.units where unit.isOwn and
                                            unit.diagnostics().hasErrors() and
                                            sources.count != 0 and
                                            not options.isRuntime
        {
            let what  = ref unit.diagnostics().items[0]
            let place = (cast #unconst (*SourceFile, unit.source)).locationOf(what.start)
            let text  = Format.toString("%:%:%: %", unit.source.path, place.line, place.column, what.message)
            if options.tellsAdded and result.addedError.isEmpty()
            {
                result.addedError = text
            }
            else if not options.tellsAdded
            {
                program.reportAt(1, .SemaErrNotSupported, 0, 1, {"what", text})
            }
        }

        if program.library.contextUnit != 0 and not program.machine.isDevice
        {
            result.entries.add(LoweredEntry{.Need, Semantic.runtimeEntry(program, Semantic.startName(program))})
            if program.hasTests and not program.isFile
            {
                result.entries.add(LoweredEntry{.Ready, Semantic.runtimeEntry(program, "__readyForTest")})
            }
        }

        // The conditions around a function change when it is met, and not when it runs.
        let starts  = Semantic.startOrder(program, .Init)
        var started = 0_u64
        for ref info, i in program.functions
        {
            switch info.kind
            {
            case .Test where not Semantic.isSelected(program, info):

                // Its code is checked all the same.
                break

            case .Test:
                result.entries.add(LoweredEntry{.Test, Semantic.entryOfTest(program, cast(u32, i)), Semantic.positionOf(program, info.unit, info.node), tag: Semantic.tagOfTest(program, info.attributes.uses)})

            case .Main:
                result.entries.add(LoweredEntry{.Main, info.target})

            case .Run where (program.isFile or program.units[info.unit].isLazy) and not program.hasRuntime:

                // It ran when the program was compiled.
                break

            case .Run:
                result.entries.add(LoweredEntry{.Run, info.target})

            case .Init:
                let first = program.functions[starts[started]]
                started += 1
                result.entries.add(LoweredEntry{program.units[first.unit].isLazy ? .Need : .Init, first.target, module: program.units[first.unit].module})

            case .Normal, .Host, .Foreign, .Device, .PreMain, .Drop, .Equal, .Preset, .View,
                 .Hook, .End, .Judged, .Compute, .Prototype, .Attribute, .Fields, .Entry, .Group:
                break
            }
        }

        // Those of every module come after all their `#init`, and before the rest. A `#run` finds the modules that the
        // program imports as they are once started: here it runs before the `#init` of the program.
        var hasRun = false
        for ref entry in result.entries
        {
            hasRun = hasRun or entry.kind == .Run
        }

        for i in Semantic.startOrder(program, .PreMain)
        {
            let info = ref program.functions[i]
            result.entries.add(LoweredEntry{hasRun and program.units[info.unit].isLazy ? .Need : .Init, info.target, module: program.units[info.unit].module})
        }

        // What starts first ends last.
        Semantic.listEnds(program, ref result, isSplit)

        if options.needsStart and not hasStart(result.entries.toSlice())
        {
            // Nothing starts or ends in a module without test: only what runs at compile time does.
            let entries = #move result.entries
            for entry in entries where entry.kind == .Run or entry.kind == .Need
            {
                result.entries.add(entry)
            }
        }

        if program.library.contextUnit != 0 and not program.machine.isDevice
        {
            result.entries.add(LoweredEntry{.Stop, Semantic.runtimeEntry(program, Semantic.stopName(program))})
        }

        for ref item in program.imports
        {
            result.imports.add(LoweredImport{String.from(item.name.toString()), String.from(item.location.toString()), item.start, item.length})
        }

        result.configPlace = Semantic.setupPlace(program)
        result.testGuard   = program.testGuard
        result.errorCount  = result.addedError.isEmpty() ? 0 : 1
        for ref source in sources
        {
            result.errorCount += source.diagnostics().errorCount
        }

        if result.errorCount
        {
            result.broken = Semantic.brokenFunctions(program)
        }

        for _, id in program.withheld
        {
            if id == .SemaErrUnknownSymbol
            {
                result.withheldNames += 1
            }
            else
            {
                result.withheldOthers += 1
            }
        }

        return result
    }
}

// Returns the number of sources of imported modules at the start, or zero when others follow the first source of the program.
private func importedCount(sources: [..] const LoweringSource, modules: [..] const LoweringModule)->u64
{
    var count = 0_u64
    for ref source, i in sources where source.module < modules.count and modules[source.module].isImported
    {
        if i != count
        {
            return 0
        }

        count += 1
    }

    return count
}

// Returns the tags of a program: those of the compiler, then those that were asked for.
private func tagsOf(options: LoweringOptions)->Array!{CompilerTag}
{
    var result: #returntype
    result.add(CompilerTag{name: "Swag.Endian", kind: .Text, text: "little"})
    if options.hasTests
    {
        result.add(CompilerTag{name: "swag.test", kind: .Bool, bits: 1})
    }

    // The allocator of the program looks for its mistakes, unless the tags say otherwise.
    for name in ["Swag.AllocatorSafety", "Swag.AllocatorDiagnostics"]
    {
        var isKept = options.isDevmode
        for ref tag in options.tags where tag.name == name
        {
            isKept = tag.bits != 0
        }

        if isKept
        {
            result.add(CompilerTag{name: name, kind: .Bool, bits: 1})
        }
    }

    if options.hasNoSandbox
    {
        result.add(CompilerTag{name: "Swag.NoSandboxArgument", kind: .Bool, bits: 1})
    }

    for ref tag in options.tags where tag.name != "Swag.AllocatorSafety" and tag.name != "Swag.AllocatorDiagnostics"
    {
        result.add(tag)
    }

    return result
}
