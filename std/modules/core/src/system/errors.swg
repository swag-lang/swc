#global public
#global namespace Errors
#global #[Swag.StrictSafety, Swag.NeverLocks]

using Swag

// Reports input that does not follow the expected format.
struct InvalidFormatError
{
    public using base: Swag.BaseError     // Embedded base state.
}

// Reports input that uses a format or a feature this implementation does not support.
struct UnsupportedFormatError
{
    public using base: Swag.BaseError     // Embedded base state.
}

// Reports an argument outside what an operation accepts.
struct BadParameterError
{
    public using base: Swag.BaseError     // Embedded base state.
}

// Reports malformed text, with the position where parsing stopped when it is known.
struct SyntaxError
{
    public
    {
        using base: Swag.BaseError     // Embedded base state.
        line, col:  u64     // One-based line and column, or zero when unknown.
        seek:       u64     // Byte offset in the parsed text, when known.
    }
}

// Reports a value or a size beyond what can be represented or what a limit allows.
struct OverflowError
{
    public using base: Swag.BaseError     // Embedded base state.
}

// Reports text that ends before a complete value could be parsed.
struct ParseIncompleteError
{
    public using base: Swag.BaseError     // Embedded base state.
}

// Reports a value that cannot be serialized or deserialized.
struct SerializationError
{
    public
    {
        using base: Swag.BaseError     // Embedded base state.
        field:      TypeValue          // Field being processed, when the error concerns one.
    }
}

// Reports a file or directory that does not exist.
//
// Callers can branch on this portable type. `nativeErrorID` retains the original host code for
// diagnostics; zero means Core produced the error without an operating-system failure.
struct FileNotFoundError
{
    public
    {
        using base:    Swag.BaseError     // Embedded base state.
        fileName:      maybe string       // Path that was not found, when known.
        nativeErrorID: u64     // Host error code, or zero for a Core-generated failure.
    }
}

// Reports a path that the operating system rejects as a file name.
//
// `nativeErrorID` retains a host rejection for diagnostics, or zero when Core rejected the
// name before calling the operating system.
struct InvalidFileNameError
{
    public
    {
        using base:    Swag.BaseError     // Embedded base state.
        fileName:      maybe string       // Rejected path, when known.
        nativeErrorID: u64     // Host error code, or zero for a lexical rejection.
    }
}

// Represents an operation refused because it would leave the sandbox.
struct SandboxError
{
    public
    {
        using base: Swag.BaseError     // Embedded base state.
        path:       maybe string       // Path the refused operation targeted.
    }
}

// Reports stored data whose version the reader does not support.
struct InvalidVersion
{
    public
    {
        wantedVersion: u32     // Version the reader supports.
        foundVersion:  u32     // Version found in the data.
    }
}

// Returns the text an error value carries, so a report can print what failed.
//
// `err` is the value a `catch` binds. The text is read from the [[Swag.BaseError]] a standard
// error embeds as its first field; an error type without one, or with an empty message,
// answers with its type name instead, so the result is always printable. A `null` error
// answers with an empty string.
//
// The returned view does not retain the error. Copy it into [[Core.String]] before its
// catch scope ends, or retain the typed error with [[Swag.Error]] and inspect a later capture.
func message(err: maybe any)->string
{
    if err == null
    {
        return ""
    }

    var type = Reflection.resolveAliases(Swag.kindOf(err))
    let name = type.name orelse ""

    // Walk the leading embedded structs: the base of an error family sits at offset zero,
    // however deep the derivation goes.
    while Reflection.isStruct(type)
    {
        if type == Swag.BaseError
        {
            #[Swag.Trusted("The type of the value, or of what starts it, is 'BaseError'")]
            {
                let base = cast(*const Swag.BaseError, err.buffer)
                let text = base.message orelse ""
                return text.count ? text : name
            }
        }

        let structType = assume cast(*const Swag.TypeInfoStruct, type)
        let fields     = structType.fields
        if fields.count == 0 or fields![0].offset != 0
        {
            break
        }

        let fieldType = fields![0].pointedType()
        if fieldType == null
        {
            break
        }

        type = fieldType
    }

    return name
}

// Returns a copy of `str` that an error value can keep after the current scope ends.
//
// A copy made while evaluating a `catch` or `expect` operand belongs to that operation. If it
// fails, the raised error retains the copy until its last capture or transport owner leaves.
// A successful operation keeps its copies in the enclosing operation's storage; outside a
// handled operation, they remain in the context's error allocator until it is released.
// Copies made before an unrelated handled operation are not consumed by its failure.
//
// A plain view published by an operation that then fails borrows that error's lifetime. Copy
// it into [[Core.String]] to keep it independently. A null `str` returns null.
func mkString(str: maybe string)->maybe string
    where result from nothing
    where never locks
{
    if str == null
    {
        return null
    }

    if not str.count
    {
        return ""
    }

    // A foreign thread can copy a message before its first 'fail' initializes error storage.
    let context = Swag.getContext()
    if not context.errorAllocator.capacity
    {
        const Capacity = #run Swag.compiler().getBuildCfg()!.errorAllocatorCapacity
        context.errorAllocator.setCapacity(Capacity, unwrap context.allocator)
    }

    #[Swag.Trusted("The allocator gives this count of bytes, which the copy fills. The text lives as the comment of this function says")]
    {
        let count     = str.count
        let allocator = Swag.makeInterface(ref context.errorAllocator, Swag.ScratchAllocator, Swag.IAllocator)
        var request: Swag.AllocatorRequest
        request.size = count
        allocator.alloc(ref request)
        let ptr = cast(maybe [*] u8, request.address)
        if not ptr
        {
            return null
        }

        Swag.memcpy(ptr, str.buffer, count)
        return Swag.makeString(ptr, count)
    }
}
