#global #[Swag.StrictSafety, Swag.NeverLocks]

namespace Swag
{
    // What [[catchPanic]] reports about the call it made.
    public struct CaughtPanic
    {
        public
        {
            raised: bool     // Whether the call panicked
            loc:    SourceCodeLocation     // Where the panic was raised
        }

        length: u32
        buffer: [256] u8
    }

    public impl CaughtPanic
    {
        // Returns the panic message, cut to at most 256 bytes without splitting a character.
        //
        // The text borrows this result's storage. It is empty when the call did not panic.
        mtd const message()->string
            where result from .buffer
        {
            return cast(string, .buffer[until .length])
        }
    }

    internal impl CaughtPanic
    {
        mtd __captureMessage(message: maybe string)
        {
            let text = __clipPanicText(message, .buffer.count)
            for byte, index in cast([..] const u8, text)
            {
                .buffer[index] = byte
            }

            .length = cast(u32, text.count)
        }
    }
}

// Returns the first `maxCount` bytes of `text`, or fewer: a cut never splits a UTF-8 sequence, it
// ends before the lead byte of a character that does not fit whole.
internal func __clipPanicText(text: maybe string, maxCount: u64)->string
    where result from text
{
    if not text
    {
        return ""
    }

    var count = Swag.min(text.count, maxCount)
    if count < text.count
    {
        while count and (text[count] & 0xC0) == 0x80
        {
            count -= 1
        }
    }

    return text[until count]
}

// The text of a failure raised without a message of its own.
func __defaultPanicText(kind: ExceptionKind)->string
{
    switch kind
    {
    case .Assert: return "assertion does not hold"
    case .Safety: return "runtime safety contract does not hold"
    case .Check:  return "check does not hold"
    default:      return "runtime error"
    }
}
