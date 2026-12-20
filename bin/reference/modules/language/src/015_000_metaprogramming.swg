#global private
/**
# Metaprogramming

Swag can transform code at the call site with mixins and macros, or inject source
from '#ast'.

Prefer the narrowest mechanism that fits the job: a generic for type-safe
reuse, a macro for caller-context expressions, a mixin for injected statements
or declarations, and '#ast' for local generated syntax.
*/
