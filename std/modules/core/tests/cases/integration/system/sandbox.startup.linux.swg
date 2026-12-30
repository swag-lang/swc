#global #[Swag.StrictSafety]
#global if #os == Swag.TargetOs.Linux
#global private

const SandboxStartupPeerArg    = "--swag-sandbox-startup-peer"
const SandboxStartupOutsideArg = "--swag-sandbox-outside="

#init
{
    if Env.hasArgument(SandboxStartupPeerArg)
    {
        Swag.require(Env.isSandboxed(), "Core must arm the sandbox before another init hook")
    }
}

#premain
{
    if Env.hasArgument(SandboxStartupPeerArg)
    {
        var outside = ""
        for argument in Env.arguments() where argument.count > SandboxStartupOutsideArg.count and
                                              argument[0 until SandboxStartupOutsideArg.count] == SandboxStartupOutsideArg
        {
            outside = argument[SandboxStartupOutsideArg.count until argument.count]
        }

        Swag.require(outside.count != 0)
        Swag.require(Env.isSandboxed())
        Swag.require(Env.sandboxRoot() == Path.combine(outside, "root").toString())

        requireError(try File.writeAllText(Path.combine(outside, "marker"), "escaped"), Errors.SandboxError)
        Env.exit(37)
    }
}

#[Swag.TestTag("integration.sandbox")]
#test
{
    Swag.require(not Swag.jit(), "run sandbox startup with --no-test-jit")
    const Template = "/tmp/swag-sandbox-startup-outside-XXXXXX"
    var temporary: [128] u8
    for byte, index in Template
    {
        temporary[index] = byte
    }

    var created: maybe [*] u8
    #[Swag.Trusted("The template ends with a zero byte and has the room that mkdtemp writes")]
    {
        created = Linux.mkdtemp(temporary.buffer)
    }

    Swag.require(created == temporary.buffer)
    var outside: string
    #[Swag.Trusted("The text that mkdtemp left in the buffer ends with a zero byte, and the buffer outlives the string")]
    {
        outside = cast(string, cast(cstring, temporary.buffer))
    }

    let root   = Path.combine(outside, "root")
    let marker = Path.combine(outside, "marker")
    defer
    {
        #[Swag.Trusted("The template ends with a zero byte and has the room that mkdtemp writes")]
        {
            discard Linux.unlinkat(Linux.AT_FDCWD, temporary.buffer, Linux.AT_REMOVEDIR)
        }
    }

    defer
    {
        #[Swag.Trusted("The path is a String, which ends with a zero byte and lives through the call")]
        {
            discard Linux.unlinkat(Linux.AT_FDCWD, marker.storage(), 0)
        }
    }

    defer
    {
        #[Swag.Trusted("The path is a String, which ends with a zero byte and lives through the call")]
        {
            discard Linux.unlinkat(Linux.AT_FDCWD, root.storage(), Linux.AT_REMOVEDIR)
        }
    }

    let sandboxArg = Format.toString("swag.sandbox=%", root)
    let outsideArg = Format.toString("--swag-sandbox-outside=%", outside)
    let arguments  = [SandboxStartupPeerArg, sandboxArg.toString(), outsideArg.toString()]
    let process    = expect Env.runProcess(Env.StartInfo{fileName: Env.executablePath(), arguments: arguments,
                                                         standardOutput: .Pipe, standardError: .Pipe})
    Swag.require(process.exitCode() == 37, String.from(process.standardError()).toString())
    var escaped: s32
    #[Swag.Trusted("The path is a String, which ends with a zero byte and lives through the call")]
    {
        escaped = Linux.openat(Linux.AT_FDCWD, marker.storage(), Linux.O_RDONLY, 0)
    }

    if escaped >= 0
    {
        #[Swag.Trusted("The call takes only numbers")]
        {
            discard Linux.close(escaped)
        }
    }

    Swag.require(escaped < 0 and Linux.errno() == Linux.ENOENT)
}
