#global if #command == Swag.CompilerCommand.Test
#global private

// Size changes revise one file; an atomic replacement creates a different file of the same size.
#test
{
    let fileName    = CoreTests.makeFilesystemTestPath("core_file_version.tmp")
    let replacement = CoreTests.makeFilesystemTestPath("core_file_version_replacement.tmp")
    defer discard catch File.delete(fileName)
    defer discard catch File.delete(replacement)

    discard expect File.writeAllText(fileName, "one")
    let original = expect File.version(fileName)
    let again    = expect File.version(fileName)
    Swag.require(original.size() == 3 and original.sameVersion(again))
    Swag.require(not original.token().isEmpty() and original.token() == again.token())

    discard expect File.writeAllText(fileName, "longer")
    let edited = expect File.version(fileName)
    Swag.require(edited.size() == 6 and original.sameFile(edited) and not original.sameVersion(edited))

    discard expect File.writeAllText(replacement, "longer")
    expect File.move(fileName, replacement)
    let replaced = expect File.version(fileName)
    Swag.require(replaced.size() == edited.size() and not edited.sameFile(replaced))
    Swag.require(replaced.token() != edited.token())

    expect File.delete(fileName)
    var failure: Swag.Error
    discard catch File.version(fileName) into failure
    Swag.require(failure.value() is Errors.FileNotFoundError)
}
