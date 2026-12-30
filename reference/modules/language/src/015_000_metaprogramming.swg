#global #[Swag.StrictSafety]
#global private
/**
# Metaprogramming

Swag can transform code at the call site with mixins and macros.

Prefer the narrowest mechanism that fits the job: a generic for type-safe
reuse, a macro for caller-context expressions, and a mixin for injected
statements or declarations. A shape that depends on a type is chosen with
'#static if' and reflection.
*/
