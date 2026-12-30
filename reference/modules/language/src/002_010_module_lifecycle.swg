#global #[Swag.StrictSafety]
#global private

/**
# Module Entry Points and Hooks

Swag reserves '#'-prefixed functions for module lifecycle events. They are
declarations, not ordinary functions, and the compiler invokes them at the
appropriate phase.

| Hook       | Purpose |
| ---------- | ------- |
| '#init'    | Initialize module runtime state before entry points or tests |
| '#premain' | Run after all module initializers and before an executable's '#main' |
| '#main'    | Enter an executable module |
| '#test'    | Declare a test executed by the 'test' command |
| '#drop'    | Release module state during shutdown |

# Initialization

A module may contain several '#init' hooks. They run in source-location order
(path, then declaration position). Dependency modules initialize before modules
that import them. A module that a program and its libraries all hold runs its hooks
once: the '#init' and '#premain' ones before all that use it, and the '#drop' ones after.
*/

var ModuleLifecycleInitialized = false

#init
{
    ModuleLifecycleInitialized = true
}

#test
{
    Swag.require(ModuleLifecycleInitialized)
}

/**
# Executable Entry

An executable has one '#main'. Command-line arguments are available through
'Swag.args()'.

```swag
#main
{
    for argument, index in Swag.args()
        Swag.print(index, ": ", argument, "\n")
}
```

'#premain' is useful for application setup that must happen after every imported
module has initialized but before '#main' begins.

# Shutdown

'#drop' hooks run when a module unloads. Use them to release resources acquired
by '#init'. Multiple module drop hooks execute in reverse source-location order.
Dependency modules unload after modules that import them.

After its own '#drop' hooks, a module drops its global variables: each one whose type has an
'opDrop' runs it, the last one declared first. The variables of the next module end only after
that, so an 'opDrop' can still use everything that the imported modules hold, but not what the
'#drop' hooks of its own module have released:

- a 'global' declared in a function ends with those of its module, even when the function never ran,
- a variable whose value was moved holds its default value, and 'opDrop' receives that one,
- a constant never ends, and a 'tls' variable cannot have a type with an 'opDrop',
- a variable of an imported module that nothing uses is not in the program, so nothing ends it,
- a shared library drops its variables when its last reference is closed.

```swag
struct Journal { lines: s32 }
impl Journal { mtd opDrop() { Swag.print("journal closed after ", .lines, " lines\n") } }

var Log: Journal

#main { Log.lines += 1 }
#drop { Log.lines += 1 }     // Runs before 'Log.opDrop'
```

A thread that still runs when the program ends can find these variables dropped: end it first. A
panic, a hardware fault, or a call such as 'Env.exit' ends the process without '#drop' and without
'opDrop'.

Loading a Swag shared library dynamically acquires its dependencies first. All dependency
and library '#init' hooks finish before their '#premain' hooks begin. Closing the last
dynamic reference runs the library's '#drop' hooks before its dependencies' hooks.

A '#run' finds the modules that its module imports already started: their '#init' and '#premain'
hooks have run, but not those of the module that holds the '#run'.
The same is true for the other expressions evaluated at compile time, such as a constant, an
'#assert', a default value or the size of an array. Such a hook runs again for each of them that
needs what it changes, and only for these.
Every '#run' and '#init' of these hooks comes before every '#premain'. The '#run' of an imported
module therefore finds there what a variable holds before the '#premain' of another module
changes it, and such a constant can differ from what the program computes.

A library that a program loads itself shares the [[Swag.Context]] of that program, in every
thread. It keeps its own global variables and its own worker threads:

- the allocator is the one of the program, so either side can release a block that the other one
  allocated, even after the library is closed,
- an error or a value of type 'any' can cross the border, and each side recognizes its type with
  'is', 'cast' and 'switch', as long as both sides declare the same type under the same full
  name, with its module; it must not be kept after the library is closed,
- the worker threads of the library end before it closes; end the threads that you started
  yourself before that,
- both files must have the same layout of [[Swag.Context]], so build them with the same version of
  the compiler: a library with another layout stops the process with a message.

A program that is not written in Swag has no context to share. The library then has a runtime, a
context and an allocator of its own, and the program must give its blocks back to it. The same is
true of a program that the compiler runs in memory, for example with `swc run`.

A script still drops initialized dependencies after a recoverable failure in its '#main',
'#init', or '#premain'. A recoverable failure during '#drop' allows the remaining hooks to
run and makes the command report failure. An uncaught panic or hardware fault stops
subsequent hooks in native, script, and JIT execution. An abandoned frame may still hold
resources that further cleanup would need.

```swag
#drop
{
    // Close handles and release module-owned resources.
}
```

> WARNING:
> Do not confuse '#init' and '#drop' module hooks with the 'Swag.init' and 'Swag.drop'
> intrinsics. The hooks manage a module's lifetime; the intrinsics operate on
> values and memory regions.
*/
