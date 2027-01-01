#global private

struct ThreadNameResult
{
    accepted: bool
    tooLong:  bool
}

#[Swag.CallingConvention(.C)]
func nameThread(param: maybe *void)->u32
{
    let result = cast(*ThreadNameResult, unwrap param)
    result.accepted = Swag.setCurrentThreadName("123456789012345")
    result.tooLong  = Swag.setCurrentThreadName("1234567890123456")
    return 0
}

// Invalid names never reach the host, including during compile-time execution.
#test
{
    Swag.require(not Swag.setCurrentThreadName(""))
    Swag.require(not Swag.setCurrentThreadName("bad\0name"))
}

// Linux accepts at most 15 bytes; use a separate thread so the runner keeps its name.
#test
{
    if Swag.jit()
    {
        return
    }

    #static if #os == Swag.TargetOs.Linux
    {
        var result: ThreadNameResult
        Swag.testRunThread(ref nameThread, ref result)
        Swag.require(result.accepted and not result.tooLong)
    }
}
