#global #[Swag.StrictSafety]
#global private

using Core, Core.Math, Viewers.Model.Unreal

// Writes a legacy tag used by UE5 editor packages up to the complete-type-name format.
func appendStreamingStruct(output: *Array!{u8}, name, structure: u32, data: [..] const u8)
{
    let words = [name, 0, 4, 0, cast(u32, data.count), 0, structure, 0, 0, 0, 0, 0]
    for word in words
    {
        output.addLittleEndian(word)
    }

    output.add(0)
    output.add(data)
}

#test
{
    var package = Package{version: 1008, softPathCount: 2}
    for name in ["None", "WorldAsset", "SoftObjectProperty", "LevelTransform", "StructProperty",
                 "Transform", "Translation", "Vector", "Rotation", "Quat", "Scale3D",
                 "/Game/Maps/Main", "Main", "/Game/Maps/Child", "Child", "LevelStreamingDynamic"]
    {
        package.names.add(String.from(name))
    }

    for word in [11_u32, 0, 12, 0, 10]
    {
        package.data.addLittleEndian(word)
    }

    package.data.add(cast([..] const u8, "EventGraph"))     // A serialized subobject without a terminator.
    for word in [13_u32, 0, 14, 0, 0]
    {
        package.data.addLittleEndian(word)
    }

    var transform: Array!{u8}
    var part:      Array!{u8}
    for value in [125_f64, -310, 250]
    {
        part.addLittleEndian(cast #bit(u64, value))
    }

    appendStreamingStruct(ref transform, 6, 7, part.toSlice())
    part.clear()
    for value in [0_f64, 0, 0.7071067811865476, 0.7071067811865476]
    {
        part.addLittleEndian(cast #bit(u64, value))
    }

    appendStreamingStruct(ref transform, 8, 9, part.toSlice())
    part.clear()
    for value in [2_f64, 3, 4]
    {
        part.addLittleEndian(cast #bit(u64, value))
    }

    appendStreamingStruct(ref transform, 10, 7, part.toSlice())
    transform.addLittleEndian(0_u64)

    let offset = package.data.count
    for word in [1_u32, 0, 2, 0, 4, 0]
    {
        package.data.addLittleEndian(word)
    }

    package.data.add(0)
    package.data.addLittleEndian(1_u32)
    appendStreamingStruct(ref package.data, 3, 5, transform.toSlice())
    package.data.addLittleEndian(0_u64)

    let object = ObjectExport{nameIndex: 15, offset: offset, size: package.data.count - offset}
    let paths  = expect package.readSoftPackagePaths()
    let level  = expect readMapLevel(ref package, object, paths.toSlice())
    Swag.require(level.asset == "/Game/Maps/Child")
    Swag.require((level.transform.position - Vector3{1.25, 2.5, -3.1}).length() < 1e-5)
    Swag.require((level.transform.rotation.rotate({1, 0, 0}) - Vector3{0, 0, 1}).length() < 1e-5)
    Swag.require(level.transform.scale == Vector3{2, 4, 3})

    let root = Path.combine("ExampleProject", "Content")
    var mounts = ProjectMounts{game: root}
    let file = expect projectAsset(ref mounts, level.asset, extension: "umap")
    Swag.require(file == Path.combine(root, "Maps", "Child.umap"))
}
