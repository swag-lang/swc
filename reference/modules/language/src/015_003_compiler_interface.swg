#global #[Swag.StrictSafety]
#global private
/**
# The Compiler Interface

'Swag.compiler()' exposes 'Swag.ICompiler' while code is executing at compile time.
At runtime the intrinsic is 'null', so keep it inside '#run', macros, mixins,
or other compile-time-only code.

The interface has one method:

| Method | Valid context | Result |
|---|---|---|
| 'getBuildCfg()' | Compile-time code | Mutable configuration for the current module |

# Reading the Build Configuration

A module setup file commonly uses '#run' to configure its build:

```swag
#run
{
    let cfg = unwrap Swag.compiler().getBuildCfg()
    cfg.moduleVersion  = 1
    cfg.moduleRevision = 0
    cfg.backendKind    = .Executable
}
```

Command-line options are resolved before this setup executes. The effective
configuration is also available for inspection, but changing target paths or
backend settings after compilation has started is not a supported way to
override CLI options.
*/
