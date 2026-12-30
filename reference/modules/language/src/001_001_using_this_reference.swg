#global #[Swag.StrictSafety]
#global private
/**
This reference teaches Swag through small, executable examples. The compiler
builds every '.swg' file in this module and runs each '#test' block, so the code
beside the explanations is also the documentation's regression suite.

# What This Reference Covers

The chapters progress from source organization and built-in types to control
flow, user-defined types, functions, generics, reflection, safety, compile-time
execution, metaprogramming, and foreign interoperability.

The reference focuses on the **language and compiler runtime**. Containers,
filesystem access, text formatting, threading, and other library facilities
live under 'std/modules' and are outside this module's scope.

# Running the Examples

From a repository checkout, test only this module with:

```text
swc test --workspace <repository-root>/reference --workspace-module language
```

The shorter forms are equivalent:

```text
swc test -w <repository-root>/reference -m language
```

Run the command without '-m language' to test every module in the reference
workspace. The 'test' command uses the 'devmode' build configuration by
default; select another registered configuration with '--build-cfg' (or '-bc'):

```text
swc test -w <repository-root>/reference -m language -bc release
```

# How to Read the Examples

- A '#test' block runs only for the 'test' command.
- '#assert' checks a condition while compiling.
- 'Swag.require' checks a condition while a test runs, and stops the test when it is false.
- 'Swag.assert' states an invariant of the program itself; the chapters about it use it.
- Deliberately invalid examples stay commented out and explain the diagnostic
  they are intended to produce.
- Most declarations are private to their source file so examples do not accidentally
  become part of another module's API.

> TIP:
> Copy a '#test' body into a function or executable while experimenting. Keep
> '#assert' for compile-time facts and 'Swag.require' for what a test verifies at run time.

# Accuracy and Scope

Examples in this module deliberately avoid standard-library dependencies unless
a chapter is specifically about integration. Passing tests prove that the shown
syntax and runtime results agree with the compiler version that shipped them.
Fenced snippets inside prose illustrate separate files or incomplete contexts;
they are not compiled as part of this module. Executable examples appear outside
the prose blocks in source and include their required declarations.

Prose still explains constraints that cannot be expressed by a successful test,
such as rejected syntax or platform-specific linking requirements.
*/
