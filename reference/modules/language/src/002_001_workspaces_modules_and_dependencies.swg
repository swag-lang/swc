#global #[Swag.StrictSafety]
#global private

/**
# Workspaces and Modules

A **workspace** is the unit selected by the command line. Its 'modules'
directory contains one folder per module. A **module** is the compilation and
API boundary: it produces an executable, library, or exported API description.

```text
my-workspace/
└── modules/
    ├── app/
    │   ├── module.swg
    │   └── src/
    │       └── main.swg
    └── support/
        ├── module.swg
        └── src/
            └── support.swg
```

The module folder name is its default name. All '.swg' files below 'src' belong
to that module; their subdirectories are organizational and do not create
namespaces.
*/

#assert(#typeof(#module) == string)

/**
# The 'module.swg' File

'module.swg' executes at compile time and configures the current module through
'Swag.compiler()'. A minimal executable configuration looks like this:

```swag
#run
{
    let cfg = unwrap Swag.compiler().getBuildCfg()
    cfg.moduleVersion  = 1
    cfg.moduleRevision = 0
    cfg.moduleBuildNum = 0
    cfg.backendKind    = .Executable
}
```

Common backend kinds are '.Executable', '.SharedLibrary', '.StaticLibrary', and
'.Export'. A module can also set 'moduleNamespace' when its public API should
live under an explicit root namespace.
*/

/**
# Importing Another Module

Imports belong in 'module.swg'. The following form imports the standard 'core'
module from the compiler's standard workspace:

```swag
#import("core", location: "swag@std")
```

An import makes the dependency's public API available and ensures that the
dependency is built first. It does not import all names into the current lexical
scope; use qualified names, or a 'using' in each source file that needs the short ones.

> NOTE:
> '#load' includes source selected by the compiler, while '#import' establishes a
> module dependency. They solve different problems and are not interchangeable.
*/

/**
# How a Dependency Is Taken In

A program is made of its own module and of all those behind its imports, compiled
together from their sources. There is no compiled interface to publish, no library to
load, and no copy of a dependency to keep up to date: an executable holds the code of
every module it uses, and ships as one file.

What a build writes goes under '<workspace>/.output/<module>', grouped by artifact kind,
configuration, and architecture. '<config>' is the build configuration, followed by
'-debug' when '--debug' asked for debug information.

A module can also be handed to other programs as a library. 'swc build' with
'--export-api-dir' writes the interface of a shared or static library, and
'--import-api-dir', '--import-api-module', or '--import-api-file' make a later build use
that interface in place of the sources. The build then puts the shared libraries beside
the program, which looks for them there.
*/

/**
# Sharing Source Between Modules

'#load' belongs in 'module.swg' too, and names one extra source file by path. The
file becomes part of the module, exactly as if it sat under 'src':

```swag
#import("gui", location: "swag@std")
#load("../../shared/pluginapi.swg")
```

A loaded file may state '#import' and '#load' of its own, and it may declare
against the module's dependencies: its declarations are compiled with the regular
sources, after every import is resolved.

A top-level '#run' block in a file brought in by setup '#load' runs
during setup, before ordinary declarations and imports are available. To use
those declarations at compile time, put the '#run' expression in an ordinary
declaration, such as a constant initializer.

Use it when several modules must agree on the same declarations — a version
constant, an entry-point signature, the shape of a structure crossing a library
boundary — and none of them owns runnable code for it. Making that agreement a
module instead would add an entry to the build graph and an artifact under
'.output' to publish names that carry no code. Reach for '#import' as soon as the
shared thing has an implementation: each loading module compiles its own copy of a
loaded file, which is what makes it the wrong tool for anything but declarations.
*/
