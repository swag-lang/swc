#global #[Swag.StrictSafety]
#global private

/**
# Variable Declaration

Variables are declared using the 'let' or 'var' keyword, followed by a ':' and
the variable’s type.

- **'let'** — Declares an immutable variable. Once assigned, its value cannot change.
- **'var'** — Declares a mutable variable. Its value can be modified after initialization.
*/
#test
{
    let a: u32 = 1     // Immutable variable
    Swag.require(a == 1)

    let b: string = "string"
    Swag.require(b == "string")

    var c: s32 = 42     // Mutable variable
    c += 1
    Swag.require(c == 43)
}

/**
# Multiple Variable Declarations

Swag allows declaring multiple variables of the same type on a single line.
*/
#test
{
    let a, b: u32 = 123
    Swag.require(a == 123)
    Swag.require(b == 123)
}

/**
Each declaration has one type. Use separate declarations for variables of different types.
*/
#test
{
    let a: u32 = 12
    let b: f32 = 1.5
    Swag.require(a == 12)
    Swag.require(b == 1.5)
}

/**
# Default Initialization

If a variable is declared without an explicit value, it is initialized with its
type's safe default value, when one exists. Non-null pointers, strings, and other
types without an implicit default require an initializer. This remains true even
when the following statements
overwrite every field: the compiler may remove a provably unobservable default
initialization as an optimization, without changing the program's semantics.
*/
#test
{
    var a: bool
    Swag.require(a == false)

    var b: maybe string
    Swag.require(b == null)

    var c: f64
    Swag.require(c == 0)
}

/**
# Initialization and Optimization

There is no source-level escape hatch for uninitialized storage. Write ordinary,
safe declarations; when the compiler proves that an aggregate is fully assigned
before any read, escape, or drop, it can omit the redundant default clear itself.
*/
#test
{
    var a: bool
    a = true
    var b: maybe string
    b = "ready"
}

/**
# Type Inference

Swag supports **type inference**, automatically determining a variable’s type
based on its assigned value. This often eliminates the need for explicit type
annotations.
*/
#test
{
    let a = 1.5
    Swag.require(a == 1.5)
    #assert(#typeof(a) == f32)

    let b = "string"
    Swag.require(b == "string")
    #assert(#typeof(b) == string)

    let c = 1.5_f64
    Swag.require(c == 1.5)
    #assert(#typeof(c) == f64)
}

/**
Type inference also applies when declaring multiple variables simultaneously.
*/
#test
{
    let a, b = true
    Swag.require(a == true)
    Swag.require(b == true)
    #assert(#typeof(a) == #typeof(true))
    #assert(#typeof(b) == #typeof(a))

    let c = 1.5
    let d = "string"
    Swag.require(c == 1.5)
    Swag.require(d == "string")
    #assert(#typeof(c) == f32)
    #assert(#typeof(d) == string)
}

/**
# Special Variables

Swag provides storage keywords that modify how variables are stored or accessed.
*/

/**
## Thread-Local Storage

A global variable marked with `tls` has one copy per thread. Each thread gets its own on
first access, starting from the declared value rather than from whatever another thread left
behind, and the copy is released when the thread ends.

The copy is per thread, so its address is too: taking a pointer to a thread-local global answers
the calling thread's copy, and handing that pointer to another thread points it at storage that
thread does not own.

> ATTENTION:
> A thread-local global must hold a plain value. Its per-thread copies are released without being
> dropped, so a type with an 'opDrop' leaks on every thread that touches it.
*/
tls var G = 0     // One copy per thread, each starting at 0

/**
## Workgroup Storage

A global variable marked with `groupshared` belongs to the workgroup of a shader: its
invocations read and write the same one. Another workgroup has its own. It has no initial value,
and holds nothing known before the shader writes it.

Outside a shader it has one copy per thread, as with `tls`, since a function that a test calls is
the only invocation of its workgroup.
*/
groupshared var Shared: [4] u32

#test
{
    Shared[1] = 5
    Swag.require(Shared[1] == 5)
}

/**
## Global Variables

Write a visibility modifier before a storage modifier, as in `public global var count: Swag.AtomicValue!{u32}`.

A local variable can be marked with `global` to make it global within
its function’s scope. It behaves similarly to 'static' variables in C/C++,
retaining its value between function calls. A function-local global still has one
shared value, so this counter updates it atomically.
*/

#test
{
    func nextCount()->s32
    {
        global var count: Swag.AtomicValue!{s32}
        return count.add(1) + 1
    }

    Swag.require(nextCount() == 1)
    Swag.require(nextCount() == 2)
    Swag.require(nextCount() == 3)
}

/**
## Compile-Time Variables

Global variables marked with '#[Swag.Compiler]' exist only during compile time
and are excluded from the final runtime code.
*/
#[Swag.Compiler]
var compileCount: Swag.AtomicValue!{s32}

#run
{
    discard compileCount.add(5)     // Executes at compile time
}
