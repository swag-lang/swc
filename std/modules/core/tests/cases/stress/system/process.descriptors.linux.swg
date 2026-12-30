#global #[Swag.StrictSafety]
#global if #os == Swag.TargetOs.Linux
#global private

func openDescriptorCount()->u32
{
    var directory: maybe *void
    #[Swag.Trusted("A literal ends with a zero byte and lasts as long as the program")]
    {
        directory = Linux.opendir("/proc/self/fd".buffer)
    }

    Swag.require(directory != null)
    defer
    {
        #[Swag.Trusted("The directory is the one that opendir gave")]
        {
            discard Linux.closedir(unwrap directory)
        }
    }

    var count = 0_u32
    for
    {
        var entry: maybe *Linux.dirent
        #[Swag.Trusted("The directory is open until the closedir above runs")]
        {
            entry = Linux.readdir(directory)
        }

        if not entry
        {
            break
        }

        count += 1
    }

    return count
}

func checkProcessDescriptorLifetime()
{
    var warmup = expect Env.runProcess("/bin/true")
    warmup.close()
    let before = openDescriptorCount()

    for _ in 64
    {
        var process = expect Env.runProcess(Env.StartInfo{fileName: "/bin/true", standardInput: .Pipe,
                                                          standardOutput: .Pipe, standardError: .Pipe})
        Swag.require(process.exitCode() == 0)
        process.close()

        var outcome: Swag.Error
        discard catch Env.startProcess(Env.StartInfo{fileName: "/swag-missing-process", standardInput: .Pipe,
                                                     standardOutput: .Pipe, standardError: .Pipe}) into outcome
        Swag.require(outcome.value() is Errors.FileNotFoundError)
    }

    Swag.require(openDescriptorCount() == before)
}

#premain
{
    if Env.hasArgument("--swag-process-descriptor-peer")
    {
        checkProcessDescriptorLifetime()
        Env.exit(37)
    }
}

// A process of its own counts its descriptors: no other test opens some there.
//
// The process is this executable. In the JIT the path of the program is not one of an executable, and nothing can start it.
#[Swag.TestTag("native.only")]
#test
{
    let process = expect Env.runProcess(Env.StartInfo{fileName: Env.executablePath(),
                                                      arguments: ["--swag-process-descriptor-peer"],
                                                      standardOutput: .Pipe, standardError: .Pipe})
    Swag.require(process.exitCode() == 37, String.from(process.standardError()).toString())
}
