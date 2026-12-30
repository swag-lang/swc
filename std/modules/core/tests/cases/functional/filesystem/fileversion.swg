#global #[Swag.StrictSafety]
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
    let info     = expect File.info(fileName)
    let modified = original.lastWriteTime()
    Swag.require(modified.isValid() and Time.Timestamp.fromDateTime(modified) == Time.Timestamp.fromDateTime(info.lastWriteTime))
    Swag.require(not original.token().isEmpty() and original.token() == again.token())
    Swag.require(original.fingerprint() == again.fingerprint())

    discard expect File.writeAllText(fileName, "longer")
    let edited = expect File.version(fileName)
    Swag.require(edited.size() == 6 and original.sameFile(edited) and not original.sameVersion(edited))

    discard expect File.writeAllText(replacement, "longer")
    expect File.move(fileName, replacement)
    let replaced = expect File.version(fileName)
    Swag.require(replaced.size() == edited.size() and not edited.sameFile(replaced))
    Swag.require(replaced.token() != edited.token() and replaced.fingerprint() != edited.fingerprint())

    expect File.delete(fileName)
    requireError(try File.version(fileName), Errors.FileNotFoundError)
}

// Open streams and mappings keep their file identity across path replacement.
#test
{
    let fileName    = CoreTests.makeFilesystemTestPath("core_file_handle_version.tmp")
    let replacement = CoreTests.makeFilesystemTestPath("core_file_handle_version_replacement.tmp")
    defer discard catch File.delete(fileName)
    defer discard catch File.delete(replacement)
    discard expect File.writeAllText(fileName, "first")
    discard expect File.writeAllText(replacement, "other")

    var file     = expect File.openReadRegular(fileName)
    var mapped   = expect File.MappedFile.open(fileName)
    let original = expect file.version()
    Swag.require(original.sameVersion(expect File.version(fileName)))
    Swag.require(original.sameVersion(expect mapped.version()))
    expect File.move(fileName, replacement)
    Swag.require(original.sameFile(expect file.version()))
    Swag.require(original.sameFile(expect mapped.version()))
    Swag.require(not original.sameFile(expect File.version(fileName)))
    var bytes: [5] u8
    Swag.require(expect file.readExact(bytes))
    Swag.require(cast(string, bytes) == "first")

    file.close()
    mapped.close()
    requireError(try file.version(), Errors.BadParameterError)
    requireError(try mapped.version(), Errors.BadParameterError)
    var live = expect File.openReadLive(fileName)
    requireError(try live.version(), Errors.BadParameterError)
}
