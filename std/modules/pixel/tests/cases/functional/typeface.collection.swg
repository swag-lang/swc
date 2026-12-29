#global #[Swag.StrictSafety]
#global private

using Core, TrueType

#test
{
    var bytes = makeTypeFaceCollection()
    const Name = "pixel-test-indexed-font"
    let regular = expect TypeFace.create(Name, bytes.toSlice())
    let bold    = expect TypeFace.createAt(Name, bytes.toSlice(), 1)
    Swag.require(regular != bold and not regular.isBold() and bold.isBold())
    let ownedName = String.from(Name)
    Swag.require((expect TypeFace.createAt(ownedName.toString(), bytes.toSlice(), 1)) == bold)
    Swag.require((expect TypeFace.createAt(Name, bytes.toSlice(), 0)) == regular)

    // A failed index cannot replace a valid entry, and copying the bytes ends the borrow.
    requireError(try TypeFace.createAt(Name, bytes.toSlice(), 2))
    bytes.fill(0)
    bytes.free()
    Swag.require((expect regular.renderGlyph('A', 16)).width > 0)
    Swag.require((expect bold.renderGlyph('A', 16)).width > 0)
}

#test
{
    let bytes = makeTypeFaceCollection()
    let path  = makeTempImagePath(".ttc")
    discard expect File.writeAllBytes(path.toString(), bytes.toSlice())
    defer discard catch File.delete(path.toString())
    let regular = expect TypeFace.load(path.toString())
    let bold    = expect TypeFace.loadAt(path.toString(), 1)
    Swag.require(regular != bold and not regular.isBold() and bold.isBold())
    Swag.require((expect TypeFace.loadAt(path.toString(), 0)) == regular)
    Swag.require((expect TypeFace.loadAt(path.toString(), 1)) == bold)
    requireError(try TypeFace.loadAt(path.toString(), 2))
    requireError(try TypeFace.loadAt(getTestFixturePath("segoeui.ttf").toString(), 1))
    discard expect File.delete(path.toString())
    Swag.require((expect TypeFace.loadAt(path.toString(), 1)) == bold)
}

#test
{
    let bytes  = makeTypeFaceCollection()
    var source = FontSource.copy(bytes.toSlice())
    const Name = "pixel-test-shared-font"

    requireError(try TypeFace.createFromSource(Name, ref source, 2))

    let regular = expect TypeFace.createFromSource(Name, ref source)
    let bold    = expect TypeFace.createFromSource(Name, ref source, 1)
    Swag.require(not regular.isBold() and bold.isBold())
    Swag.require((expect TypeFace.createAt(Name, bytes.toSlice(), 1)) == bold)
    source = {}
    Swag.require((expect regular.renderGlyph('A', 16)).width > 0)
    Swag.require((expect bold.renderGlyph('A', 16)).width > 0)
}
