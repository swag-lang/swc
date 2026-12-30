#global #[Swag.StrictSafety]
#global if #os == Swag.TargetOs.Linux
#global private

// Owns temporary standard-error redirection only within this isolated diagnostic test.
#[Swag.TestTag("integration.debugger.logging")]
#test
{
    var descriptors: [2]s32
    var opened:      s32
    #[Swag.Trusted("The array has the two descriptors that pipe2 writes")]
    {
        opened = Linux.pipe2(descriptors, Linux.O_CLOEXEC | Linux.O_NONBLOCK)
    }

    Swag.require(opened == 0)
    defer
    {
        #[Swag.Trusted("The call takes only numbers")]
        {
            discard Linux.close(descriptors[0])
        }
    }

    defer
    {
        #[Swag.Trusted("The call takes only numbers")]
        {
            discard Linux.close(descriptors[1])
        }
    }

    var saved: s32
    #[Swag.Trusted("The call takes only numbers")]
    {
        saved = Linux.fcntl(2, Linux.F_DUPFD_CLOEXEC, 0_s32)
    }

    Swag.require(saved >= 0)
    defer
    {
        #[Swag.Trusted("The call takes only numbers")]
        {
            discard Linux.close(saved)
        }
    }

    defer
    {
        #[Swag.Trusted("The call takes only numbers")]
        {
            discard Linux.dup2(saved, 2)
        }
    }

    var redirected: s32
    #[Swag.Trusted("The call takes only numbers")]
    {
        redirected = Linux.dup2(descriptors[1], 2)
    }

    Swag.require(redirected == 2)
    const Text = "diagnostic-é\0tail-ignored"
    Debugger.log(Text[until Text.count - 8])
    Debugger.log("")
    var restored: s32
    #[Swag.Trusted("The call takes only numbers")]
    {
        restored = Linux.dup2(saved, 2)
    }

    Swag.require(restored == 2)
    var bytes: [64]u8
    var read:  s64
    #[Swag.Trusted("The array has the count of bytes that read may write")]
    {
        read = Linux.read(descriptors[0], ref bytes, bytes.count)
    }

    Swag.require(read == cast(s64, Text.count - 8))
    Swag.require(cast(string, bytes[until cast(u64, read)]) == Text[until Text.count - 8])
}

// A diagnostic sent to a closed reader cannot terminate the process with SIGPIPE.
#[Swag.TestTag("integration.debugger.logging")]
#test
{
    var descriptors: [2]s32
    var opened:      s32
    #[Swag.Trusted("The array has the two descriptors that pipe2 writes")]
    {
        opened = Linux.pipe2(descriptors, Linux.O_CLOEXEC | Linux.O_NONBLOCK)
    }

    Swag.require(opened == 0)
    #[Swag.Trusted("The call takes only numbers")]
    {
        discard Linux.close(descriptors[0])
    }

    defer
    {
        #[Swag.Trusted("The call takes only numbers")]
        {
            discard Linux.close(descriptors[1])
        }
    }

    var saved: s32
    #[Swag.Trusted("The call takes only numbers")]
    {
        saved = Linux.fcntl(2, Linux.F_DUPFD_CLOEXEC, 0_s32)
    }

    Swag.require(saved >= 0)
    defer
    {
        #[Swag.Trusted("The call takes only numbers")]
        {
            discard Linux.close(saved)
        }
    }

    defer
    {
        #[Swag.Trusted("The call takes only numbers")]
        {
            discard Linux.dup2(saved, 2)
        }
    }

    var before, after: Linux.sigset_t
    var queried:       s32
    #[Swag.Trusted("The call fills a local of the type that it expects")]
    {
        queried = Linux.pthread_sigmask(Linux.SIG_BLOCK, null, ref before)
    }

    Swag.require(queried == 0)
    var redirected: s32
    #[Swag.Trusted("The call takes only numbers")]
    {
        redirected = Linux.dup2(descriptors[1], 2)
    }

    Swag.require(redirected == 2)
    Linux.errno(Linux.EINVAL)
    Debugger.log("closed reader")
    let error = Linux.errno()
    var restored: s32
    #[Swag.Trusted("The call takes only numbers")]
    {
        restored = Linux.dup2(saved, 2)
    }

    Swag.require(restored == 2 and error == Linux.EINVAL)
    var queriedAfter: s32
    #[Swag.Trusted("The call fills a local of the type that it expects")]
    {
        queriedAfter = Linux.pthread_sigmask(Linux.SIG_BLOCK, null, ref after)
    }

    Swag.require(queriedAfter == 0)
    #[Swag.Trusted("The call reads two local signal sets")]
    {
        Swag.require(Linux.sigismember(ref before, Linux.SIGPIPE) == Linux.sigismember(ref after, Linux.SIGPIPE))
    }
}
