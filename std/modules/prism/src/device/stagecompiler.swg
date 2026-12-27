#global internal

using Core

// Compiles shader text for the device. Callers keep the implementation alive until the device closes.
interface IStageCompiler
{
    // Identifies the compiler and the code it generates for the cache.
    mtd const identity()->String

    // Compiles a stage to SPIR-V with the entry point named `main`. Calls may run concurrently.
    mtd const compile(text: string)->Array!{u32} fail
}
