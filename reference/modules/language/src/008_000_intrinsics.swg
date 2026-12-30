#global #[Swag.StrictSafety]
#global private

/**
# Intrinsics

Intrinsics are operations implemented directly by the compiler or its runtime.
They use qualified names in the built-in 'Swag' namespace, while native views
expose '.count' and '.buffer' as members. They cover five broad areas:

- assertions, diagnostics, execution context, and compiler access;
- type erasure, reflection, and construction of slices or strings;
- explicit value lifecycle operations;
- math, bit, memory, and atomic primitives;
- packed vector operations.

Use an intrinsic when its semantics are genuinely language-level or low-level.
Prefer a typed library abstraction for ownership, platform APIs, containers, and
application-level behavior.

# What Belongs in 'Swag'

A declaration belongs to 'Swag' when the compiler knows it by contract: it emits
calls to it, lowers syntax to it, mirrors its layout, or reads it back at compile
time. 'Swag.Task' is there because 'parallel for' lowers to the scheduler, and
'Swag.CompilerCommand' because '#command' compares against it. So does what a
process must have exactly one of: its allocator, its scheduler, the context of each
thread. Everything else belongs to a module. A module's build configuration is
compiler-facing data rather than language vocabulary, and lives one level down, in
'Swag.Build'.

Every intrinsic is spelled in camelCase, like the rest of the language, and named
after what it computes rather than after a processor instruction. The four memory
operations keep their C names: 'Swag.memcpy', 'Swag.memmove', 'Swag.memset' and
'Swag.memcmp'.

# Compile Time and Runtime

Many pure intrinsics accept constant operands and are evaluated by the compiler.
The same call can also execute at runtime when an operand is dynamic.
*/

const IntrinsicCompileTimeMinimum = Swag.min(12_s32, 7_s32)
#assert(IntrinsicCompileTimeMinimum == 7)

#test
{
    var left:  s32 = 12
    let right: s32 = 7
    Swag.require(Swag.min(left, right) == 7)
}

/**
# Failure Behavior

'Swag.assert(condition, message)' is the standard assertion for programmer invariants,
available without importing Core. It stops execution when an enabled assertion is false.
'Swag.SafetyWhat.Assert' controls its emission through 'Swag.Build.Config.safetyGuards' and
'#[Swag.Safety(.Assert, true/false)]'. The 'devmode' and 'release-safe' presets enable assertions
by default. Ordinary 'swc test' enables them in every preset. 'swc test --delivery' follows
the build's policy, so the 'release' preset leaves them off by default. Local 'Swag.Safety'
overrides apply in all modes.
Disabled assertions evaluate none of their arguments. The compiler rejects a provable
observable effect in an argument, including a write through an alias or through a
called function. Perform the action before the assertion and pass its result. A
non-const method can still be used when it only reads state or changes its own
temporary data. Arguments still type-check, and the asserted invariant still
narrows subsequent code. A message is optional and is evaluated only on failure.

Use '#assert' for an unconditional compile-time assertion, and 'Swag.panic' for an
unconditional stop.
Compiler-facing code can report diagnostics with 'Swag.compilerError' and 'Swag.compilerWarning'. Memory and math
intrinsics are also subject to the safety and sanity policies described later in
this reference.

> WARNING:
> Intrinsics do not imply ownership. 'Swag.makeSlice' and 'Swag.makeString' create views,
> while 'Swag.memcpy' ignores value lifecycle hooks. The caller remains responsible
> for lifetime, bounds, alignment, and element semantics.
*/

// This test shows the assertion itself, so its body writes 'Swag.assert' on purpose.
#[Swag.Warning("sema_warn_assert_in_test", .Disable)]
#test
{
    #[Swag.Safety(.Assert, true)]
    {
        Swag.assert(2 + 2 == 4, "arithmetic invariant")
    }

    #[Swag.Safety(.Assert, false)]
    {
        Swag.assert(false, "this assertion emits no code")
    }
}

/**
# Test Verdicts

A test states what it verifies with 'Swag.require(condition, message)' and
'Swag.check(condition, message)'. They are verdicts, not invariants: no 'Swag.Safety' setting
and no configuration removes them, and their condition is always evaluated.

- 'Swag.require' fails the test and stops it, for a condition the rest of the test depends on.
  Like 'Swag.assert', its condition narrows the code that follows.
- 'Swag.check' records the failure and lets the test go on, for an observation that leaves the
  program's state intact. The test reports every failed check and is counted as failed at its
  end. Its condition never narrows the code that follows.

Without a message, the report shows the condition's source. Outside a running test, a failed
verdict stops the program, so a failure is never lost.

A 'Swag.assert' written directly in a '#test' body raises 'sema_warn_assert_in_test'. A function
or closure declared in that body keeps its own assertions, and a test about the assertion itself
disables the warning with '#[Swag.Warning("sema_warn_assert_in_test", .Disable)]'.

'Swag.prove(condition)' writes a step of a proof. In a file with 'Swag.StrictSafety', the compiler proves it from what
comes before or refuses it, and nothing stays in the program. Elsewhere it is a test that no configuration
removes. It never says that something is true without a proof.
*/

#test
{
    #[Swag.Safety(.Assert, false)]
    {
        var count = 2
        Swag.require(count == 2, "a verdict ignores the safety setting")
        count += 1
        Swag.check(count == 3)
    }
}
