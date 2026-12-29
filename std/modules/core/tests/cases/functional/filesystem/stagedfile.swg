#global #[Swag.StrictSafety]
#global namespace File

using CoreTests

private func stagedCount(root: string)->u64
{
    var result = 0_u64
    for ref entry in expect Directory.enumerateFiles(root) where isStagedPath(entry.fullName)
    {
        result += 1
    }

    return result
}

#test
{
    let root = CoreTests.makeFilesystemTestPath("stagedfile_commit")
    expect Directory.create(root)
    defer discard catch Directory.delete(root)
    let target = Path.combine(root, "value.txt")

    expect writeAllTextAtomic(target, "first")
    expect writeAllTextAtomic(target, "second")
    Swag.require((expect readAllText(target)) == "second")
    Swag.require(stagedCount(root) == 0)

    // An existing target survives a commit that may not replace it.
    requireError(try writeAllTextAtomic(target, "third", false))
    Swag.require((expect readAllText(target)) == "second")
    Swag.require(stagedCount(root) == 0)
}

#test
{
    let root = CoreTests.makeFilesystemTestPath("stagedfile_abandon")
    expect Directory.create(root)
    defer discard catch Directory.delete(root)
    let target = Path.combine(root, "picture.png")
    expect writeAllTextAtomic(target, "kept")

    scope
    {
        var staged = stage(target, keepExtension: true)
        Swag.require(Path.extension(staged.path) == ".png")
        Swag.require(Path.directoryName(staged.path) == Path.directoryName(target))
        Swag.require(isStagedPath(staged.path))
        Swag.require(not isStagedPath(target))
        discard expect writeAllText(staged.path, "abandoned")
        Swag.require((expect readAllText(target)) == "kept")
    }

    Swag.require((expect readAllText(target)) == "kept")
    Swag.require(stagedCount(root) == 0)
    Swag.require(Path.extension(stage(target).path) == ".tmp")

    // Nothing written: the commit fails and the target stays.
    var missing = stage(target)
    requireError(try missing.commit())
    Swag.require((expect readAllText(target)) == "kept")
}
