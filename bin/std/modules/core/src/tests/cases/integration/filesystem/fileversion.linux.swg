#global if #command == Swag.CompilerCommand.Test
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
    let linked       = Linux.symlinkat(nativeTarget.storage(), Linux.AT_FDCWD, nativeLink.storage())
    Swag.require(linked == 0)

    let original = expect File.version(link)
    Swag.require(original.sameVersion(expect File.version(target)))
    discard expect File.writeAllText(replacement, "second")
    expect File.move(target, replacement)
    let replaced = expect File.version(link)
    Swag.require(replaced.sameVersion(expect File.version(target)))
    Swag.require(replaced.size() == original.size() and not replaced.sameFile(original))
}
