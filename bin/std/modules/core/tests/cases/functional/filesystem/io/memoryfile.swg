#global private

#test
{
    var bytes: Array!{u8}
    bytes.add("alpha\nbeta\n")
    var owner = expect File.MemoryFile.create("notes.txt", #move bytes)
    let path  = String.from(owner.path())
    Swag.require(File.exists(path) and not Directory.exists(unwrap Path.directoryName(path)))
    Swag.require((expect File.info(path)).size == 11)

    var live    = expect File.openReadLive(path)
    let version = expect live.version()
    Swag.require(version.sameVersion(expect File.version(path)))
    Swag.require((expect live.readTextChunk(6, .Utf8)) == "alpha\n")
    expect live.seek(.End, cast #bit (u64, -5_s64))

    var mapped      = expect File.MappedFile.open(path, .CopyOnWrite)
    var privateCopy = expect mapped.map(0, 5)
    privateCopy.writableBytes()[0] = 'A'
    var snapshot = expect File.MappedFile.openSnapshot(path, 5)
    let region   = expect snapshot.mapAll()
    Swag.require(cast(string, region.bytes()) == "alpha")

    var rejected: Swag.Error
    discard catch File.openWrite(path) into rejected
    Swag.require(not rejected.isEmpty())
    owner.close()
    mapped.close()
    snapshot.close()
    Swag.require(not File.exists(path))
    Swag.require(cast(string, privateCopy.bytes()) == "Alpha" and cast(string, region.bytes()) == "alpha")
    Swag.require((expect live.readUtf8Chunk(8)) == "beta\n")
}

#test
{
    var package = expect File.MemoryFolder.create()
    var bytes: Array!{u8}
    bytes.add("a chapter")
    expect package.add("Text/one.xhtml", #move bytes)
    let path = Path.combine(package.path(), "Text/one.xhtml")
    Swag.require(not Directory.exists(package.path()) and (expect File.readAllText(path)) == "a chapter")

    var duplicate, traversal: Swag.Error
    var replacement: Array!{u8}
    replacement.add("different text")
    catch package.add("Text/one.xhtml", #move replacement) into duplicate
    var invalid: Array!{u8}
    catch package.add("../one.xhtml", #move invalid) into traversal
    Swag.require(not duplicate.isEmpty() and not traversal.isEmpty())
    Swag.require((expect File.readAllText(path)) == "a chapter")
    expect package.remove("Text/one.xhtml")
    Swag.require(not File.exists(path))
}
