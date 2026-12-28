#global private

using Core, Core.Math, Core.Errors

#test
{
    const Left  = WorldCell{-91, 13}
    const Right = WorldCell{-90, 13}
    const Empty = WorldCell{-89, 13}
    var files   = documentFiles()
    let catalog = writeWavesDocument(ref files, 48, 0.1, embedded: true)
    let glb     = expect File.readAllBytes(catalog)
    let path    = Path.combine(files.directory, "sequential.swagpack")
    let legacy  = Path.combine(files.directory, "legacy.swagpack")

    var placements: Array!{StreamCellPlacement}
    for index in 1100
    {
        let matrix = Matrix4x4.createTranslation({cast(f32, index), 0, 0})
        placements.add({0, matrix})
    }

    let last = placements.toSlice()[1099 to]
    expect WorldPack.write(legacy, glb.toSlice(), [WorldPack.Cell{Left, placements.toSlice()}, {Right, last}, {Empty, []}])
    var writer = expect WorldPackWriter.create(path, glb.toSlice())
    expect writer.add(Left, placements.toSlice())
    expect writer.add(Empty, [])
    requireError(try writer.add(Empty, []), BadParameterError)
    requireError(try writer.add(Right, [StreamCellPlacement{1, Matrix4x4.createIdentity()}]), BadParameterError)
    expect writer.add(Right, last)
    Swag.require(not File.exists(path))
    expect writer.publish()
    requireError(try writer.publish(), BadParameterError)
    let expected = expect File.readAllBytes(legacy)
    let actual   = expect File.readAllBytes(path)
    Swag.require(Slice.equals(expected.toSlice(), actual.toSlice()))

    scope
    {
        var abandoned = expect WorldPackWriter.create(path, glb.toSlice())
        expect abandoned.add(Left, last)
    }

    let untouched = expect File.readAllBytes(path)
    Swag.require(Slice.equals(actual.toSlice(), untouched.toSlice()))
    let pack  = expect WorldPack.open(path)
    let right = expect pack.loadCell(Right, 11)
    let left  = expect pack.loadCell(Left, 11)
    Swag.require((expect pack.loadCell(Empty)).isEmpty())
    requireError(try pack.loadCell(Left, maxPlacements: 1099), InvalidFormatError)
    Swag.require(right.count == 1 and right[0].mesh == 11 and right[0].transform == last[0].transform)
    Swag.require(left.count == placements.count)
    for placement, index in left
    {
        Swag.require(placement.mesh == 11 and placement.transform == placements[index].transform)
    }
}
