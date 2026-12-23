#global internal
#global namespace Native

using Core

// Names what a displacement in the code is relative to, when only the writer of the file knows it.
enum RelocationKind: u8
{
    Constants     // A byte of the constants
    Data          // A byte of the module data
    Import        // The slot that holds the address of import `target`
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

// Holds the code of a module before it has an address, for any file format.
//
// Everything that depends only on the distance between two functions is already written.
struct Code
{
    text:        Array!{u8}      // Instructions, 16-byte aligned
    constants:   Array!{u64}     // What the instructions read, 16-byte aligned and never written
    functions:   Array!{Range}
    start:       Range     // Entry of the process, empty when there is none
    relocations: Array!{Relocation}
}

// Describes a function that the program finds in a shared library.
struct Import
{
    symbol:  string
    library: string     // Empty when the linker will find it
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
    module:       *const IrModule
    code:         Code
    imports:      Array!{Import}     // Only the ones that the code uses
    exports:      Array!{Export}
    libraries:    Array!{string}     // The library of each import, once each
    constantSize: u64                // Bytes at the start of the module data that nothing writes
    loader:       string             // Path of the dynamic loader
    hasSymbols:   bool               // Name the functions that are not exported too
}
