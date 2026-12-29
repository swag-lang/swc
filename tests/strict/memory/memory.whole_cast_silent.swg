#global #[Swag.StrictSafety]
#global internal

using Core

// What a cast finds from a part of a struct ends without a word of the signature.

struct SilentPoint { x, y: s32 }

#[Swag.DynCast]
struct SilentPart
{
    x: s32
}

struct SilentFirst
{
    using part: SilentPart
    names:      Array!{SilentPoint}
}

struct SilentLater
{
    names:      Array!{SilentPoint}
    using part: SilentPart
}

func clearsSilently(part: *SilentPart)
{
    let whole = assume cast(*SilentFirst, part)
    whole.names.clear()     // swc-expected-error {{strict_err_missing_clause}}
}

// The part does not own what ends.
func clearsWrongly(part: *SilentPart)
    where ends part
{
    let whole = catch cast(*SilentLater, part)
    {
        return
    }
    whole.names.clear()     // swc-expected-error {{strict_err_missing_clause}}
}

// These two show what ends, so that the end is not only the matter of the two functions.
func firstNames(whole: *SilentFirst)->[..] SilentPoint
    where result from whole
{
    return whole.names.toSlice()
}

func laterNames(whole: *SilentLater)->[..] SilentPoint
    where result from whole
{
    return whole.names.toSlice()
}
