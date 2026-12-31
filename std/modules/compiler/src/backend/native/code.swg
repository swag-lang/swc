#global #[Swag.StrictSafety]
#global internal
#global namespace Native

using Core

// Names what a displacement in the code is relative to, when only the writer of the file knows it.
enum RelocationKind: u8
{
    Constants          // A byte of the constants
    Data               // A byte of the module data
    FixedData          // The same, as the address itself and not a distance: only in a program that has a fixed address
    FixedCode          // Byte `addend` of the code, as an address too
    Import             // The slot that holds the address of import `target`
    Linked             // Byte `target` of the data of the linked objects
    Image              // The first byte of the file
    Loaded             // The first of the relocations of a file that can move
    Protected          // The first page to protect once these are applied
    ProtectedLimit     // The page that follows the last one to protect
}

// Asks for a 32-bit displacement to be written: the distance from the field itself to a place, plus
// `addend`.
struct Relocation
{
    offset: u32     // Place of the field in the code
    target: u32     // Import the field refers to
    addend: s64     // For the constants and the data, it holds the offset in them
    kind:   RelocationKind
}

// Tells where a function is in the code.
struct Range
{
    start: u32
    size:  u32
}

// Tells where the caller of a function left its state, from a place of the code on.
//
// `offset` bytes above register `base` is the top of the frame. The return address is just below it.
struct FrameRow
{
    at:     u32
    offset: s32
    base:   X64.Reg
    saved:  X64.Reg     // Register pushed just before this place, at the bottom of the frame, or `NoReg`; a vector register was copied `offset` bytes above `base` instead
}

// Tells which byte of the sources the code comes from, from a place of the code on.
struct LineRow
{
    at:          u32
    position:    u32      // [[Compiler.IrInst.position]], or `NoValue` for code without a source
    isBodyStart: bool     // The function has saved the state of its caller
}

// Describes the code of a module to a debugger. The rows are in the order of the code.
//
// A function starts just after its call: its frame then holds the return address only.
struct CodeMap
{
    frames: Array!{FrameRow}
    lines:  Array!{LineRow}
    isOpen: bool     // The last line belongs to the function being written

    // For each function with shown variables, the size of its frame, then the place of each variable from the top of it.
    // The frame ends at the stack pointer, wherever the variables can be read.
    shownPlaces: Array!{s32}
}

impl CodeMap
{
    mtd clear()
        where ends .shownPlaces
        where ends .lines
        where ends .frames
    {
        .frames.clear()
        .lines.clear()
        .shownPlaces.clear()
        .isOpen = false
    }

    // Forgets the rows of the function being written.
    mtd truncate(frameCount, lineCount: u64)
        where ends .lines
        where ends .frames
    {
        .frames.truncate(frameCount)
        .lines.truncate(lineCount)
        .isOpen = false
    }

    mtd addFrame(row: FrameRow)
        where ends .frames
    {
        .frames.add(row)
    }

    // Forgets the rows at `end`, the end of a function: the next one can start there.
    mtd endFunction(end: u32)
        where ends .lines
        where ends .frames
    {
        while .frames.count and .frames.back().at == end
        {
            discard .frames.popBack()
        }

        while .lines.count and .lines.back().at == end
        {
            discard .lines.popBack()
        }

        .isOpen = false
    }

    // Adds a row, which replaces the last one when nothing was written since.
    mtd addLine(row: LineRow)
        where ends .lines
    {
        if .isOpen
        {
            let last = ref .lines[.lines.count - 1]
            if last.position == row.position and not row.isBodyStart
            {
                return
            }

            if last.at == row.at and not last.isBodyStart
            {
                deref last = row
                return
            }
        }

        .lines.add(row)
        .isOpen = true
    }
}

// Describes a function that only asks the system for a service.
struct SystemCall
{
    host:  u32     // Index in the host functions of the module
    range: Range
}

// Holds the code of a module before it has an address, for any file format.
//
// Everything that depends only on the distance between two functions is already written.
struct Code
{
    text:        Array!{u8}      // Instructions, 16-byte aligned
    constants:   Array!{u64}     // What the instructions read, 16-byte aligned and never written
    functions:   Array!{Range}
    trap:        Range     // Calls the trap function, empty when there is none
    routines:    Range     // Compare, copy and clear bytes for the functions; they use no stack
    map:         CodeMap
    start:       Range     // Entry of the process, empty when there is none
    systemCalls: Array!{SystemCall}     // Only the ones that the code uses
    relocations: Array!{Relocation}
}

// Describes a function that the program finds in a shared library.
struct Import
{
    symbol:  string
    library: string            // Empty when the linker will find it
    ordinal: u32 = NoValue     // Number of the function for Windows, in place of its name
}

// Describes a function that has a name for the other files of a program.
struct Export
{
    symbol:   string
    function: u32
}

// Holds everything a writer of one file format needs. The text belongs to the caller.
struct Program
{
    #[Swag.View]
    module:        *const IrModule
    code:          Code
    imports:       Array!{Import}     // Only the ones that the code uses
    exports:       Array!{Export}
    libraries:     Array!{string}     // The library of each import, once each
    added:         Array!{Import}     // Imports that the linked objects need, which come after the others
    #[Swag.View]
    linked:        maybe *const Linked = null     // Objects of other languages
    constantSize:  u64                // Bytes at the start of the module data that nothing writes
    loader:        string             // Path of the dynamic loader
    name:          string             // Name of the library for the programs that use it, or empty
    output:        NativeOutput
    initialize:    u32                            // Function that runs when the library is loaded, or none
    finalize:      u32                            // Function that runs when it is unloaded, or none
    isRelocatable: bool                           // The file can be loaded at any address
    hasUnwind:     bool                           // Tell how to leave each function
    sources:       [..] const NativeSource        // Where the lines of the debug information are; none for no information
    runPath:       string              = ""       // Where the loader looks first for the libraries
    debugName:     string              = ""       // Name of the file with this information, for Windows
    #[Swag.View]
    debugFile:     maybe *Array!{u8}   = null     // Receives this file, or nothing
    hasSymbols:    bool                           // Name the functions that are not exported too
    hasWindow:     bool                           // The system gives no console to the process
    #[Swag.View]
    resources:     maybe *const NativeResources = null     // What Windows shows about the file
}

// Fails when a constant replaces a part of an address that is only known once the file is linked or loaded.
//
// `known` lists the bytes of an address that do not change then.
func requireMoving(module: *const IrModule, known: u8) fail
{
    if not canMove(module, known)
    {
        fail Swag.SystemError{"a constant replaces a part of an address, which needs an executable with a fixed address"}
    }
}

// Returns whether the bytes `known` of the addresses are the only ones that constants replace.
func canMove(module: *const IrModule, known: u8)->bool
{
    for ref it in module.relocations where it.parts | known != 0xFF
    {
        return false
    }

    return true
}
