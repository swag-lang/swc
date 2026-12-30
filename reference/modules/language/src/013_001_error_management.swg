#global #[Swag.StrictSafety]
#global private

/**
# Error Management
Swag models errors as values. A function marked with 'fail' can either return
its normal result or exit early with 'fail errorValue'. The caller then chooses
whether to propagate, catch, dismiss, or expect success.

A raised error has its own copy of its texts: 'fail' copies each field of type
'string'. The copies of one error share 760 bytes, in the order of its fields. A text
that does not fit in what is left is cut at its last whole character, and becomes
empty when nothing is left. Do not rely on a longer constant text either: it can be
cut too. Any other field, such as a slice or a pointer, keeps its value and still
shows the place where it was made.
*/

struct MyError
{
    using base: Swag.BaseError
    code:       s32 = 0
}

func count(name: maybe string)->u64 fail
{
    if name == null
    {
        fail MyError{base: Swag.BaseError{"name cannot be null"}, code: 7}
    }

    return name.count
}

/**
# Catching Errors
'catch' handles an error locally. A call whose result is used needs an explicit
fallback or a handler that exits the surrounding flow.

- 'catch e orelse V' resumes with 'V' when 'e' fails.
- 'catch e { H }' runs the handler 'H' only when 'e' fails.
- 'catch e' handles a statement call. Use 'discard catch e' to ignore a required result.

'catch' takes a unary operand. The 'orelse' fallback takes the rest of the expression.
Write '(catch count(name) orelse 1) == 0' to compare the recovered result.

'as e' after the operand names the error. Inside the handler or the 'orelse' value, 'e'
is the error: a borrowed 'any', non-null because the handler runs only on failure.
The name exists there and nowhere else. Each 'catch' names its own error, so nested
handlers never share a name. A handler that does not read the error needs no name.

A block handler must leave the surrounding flow when the result is read, using
'return', 'fail', 'break', or 'continue'.

Copies of the error view and pointers derived from it borrow the handler's
lifetime and cannot escape it. Use 'fail e' to propagate the caught error.
To retain it after the handler ends, give it an explicit [[Swag.Error]] owner with 'into'.
*/
#test
{
    let value = catch count(null) as e orelse assume cast(MyError, e).code
    Swag.require(value == 7)
    let other = catch count(null) as e orelse assume cast(MyError, e).code + 1
    Swag.require(other == 8)
}

/**
# Retaining Errors
[[Swag.Error.capture]] copies a live caught payload and retains its runtime message
storage. The owner may then outlive the handler, including a worker thread.
Borrowed fields other than 'string' still need their original owners, and the
backing allocator must remain alive until every error owner and raised capture ends.

To store the outcome directly, declare the owner and write 'into saved'. The owner
is evaluated once before the operand. Failure retains the handled payload without
copying it. Success resets the owner to empty. When the result is read, use
'orelse V' or an exiting handler. To retain only the error, use 'discard catch'.

[[Swag.Error.value]] borrows the retained error for later inspection; an empty
owner returns null. Resetting, replacing, or dropping the owner invalidates that
view. 'try saved.raise()' propagates the retained error with its dynamic type.
Copying an owner shares its retained payload. Access to the same owner across
threads needs synchronization.
*/
#test
{
    var saved: Swag.Error
    discard catch count(null) into saved
    let err = saved.value()
    Swag.require(err is MyError)
    Swag.require(assume cast(MyError, err).code == 7)

    catch saved.raise() as e
    {
        saved.reset()
        Swag.require(saved.isEmpty())
        Swag.require(assume cast(MyError, e).message == "name cannot be null")
    }
}

#test
{
    var saved: Swag.Error
    let value = catch count(null) into saved orelse 17
    Swag.require(value == 17 and not saved.isEmpty())
    let other = catch count("ready") into saved orelse 0
    Swag.require(other == 5 and saved.isEmpty())
}

/**
# Handling on Failure
'catch e as name { H }' runs the handler 'H' only when 'e' fails. 'name' is the
error inside 'H'.
A handler may finish normally when its result is unused.
When the result is read, the handler must leave the surrounding flow.

The block that follows a 'catch' operand is always its handler. To pass trailing
code to a macro under 'catch', write it as an explicit '#code' literal. In the
header of 'if', 'while', 'for', 'switch' or 'with', the '{' that follows a 'catch'
operand opens the statement body: give the handler parentheses there.
*/
func recordTrace(name: maybe string, out: *s32) fail
{
    deref out = cast(s32, (try count(name)))
}

#test
{
    var seen: s32 = -1

    catch recordTrace("swag", ref seen)
    {
        seen = -2
    }

    Swag.require(seen == 4)     // success: the handler does not run

    catch recordTrace(null, ref seen)
    {
        seen = -2
    }

    Swag.require(seen == -2)     // failure: the handler ran instead
}

/**
# Replacing a Failed Result
Write 'catch e orelse V' to supply 'V' when 'e' fails. 'V' converts to the result
type of 'e' and runs only on failure, so 'catch e as name orelse V' can read 'name'. The fallback can
be a non-null pointer or an explicit default such as zero or an empty record.

The fallback can also exit with 'return', 'break', 'continue' or 'fail'.
The same destinations, error binding and cleanup apply as in a catch handler
with that statement.

A successful nullable result stays nullable. Parenthesize the 'catch' expression
before writing a second 'orelse' to supply a value for a successful null.

When the result is not needed, write 'discard catch': success drops its result and
failure drops its error.
*/
func safeCount(name: maybe string)->u64
{
    return catch count(name) orelse 0
}

func countOrCode(name: maybe string)->u64
{
    let value = catch count(name) as e orelse return cast(u64, assume cast(MyError, e).code)
    return value
}

#test
{
    Swag.require(safeCount("hello") == 5)
    Swag.require(safeCount(null) == 0)
    Swag.require(countOrCode(null) == 7)

    var stored = 42
    let required = catch loadRequiredValue(null) orelse ref stored
    Swag.require(deref required == 42)

    discard catch count(null)
}

struct Settings
{
    width: s32    = 640
    title: string = "untitled"
}

func loadSettings(fileName: maybe string)->Settings fail
{
    if fileName == null
    {
        fail MyError{base: Swag.BaseError{"no settings file"}}
    }

    return Settings{width: 1024, title: fileName}
}

func findName(id: s32)->maybe string fail
{
    if id == 0
    {
        fail MyError{base: Swag.BaseError{"unknown id"}}
    }

    if id == 1
    {
        return null
    }

    return "first"
}

#test
{
    // The default of a struct is the one its field initializers give.
    let settings = catch loadSettings(null) orelse Settings{}
    Swag.require(settings.width == 640 and settings.title == "untitled")

    // Recover with null when no name is available after an error.
    let name = catch findName(0) orelse null
    Swag.require(name == null)

    let unknown = catch findName(0) orelse "unknown"
    Swag.require(unknown == "unknown")

    let anonymous = (catch findName(1) orelse "unknown") orelse "anonymous"
    Swag.require(anonymous == "anonymous")
}

/**
# Propagating Errors
'try' propagates the current error to the caller, so it belongs inside a
function that can itself return an error.
*/
func propagateCount(name: maybe string)->u64 fail
{
    return try count(name)
}

#test
{
    var errOutcome: Swag.Error
    let value = catch propagateCount("abc") into errOutcome orelse 0
    let err   = errOutcome.value()
    Swag.require(value == 3)
    Swag.require(err == null)
}

#test
{
    var errOutcome: Swag.Error
    discard catch propagateCount(null) into errOutcome
    let err = errOutcome.value()
    Swag.require(err != null)
    Swag.require(assume cast(MyError, err).code == 7)
}

/**
# Explicit Error Handling
Every call to a function declared with 'fail' needs 'try', 'catch', 'expect', or 'assume'.
Declaring the caller with 'fail' permits propagation, but does not make it implicit:
that takes '#[Swag.Propagate]', described below.
The compiler rejects a call that omits its error-management keyword.
*/
func explicitTryCount(name: maybe string)->u64 fail
{
    return try count(name)
}

#test
{
    var errOutcome: Swag.Error
    discard catch explicitTryCount(null) into errOutcome
    let err = errOutcome.value()
    Swag.require(err != null)
    Swag.require(assume cast(MyError, err).code == 7)
}

/**
# Error-Handling Blocks
'try', 'catch' (optionally with 'as e', 'into owner', or a handler), 'expect', and 'assume' can also guard
a whole block of code. Each fallible call inside the block still needs its own
keyword: use 'try' to pass its error to the enclosing block's handler.
*/
func blockTry(name0: maybe string, name1: maybe string)->u64 fail
{
    var total: u64 = 0
    try
    {
        total += try count(name0)
        total += try count(name1)
    }

    return total
}

func blockCatchCode()->s32
{
    var errOutcome: Swag.Error
    catch {
        discard try count("ok")
        discard try count(null)
    } into errOutcome

    let err = errOutcome.value() orelse return -1
    return assume cast(MyError, err).code
}

func blockCatchDismiss(name: maybe string)->u64
{
    catch
    {
        return try count(name)
    }

    return 99
}

#test
{
    var errOutcome: Swag.Error
    discard catch blockTry("ab", null) into errOutcome
    let err = errOutcome.value()
    Swag.require(err != null)
    Swag.require(assume cast(MyError, err).code == 7)
}

#test
{
    Swag.require(blockCatchCode() == 7)
    Swag.require(blockCatchDismiss("abcd") == 4)
    Swag.require(blockCatchDismiss(null) == 99)
}

/**
# Implicit Propagation
When nearly every call of a function propagates, a 'try' on each one tells the reader
nothing. '#[Swag.Propagate]' reads every unmarked fallible call of the function body
as 'try', so the only error keywords left are those that handle a failure differently:
'catch', 'expect', and 'assume'.

The function must be declared with 'fail'. An unmarked failure goes exactly where 'try'
would send it: out of the function, or to an enclosing error-handling block. A written
'try' changes nothing and is reported as a warning. The attribute is an implementation
choice, not part of the signature: callers handle the function's errors as usual.

It governs only the body it is written on. A function or a lambda declared inside that
body spells its own handling, and a macro or a mixin cannot carry it, because its body
belongs to the caller. An attribute block applies it to each function it holds; '#global'
cannot apply it to a whole file.

Use it for linear code where every step can fail and every failure ends the work:
setup code, scripts, test scenarios. Code that builds state by hand and must undo it on
failure reads better with each exit point spelled out.
*/
#[Swag.Propagate]
func implicitTotal(name0: maybe string, name1: maybe string)->u64 fail
{
    let first  = count(name0)
    let second = catch count(name1) orelse 0
    return first + second + count("ok")
}

#test
{
    let both = expect implicitTotal("ab", "cde")
    Swag.require(both == 7)
    let caught = expect implicitTotal("ab", null)
    Swag.require(caught == 4)

    var errOutcome: Swag.Error
    discard catch implicitTotal(null, "cde") into errOutcome
    let err = errOutcome.value()
    Swag.require(assume cast(MyError, err).code == 7)
}

/**
# Expect
'expect' returns the successful result or panics. This contract holds in every
build configuration, including release and code with safety guards disabled.
A panic hook may report the error or transfer control, but returning from the
hook terminates the process. Use 'expect' for an invariant, not for an ordinary
failure that the caller should recover from.

A failed function produces no result. 'try' propagates its error without
constructing a replacement, and 'expect' stops without one. Both accept result
types with no default, including non-null pointers. A successful nullable result
remains nullable: 'expect' checks success, not presence.

A 'catch' expression names its replacement with 'orelse' or uses a block handler
that leaves the surrounding flow. Both forms accept non-null results.

Inside '#test', write 'expect' when an error must stop the test. 'try' follows
the ordinary propagation rule and needs an enclosing error-handling block.
An inlined function keeps its own error propagation: 'try' in its body still
passes failures to the caller's handler.
*/
#test
{
    let value = expect count("swag")
    Swag.require(value == 4)
}

func loadRequiredValue(value: maybe *s32)->*s32 fail
    where result from value
{
    if let required = value
    {
        return required
    }

    fail MyError{base: Swag.BaseError{"value cannot be null"}}
}

#test
{
    var stored = 42
    let value = expect loadRequiredValue(ref stored)
    #assert(#typeof(value) == *s32)
    Swag.require(deref value == 42)
}

#test
{
    let value = expect count("swag")
    Swag.require(value == 4)
}

/**
# Assume
'assume expression' states that every propagated failure in the expression is
impossible under the caller's invariants. With '.Assume' safety enabled, a failure
panics and reports the original error. Without that safety, the caller performs no
error-state test and establishes no error-handling frame for the assumption.

Failure then violates the program's contract: there is no guaranteed continuation,
replacement value, or recoverable error. Use 'expect' when failure must terminate
reliably in every configuration. A failed function still produces no result;
'assume' does not make it initialize a default.

Like 'expect', 'assume' preserves the successful result's type, including non-null
pointers and types without a default. It does not unwrap a nullable success value;
write `unwrap assume operation()` when presence is also an invariant.
Nested 'catch' expressions keep handling their own failures normally.

For conversions, 'assume cast(T, value)' states the same invariant. Its checks use
'.Assume' for both type compatibility and presence. The same flag governs every
'assume', including casts inside a fallible expression.
*/
#test
{
    let value = assume count("swag")
    Swag.require(value == 4)
    var stored = 42
    let required = assume loadRequiredValue(ref stored)
    Swag.require(deref required == 42)
}

/**
# Defer on Error Paths
A plain 'defer' still runs when a function exits through 'fail', because
'fail' is an early return carrying an error value.
*/
func deferOnFail(name: maybe string, trace: *s32)->u64 fail
{
    defer deref trace += 1
    return try count(name)
}

#test
{
    var trace = 0
    var errOutcome: Swag.Error
    discard catch deferOnFail(null, ref trace) into errOutcome
    let err = errOutcome.value()
    Swag.require(err != null)
    Swag.require(trace == 1)
}
