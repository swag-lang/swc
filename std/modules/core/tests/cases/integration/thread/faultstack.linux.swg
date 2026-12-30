#global #[Swag.StrictSafety]
#global if #os == Swag.TargetOs.Linux
#global private

using Threading

private struct SignalStack
{
    address: u64
    flags:   s32
    size:    u64
}

#[Swag.Foreign(module: "libc.so.6", link: "c", callconv: .C)]
private func sigaltstack(stack: maybe *const SignalStack, previous: maybe *SignalStack)->s32

// The handler of the program only speaks for a thread that has this stack.
#test
{
    // The compiler handles the faults of the tests that it runs itself.
    if Swag.jit()
    {
        return
    }

    var stacks:  [2] SignalStack
    var threads: [2] Thread
    for ref thread, i in threads
    {
        expect thread.init(func||(self)
        {
            #[Swag.Trusted("The thread was given the address of one of the stacks, which outlives it, and the call fills it")]
            {
                Swag.require(sigaltstack(null, cast(*SignalStack, unwrap self.userParam)) == 0)
            }
        },
                           ref stacks[i])
        expect thread.start()
        thread.wait()
    }

    for ref stack in stacks
    {
        Swag.require(stack.flags == 0 and stack.size == 65536)
    }

    // The second thread takes the one of the first.
    Swag.require(stacks[0].address == stacks[1].address)
}
