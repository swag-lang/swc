#global #[Swag.StrictSafety]
#global private

/**
# Naming

User-defined identifiers, such as variables, constants, and function names,
must begin with either an underscore ('_') or an ASCII letter. Identifiers may
then include underscores, ASCII letters, and digits. Names are case-sensitive:
'count' and 'Count' name different symbols.

Examples:
*/

const thisIsAValidIdentifier0   = 0
const this_is_also_valid        = 0
const this_1_is_2_also__3_valid = 0

/**
However, identifiers cannot start with two underscores, as this prefix is reserved
by the compiler. A single underscore on its own is not an identifier either: '_' is the
unnamed binding, which declares a position without naming it.
*/

// const __this_is_invalid = 0

/**
# Compiler Instructions

Names beginning with '#' belong to compiler syntax: built-in directives, static
queries, qualifiers, and modifiers. This set is defined by the compiler;
custom iteration uses ordinary methods and views.

Examples of compiler instructions:
```swag
#assert
#run
#main
```

*/

/**

# Intrinsics

Compiler-provided intrinsic values and operations live in the built-in 'Swag'
namespace. Collection views expose '.count' and '.buffer' through ordinary member
access instead. Availability depends on the intrinsic and context:
'Swag.compiler()' is compile-time only, while math and memory intrinsics can also
generate runtime code.

Examples of intrinsic functions:

```swag
Swag.min(2, 5)
Swag.max(2, 5)
Swag.sqrt(4.0_f32)
Swag.print("Hello\n")
```

*/
