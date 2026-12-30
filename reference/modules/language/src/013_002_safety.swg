#global #[Swag.StrictSafety]
#global private

/**
# Runtime Safety Checks

Swag provides safety checks that can be enabled at different granularity
levels — module, function, or even individual instruction — via
'#[Swag.Safety]'.

These checks prevent common programming errors by triggering panics during
unsafe operations (overflows, invalid math, out-of-bounds access, etc.).

You can also configure safety checks globally from the build configuration
with 'buildCfg.safetyGuards'.
*/

/**
> NOTE:
> Swag offers three predefined build configurations: 'devmode', 'release', and
> 'release-safe'. Safety checks are enabled by default in 'devmode' and
> 'release-safe', and disabled in 'release' for performance.

> NOTE:
> Safety covers the RUNTIME guards. Their static, compile-time counterparts are
> controlled separately with '#[Swag.Sanity]' and stay enabled in 'release';
> see the dedicated 'Sanity Checks in Swag' section.
*/

/**
# Assertions

'Swag.assert(condition, message)' is the standard assertion for programmer invariants.
'SafetyWhat.Assert' follows the same defaults as other runtime safety guards: enabled
in 'devmode' and 'release-safe', disabled in 'release'. Set 'buildCfg.safetyGuards |= .Assert' to keep
assertions in a release module, or use a local 'Swag.Safety' override. Ordinary 'test'
runs enable assertions by default in every configuration. With '--delivery', the test
executable uses the build's assertion policy. Explicit local overrides apply in both
modes. '#safety(Swag.SafetyWhat.Assert)' reports the effective setting in tests too.

When disabled, the assertion emits no code and evaluates none of its arguments.
Arguments still type-check. The invariant remains a precondition for subsequent
flow-narrowed code. Keep required side effects outside the assertion.
'#assert' is a separate compile-time check and is unaffected by this flag.
*/
// This test shows the assertion itself, so its body writes 'Swag.assert' on purpose.
#[Swag.Warning("sema_warn_assert_in_test", .Disable)]
#test
{
    #[Swag.Safety(.Assert, true)]
    {
        #assert(#safety(Swag.SafetyWhat.Assert))
        Swag.assert(10 > 0, "positive value")
    }

    #[Swag.Safety(.Assert, false)]
    {
        #assert(not #safety(Swag.SafetyWhat.Assert))
        Swag.assert(false)
    }
}

/**
# Value Argument Stability

Swag can pass a struct value by a read-only reference instead of copying it. While the
call borrows that value, its storage must remain alive and unchanged, including when
another argument, a callback, or a global pointer can reach it. Evaluating later
arguments is part of this interval. The rule also covers indirectly passed string,
slice, interface and 'any' descriptors; it does not freeze their external pointees.
Array parameters retain their existing view semantics. Small structs passed in registers
already have an independent value. The C calling convention keeps its ABI-required copies.

'Swag.SafetyWhat.ValueBorrow' checks writes against the live borrowed ranges and panics
before an overlapping write. It also checks explicit initialization, destruction, moves,
memory and atomic intrinsics, and invalidation by the runtime allocators. A failed atomic
compare-exchange that only reads is allowed. Disjoint fields and writes after the call
returns remain allowed. Swag calls through callbacks use the same checks without user
annotations or a static proof of the callback's effects.

Dropping a value checks its storage once 'opDrop' and the drop of its fields have run: a
destructor may stop the threads still working in the value, which ends their own borrows.
The writes the destructor makes itself are checked as they happen.

The guard is enabled in 'devmode' and 'release-safe', and disabled in 'release'. Keep it in a release module
with 'buildCfg.safetyGuards |= .ValueBorrow', or select it with
'#[Swag.Safety(.ValueBorrow, true)]'. Disabling the guard removes the checks; the stability
rule still applies. The checks only cover executed, instrumented operations. Foreign code,
code built without this safety, and custom allocator invalidation outside the instrumented
runtime remain the caller's responsibility. This guard is not a data-race detector:
concurrent accesses still need synchronization, and the range check does not make a
following store atomic with another thread starting a borrow.

Use '#copy value' when the callee needs a stable snapshot while the original changes.
The copy has its own storage and follows the type's copy and drop hooks. It is shallow:
its pointers can still alias other arguments, and a copy hook can publish an alias to
the new storage. Those writes are checked too. 'Swag.NoCopy' still forbids an explicit copy.

An API that deliberately accepts an alias uses an explicit pointer parameter. For example,
'array.addBorrowed(ref array[0])' saves the element before growing the array, and
'transform.multiplyBorrowed(ref transform)' reads every product before updating the transform.
These 'Core.Array.addBorrowed' and 'Core.Math.Transform2.multiplyBorrowed' contracts
accept the alias without introducing an extra argument copy. A '*const T' restricts writes
through that pointer; it does not promise that other aliases leave the pointee unchanged.
*/
#test
{
    struct Value { first, second, third: u64 }

    #[Swag.NoInline]
    func readSnapshot(value: Value, original: *Value)->u64
    {
        original.first = 0
        return value.first
    }

    var value: Value = {first: 17}
    let observed     = readSnapshot(#copy value, ref value)
    Swag.require(observed == 17 and value.first == 0)
}

/**
# Overflow Safety
Example:

```swag
#[Swag.Safety(.Overflow, true)]
```

When enabled, Swag panics on arithmetic overflow, on a runtime shift amount that
is negative or not below the bit width of the shifted value, or when bits are
lost during integer conversions.

Operators that can overflow include `+ - *` and compound forms `+= -= *=`. A
left shift truncates the bits it discards, which is not an overflow; overflow
safety guards a shift's amount only.
*/
#test
{
    var x = 255_u8
    discard x

    // x += 1  // Uncomment to see overflow panic
}

/**
## Disabling Overflow Safety with '#wrap'

Use '#wrap' on the operation if overflow is expected and should not panic.
It is unnecessary for shifts, whose discarded bits already truncate normally.
*/
#test
{
    var x = 255_u8
    x += #wrap 1
    Swag.require(x == 0)
}

/**
## Global Overflow Safety Control

Disable overflow safety checks in a scope with '#[Swag.Safety(.Overflow, false)]'.
*/
#[Swag.Safety(.Overflow, false)]
#test
{
    var x = 255_u8
    x += 1
    Swag.require(x == 0)
}

/**
## Promoting Operations to Prevent Overflow

For 8/16-bit operations, use '#prom' to promote to 32-bit and avoid overflow.
*/
#test
{
    let x = 255_u8 + #prom 1
    Swag.require(x == 256)
    Swag.require(#typeof(x) == u32)
}

/**
# Information Loss During Casting

Swag checks casts for potential information loss between integer types.
*/
#test
{
    let x1 = 255_u8

    // var y0 = cast(s8, x1)  // Would panic: 255 not representable as s8

    let y1 = cast #wrap (s8, x1)
    Swag.require(y1 == -1)

    let x2 = -1_s8

    // var y2 = cast(u8, x2)  // Would panic: negative to unsigned
    let y2 = cast #wrap (u8, x2)
    Swag.require(y2 == 255)
}

/**
## Disabling Overflow Safety Globally

Same as above: '#[Swag.Safety(.Overflow, false)]' allows overflowing operations.
*/
#[Swag.Safety(.Overflow, false)]
#test
{
    var x = 255_u8
    x += 255     // -> 254 (wrap)
    x += 1       // -> 255
    x >>= 1      // -> 127
    Swag.require(x == 127)
}

/**
# Assumption Safety
Example:

```swag
#[Swag.Safety(.Assume, true)]
```

The '.Assume' flag checks invariants asserted by 'assume': successful completion
of a fallible operation, cast compatibility, and presence of a non-null cast
result. Disabling '.DynCast' or '.Null' does not disable an explicit assumption.
'expect' remains checked regardless of safety flags.
*/
#test
{
    let x: any = "1"
    let y      = assume cast(string, x)
    Swag.require(y == "1")

    // var z = assume cast(s32, x)  // Would panic: underlying type mismatch
    // Swag.assert(z == 0)
}

/**
Swag also panics if casting from an interface to a pointer-to-struct
cannot be performed.
*/

/**
# Array Bounds Checking
Example:

```swag
#[Swag.Safety(.BoundCheck, true)]
```

Swag panics if an index is out of range when dereferencing sized values
(arrays, slices, strings).
*/
#test
{
    var x   = [0, 1, 2]
    var idx = 10
    discard x, idx

    // Swag.assert(x[idx] == 1)  // Would panic: out-of-bounds
}

/**
## Safety When Indexing a Slice

Indexing a slice is checked for bounds.
*/
#test
{
    let x: [..] const s32 = [0, 1, 2]
    var idx = 1
    Swag.require(x[idx] == 1)
    idx += 9

    // Swag.assert(x[idx] == 1)  // Would panic: out-of-bounds
}

/**
## Safety When Slicing a Sized Value

Slice operations are checked for bounds.
*/
#test
{
    var x: [..] const s32 = [0, 1, 2]
    discard x

    // var slice = x[1 to 4]   // Would panic: out-of-bounds
    // Swag.assert(slice[0] == 1)
}

#test
{
    var x   = "string"
    var idx = 10
    discard x, idx

    // var slice = x[0 to idx] // Would panic: out-of-bounds
    // Swag.assert(slice[0] == 's')
}

/**
## Safety on Loop Counts

A loop on a count asks for a number of iterations, which cannot be negative.
*/
#test
{
    var count = 3
    for _ in count
    {
        count -= 2
    }

    Swag.require(count == -3)

    // for count {}  // Would panic: loop count is negative
}

/**
## Safety on Loop Ranges

A 'for' range asks a predicate rather than a length, and the loop lowering answers it before
the first iteration: an inverted range is EMPTY, not a fault, and runs zero times. That is why
no guard applies here. A range whose bounds are both constant is different — the inversion is
certain rather than merely possible — and it is rejected at compile time.

Slicing keeps its check, because 'x[a to b]' asks for a length: a range that runs off the end
of the sliced value panics under '.BoundCheck'.
*/
#test
{
    func sumRange(low, high: s32)->s32
    {
        var sum = 0
        for i in low until high
        {
            sum += i
        }

        return sum
    }

    Swag.require(sumRange(0, 0) == 0)
    Swag.require(sumRange(2, 2) == 0)
    Swag.require(sumRange(0, 4) == 0 + 1 + 2 + 3)

    Swag.require(sumRange(4, 2) == 0)
}

/**
# Math Safety
Example:

```swag
#[Swag.Safety(.Math, true)]
```

Swag panics on an INTEGER division or remainder by zero, and on an intrinsic argument outside
its domain.

A float division by zero is not covered, and needs no cover: it is defined by IEEE 754 and
yields an infinity rather than trapping. What can go wrong afterwards is a 'NaN', which
'.NaN' watches.

A divisor the compiler can fold to zero is rejected at compile time by the static half instead
('#[Swag.Sanity(.Math)]'), which is what covers a build with the dynamic guards off. The two
never both report: the guard lowers to a test of the divisor, and past that test the divisor is
no longer provably zero, so whichever layer is enabled is the one that speaks.
*/
#test
{
    var value   = 10_s32
    var divisor = 2_s32
    Swag.require(value / divisor == 5)

    // divisor = 0
    // Swag.print(value / divisor)  // Would panic: division by zero
}

/**
## Checking Invalid Math Intrinsic Arguments

Swag validates arguments for several math intrinsics and panics if invalid.
*/
#test
{
    // Swag.abs(-128)        // Invalid for abs on this target
    // Swag.log(-2_f32)      // Invalid: log of negative
    // Swag.log2(-2_f32)     // Invalid: log2 of negative
    // Swag.log10(2_f64)     // Example: implementation-specific constraints
    // Swag.sqrt(-2_f32)     // Invalid: sqrt of negative
    // Swag.asin(-2_f32)     // Invalid: asin out of range
    // Swag.acos(2_f32)      // Invalid: acos out of range
}

/**
# Switch Safety
Example:

```swag
#[Swag.Safety(.Switch, true)]
```

The guard panics on an unmatched value in a closed-enum switch proven to match every value,
or in any `switch #complete`. The proof for an ordinary enum includes its default-initialized
value as well as the declared values. A switch with a `default` handles its own fallback.
*/
#test
{
    enum Color
    {
        Red
        Green
        Blue
    }

    func colorRank(color: Color)->s32
    {
        switch color
        {
        case .Red:   return 1
        case .Green: return 2
        default:     return -1
        }
    }

    Swag.require(colorRank(Color.Blue) == -1)
}

/**
# Boolean Safety
Example:

```swag
#[Swag.Safety(.Bool, true)]
```

Swag panics if a 'bool' is not 'true' (1) or 'false' (0).
*/
#test
{
    var b: u8 = 2
    discard b

    // if b { }  // Would panic: invalid boolean value
}

/**
# NaN Safety
Example:

```swag
#[Swag.Safety(.NaN, true)]
```

Swag panics if a floating-point 'NaN' participates in an operation,
preventing propagation of invalid values.
*/

/**
# Stack Exhaustion

Swag uses the host thread's stack and does not promise a fixed recursion depth. Exhausting that
stack is a fatal execution fault, not a 'fail' value that 'catch' can handle. The available depth
depends on the host stack reservation and the size of the generated frames.

The Windows backend probes guard pages when reserving a large frame. During execution inside
the compiler, its fault reporter reserves stack space and reports 'EXCEPTION_STACK_OVERFLOW'.
For a native executable, fatal-fault reporting belongs to its host environment. Enabling or
disabling the safety guards does not turn stack exhaustion into a recoverable language error.
*/
