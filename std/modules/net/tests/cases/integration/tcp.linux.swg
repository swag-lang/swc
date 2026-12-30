#global if #os == Swag.TargetOs.Linux
#global private
#global #[Swag.StrictSafety]

using Core

// The flags of a descriptor, or -1 once it is closed.
private func descriptorFlags(descriptor: s32)->s32
{
    #[Swag.Trusted("'F_GETFD' receives a number and reads no memory of the program")]
    {
        return Linux.fcntl(descriptor, Linux.F_GETFD)
    }
}

// Returns whether a `SIGPIPE` waits for this thread.
private func isSigPipePending()->bool
{
    var pending: Linux.sigset_t
    #[Swag.Trusted("The set is a local value, which the first call fills and the second reads")]
    {
        Swag.require(Linux.sigpending(ref pending) == 0)
        return Linux.sigismember(ref pending, Linux.SIGPIPE) != 0
    }
}

#[Swag.TestTag("integration.network")]
#test
{
    var listener = expect TcpListener.listen({address: [127, 0, 0, 1], port: 0})
    let endpoint = expect listener.localEndpoint()
    Swag.require(endpoint.address == [127, 0, 0, 1])
    let listening = cast(s32, listener.handle)
    Swag.require(descriptorFlags(listening) & Linux.FD_CLOEXEC != 0)

    var client   = expect TcpStream.connect(endpoint)
    var accepted = -1_s32
    scope
    {
        var server = expect listener.accept()
        accepted = cast(s32, server.handle)
        Swag.require(descriptorFlags(accepted) & Linux.FD_CLOEXEC != 0)
        Swag.require(descriptorFlags(cast(s32, client.handle)) & Linux.FD_CLOEXEC != 0)
    }

    Swag.require(descriptorFlags(accepted) == -1 and Linux.errno() == Linux.EBADF)
    var byte: [1] u8
    Swag.require(expect client.read(byte) == 0)
    let connected = cast(s32, client.handle)
    client.close()
    client.close()
    Swag.require(descriptorFlags(connected) == -1 and Linux.errno() == Linux.EBADF)
    listener.close()
    Swag.require(descriptorFlags(listening) == -1 and Linux.errno() == Linux.EBADF)
}

#[Swag.TestTag("integration.network")]
#test
{
    var listener = expect TcpListener.listen({address: [127, 0, 0, 1], port: 0})
    let endpoint = expect listener.localEndpoint()
    requireError(try TcpListener.listen(endpoint), NetworkError)

    for backlog in [0, -1]
    {
        requireError(try TcpListener.listen(endpoint, backlog), Errors.BadParameterError)
    }

    // Failed binds and validation leave the existing listener usable.
    var client = expect TcpStream.connect(endpoint)
    var server = expect listener.accept()
    Swag.require(client.isOpen() and server.isOpen())
    var empty: TcpStream
    empty.close()
    Swag.require(not empty.isOpen())
}

#[Swag.TestTag("integration.network")]
#test
{
    var listener = expect TcpListener.listen({address: [127, 0, 0, 1], port: 0})
    var client   = expect TcpStream.connect(expect listener.localEndpoint())
    var server   = expect listener.accept()
    Swag.require(server.isOpen())

    // Block SIGPIPE on this thread to observe generation without risking process termination.
    var mask, previous: Linux.sigset_t
    #[Swag.Trusted("The two masks are local values, which these calls fill and read")]
    {
        Swag.require(Linux.sigemptyset(ref mask) == 0)
        Swag.require(Linux.sigaddset(ref mask, Linux.SIGPIPE) == 0)
        Swag.require(Linux.pthread_sigmask(Linux.SIG_BLOCK, ref mask, ref previous) == 0)
    }

    defer
    {
        var immediate: Linux.timespec
        #[Swag.Trusted("The masks and the time limit are local values, and no place receives the information of a signal")]
        {
            discard Linux.sigtimedwait(ref mask, null, ref immediate)
            discard Linux.pthread_sigmask(Linux.SIG_SETMASK, ref previous, null)
        }
    }

    Swag.require(not isSigPipePending())
    expect client.shutdownWrite()
    var error: Swag.Error
    discard catch client.write(cast([..] const u8, "closed")) into error
    Swag.require(error.value() is NetworkError)
    if error.value() is NetworkError as networkError
    {
        Swag.require(networkError.code == Linux.EPIPE)
    }

    Swag.require(not isSigPipePending())
}

#[Swag.TestTag("integration.network")]
#test
{
    #[Swag.Trusted("The paths end with a zero, the directory is open until the 'defer' closes it, and an entry is read before the next 'readdir'")]
    func sockets()->Array!{String}
    {
        let directory = unwrap Linux.opendir("/proc/self/fd".buffer)
        defer discard Linux.closedir(directory)
        let descriptor = Linux.dirfd(directory)
        Swag.require(descriptor >= 0)
        var result: Array!{String}
        for
        {
            Linux.errno(0)
            let entry = Linux.readdir(directory)
            if not entry
            {
                Swag.require(Linux.errno() == 0)
                break
            }

            var buffer: [256] u8
            let count = Linux.readlinkat(descriptor, ref entry.d_name[0], ref buffer[0], buffer.count)
            if count < 8
            {
                continue
            }

            let target = cast(string, buffer[until cast(u64, count)])
            if target[until 8] == "socket:["
            {
                result.add(Format.toString("%:%", cast(string, cast(cstring, ref entry.d_name[0])), target))
            }
        }

        result.sort()
        return result
    }

    var listener = expect TcpListener.listen({address: [127, 0, 0, 1], port: 0})
    let occupied = expect listener.localEndpoint()
    var closed   = expect TcpListener.listen({address: [127, 0, 0, 1], port: 0})
    let refused  = expect closed.localEndpoint()
    closed.close()

    func failAcquisition(occupied, refused: Endpoint)
    {
        var bindError, connectError: Swag.Error
        discard catch TcpListener.listen(occupied) into bindError
        discard catch TcpStream.connect(refused) into connectError
        Swag.require(bindError.value() is NetworkError and connectError.value() is NetworkError)
        if bindError.value() is NetworkError as error
        {
            Swag.require(error.code == Linux.EADDRINUSE)
        }

        if connectError.value() is NetworkError as error
        {
            Swag.require(error.code == Linux.ECONNREFUSED)
        }
    }

    failAcquisition(occupied, refused)
    let before = sockets()
    for _ in 16
    {
        failAcquisition(occupied, refused)
    }

    let after = sockets()
    Swag.require(before.count == after.count)
    for index in before.count
    {
        Swag.require(before[index] == after[index])
    }
}

#[Swag.TestTag("integration.network")]
#test
{
    var listener      = expect TcpListener.listen({address: [127, 0, 0, 1], port: 0})
    let endpoint      = expect listener.localEndpoint()
    var closed        = expect TcpStream.connect(endpoint)
    var closedPeer    = expect listener.accept()
    let retiredHandle = cast(s32, closed.handle)
    closed.close()

    var replacement        = expect TcpStream.connect(endpoint)
    let replacementHandle  = cast(s32, replacement.handle)
    var duplicateInstalled = false
    defer
    {
        if duplicateInstalled
        {
            #[Swag.Trusted("'close' receives the number of the descriptor that 'dup2' made here")]
            {
                discard Linux.close(retiredHandle)
            }
        }
    }

    if replacementHandle != retiredHandle
    {
        #[Swag.Trusted("'dup2' receives two numbers of descriptors, and the retired one is no longer owned by a socket")]
        {
            Swag.require(Linux.dup2(replacementHandle, retiredHandle) == retiredHandle)
        }

        duplicateInstalled = true
    }

    var replacementPeer = expect listener.accept()
    let reply = cast([..] const u8, "x")
    Swag.require(expect replacementPeer.write(reply) == reply.count)
    var received: [1] u8
    requireError(try closed.read(received), Errors.BadParameterError)
    Swag.require(expect replacement.read(received) == 1 and received[0] == 'x')
}
