#global if #os == Swag.TargetOs.Linux
#global public
#global namespace Debugger
#global #[Swag.StrictSafety]

// Returns whether the calling Linux thread is being traced.
//
// Reads TracerPid from `/proc/thread-self/status`. Linux can trace individual threads, so a
// trace attached only to another thread does not make this query true. Unavailable procfs or
// an unreadable/malformed status returns `false`. This query performs file I/O and allocation;
// it is not safe to call from a signal handler.
func isAttached()->bool
{
    let status = catch File.readAllText("/proc/thread-self/status") { return false }
    for line in Tokenize.splitLines(status.toString()) where Utf8.startsWith(line, "TracerPid:")
    {
        let tracer = catch StrConv.toU32(Latin1.trim(line[10 to])) { return false }
        return tracer != 0
    }

    return false
}

// Emits a breakpoint instruction on the calling thread.
//
// An attached debugger can resume execution after the trap. Without a tracer or a handler,
// Linux's default SIGTRAP action terminates the process. This call does not attach a debugger
// or test whether one is present; callers can use [[Core.Debugger.isAttached]] for that query.
func debugBreak()->void => Swag.breakpoint()

// Writes the exact bytes of `msg` to standard error, without adding a newline.
//
// Linux has no debugger output window; the diagnostic is visible even without an attached
// debugger. Interrupted writes are retried. A failed or closed destination discards the
// unwritten suffix without raising an error or changing the process's SIGPIPE disposition.
// Concurrent callers can interleave their output. This call does not allocate.
func log(msg: string)
{
    if msg.count == 0
    {
        return
    }

    let previousError = Linux.errno()
    defer Linux.errno(previousError)
    var signals: BrokenPipeGuard
    if signals.begin() != 0
    {
        return
    }

    var offset = 0_u64
    while offset < msg.count
    {
        let written = writeBytes(msg[offset until offset + Math.min(msg.count - offset, 0x7FFFF000_u64)])
        if written > 0
        {
            offset += cast(u64, written)
            continue
        }

        let error = Linux.errno()
        if written < 0 and error == Linux.EINTR
        {
            continue
        }

        if written < 0
        {
            signals.discardBrokenPipe(error)
        }

        return
    }
}

// Writes the start of `bytes` to the standard error, and gives the native result.
private func writeBytes(bytes: [..] const u8)->s64
{
    #[Swag.Trusted("The system reads no more than the bytes of the slice")]
    {
        return Linux.write(2, bytes.buffer, bytes.count)
    }
}
