#global #[Swag.StrictSafety]
#global if #os == Swag.TargetOs.Linux
#global private

// A link keeps the same name and stat data while its target file is atomically replaced.
#[Swag.TestTag("integration.filesystem")]
#test
{
    let target      = CoreTests.makeFilesystemTestPath("core_version_target.tmp")
    let link        = CoreTests.makeFilesystemTestPath("core_version_link.tmp")
    let replacement = CoreTests.makeFilesystemTestPath("core_version_link_replacement.tmp")
    defer discard catch File.delete(target)
    defer discard catch File.delete(link)
    defer discard catch File.delete(replacement)

    discard expect File.writeAllText(target, "source")
    let nativeTarget = expect Path.nativePath(target)
    let nativeLink   = expect Path.nativePath(link)
    var linked: s32
    #[Swag.Trusted("The path is a String, which ends with a zero byte and lives through the call")]
    {
        linked = Linux.symlinkat(nativeTarget.storage(), Linux.AT_FDCWD, nativeLink.storage())
    }

    Swag.require(linked == 0)

    let original = expect File.version(link)
    Swag.require(original.sameVersion(expect File.version(target)))
    var source = expect File.openReadRegular(link)
    Swag.require(original.sameVersion(expect source.version()))
    discard expect File.writeAllText(replacement, "second")
    expect File.move(target, replacement)
    let replaced = expect File.version(link)
    Swag.require(replaced.sameVersion(expect File.version(target)))
    Swag.require(replaced.size() == original.size() and not replaced.sameFile(original))
    Swag.require(original.sameFile(expect source.version()))
}

// An open read end of a pipe cannot be reopened as a regular file, even through a symbolic link.
#[Swag.TestTag("integration.filesystem")]
#test
{
    var pipe: [2] s32
    #[Swag.Trusted("The array has the two descriptors that pipe2 writes")]
    {
        Swag.require(Linux.pipe2(pipe.buffer, Linux.O_CLOEXEC) == 0)
    }

    defer
    {
        #[Swag.Trusted("The call takes only numbers")]
        {
            discard Linux.close(pipe[0])
        }
    }

    defer
    {
        #[Swag.Trusted("The call takes only numbers")]
        {
            discard Linux.close(pipe[1])
        }
    }

    let path = Format.toString("/proc/self/fd/%", pipe[0])
    requireError(try File.openReadRegular(path), Errors.BadParameterError)
}
