#global #[Swag.StrictSafety]
#global private
/**
Generics accept types and compile-time values. Swag specializes a generic when
it is used, then applies 'when' constraints to decide whether the candidate is
valid. Prefer constraints that describe required capabilities rather than
testing a concrete type name.

A declaration lists its generic parameters in braces after `!`, right after its
name: `func classify!{T}(value: T)`, `struct Box!{T}`, `mtd start!{T}(...)`. A use
spells the explicit generic arguments with the same delimiter, as in
`readValue!{ConstantValue}(ref value)`. The delimiter keeps type and value arguments
visually separate from character literals; numeric literal suffixes use `_`, as
in `42_u32`.

Inside the list, a bare name such as `T` declares a type parameter and `Name: Type`
declares a compile-time value parameter. `= default` supplies a default, and
`T is Bound` declares an erased type parameter. A list cannot carry a `var` or
`const` marker, and a parenthesised list between the keyword and the name is
rejected: it also reads like the parameters of an anonymous function.

The declarations that take a generic list are `func`, `mtd`, `struct`, `union`, and
`interface`.
*/
