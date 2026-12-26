#global if #os == Swag.TargetOs.Linux
#global #[Swag.StrictSafety, Swag.NeverLocks]

// Keeps SIGPIPE from ending the process while the calling thread writes to a pipe whose reader may
// be gone, without changing how the process handles the signal.
#[Swag.NoCopy]
internal struct BrokenPipeGuard
{
    private
    {
        signals:        Linux.sigset_t     // SIGPIPE alone.
        previous:       Linux.sigset_t     // Mask to restore.
        alreadyPending: bool     // Whether a SIGPIPE was waiting before this guard.
        active:         bool
    }
}

internal impl BrokenPipeGuard
{
    // Blocks SIGPIPE on this thread until the guard leaves scope, and returns zero or an `errno` value.
    #[Swag.Trusted("The system reads and writes the sets of this guard and one of this function")]
    mtd begin()->s32
    {
        if Linux.sigemptyset(ref .signals) != 0 or Linux.sigaddset(ref .signals, Linux.SIGPIPE) != 0
        {
            return Linux.errno()
        }

        let error = Linux.pthread_sigmask(Linux.SIG_BLOCK, ref .signals, ref .previous)
        if error != 0
        {
            return error
        }

        .active = true
        var pending: Linux.sigset_t
        if Linux.sigpending(ref pending) != 0
        {
            return Linux.errno()
        }

        .alreadyPending = Linux.sigismember(ref pending, Linux.SIGPIPE) == 1
        return 0
    }

    // Consumes the SIGPIPE that a write failing with `error` raised, unless one was already waiting.
    mtd discardBrokenPipe(error: s32)
    {
        if error == Linux.EPIPE and not .alreadyPending
        {
            var noWait: Linux.timespec
            #[Swag.Trusted("The system reads the set of this guard and one time")]
            {
                while Linux.sigtimedwait(ref .signals, null, ref noWait) < 0 and Linux.errno() == Linux.EINTR {}
            }
        }
    }

    mtd opDrop()
    {
        if .active
        {
            #[Swag.Trusted("The system reads the set of this guard")]
            {
                discard Linux.pthread_sigmask(Linux.SIG_SETMASK, ref .previous, null)
            }
        }
    }
}
