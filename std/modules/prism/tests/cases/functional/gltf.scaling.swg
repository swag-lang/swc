#global #[Swag.StrictSafety]
#global private

using Core

// Flat exports with one node per placement can exceed the old 16K default.
#test
{
    var json: String
    json.append("{\"asset\":{\"version\":\"2.0\"},\"nodes\":[{}")
    for _ in 16384
    {
        json.append(",{}")
    }

    json.append("]}")
    let scene = expect Scene.decode(json, "")
    Swag.require(scene.nodes.count == 16385)
    requireError(try Scene.decode(json, "", null, {maxNodes: 16384}), Errors.OverflowError, "glTF document exceeds the limit of 16384 nodes")
}

// Returns a document of `count` nodes under one root, each with a mesh and a material of its
// own, as exporters write scenes of many small objects.
func manyObjectsDocument(count: u32)->String
{
    var result: String
    result.append(#raw """
        {"asset": {"version": "2.0"},
        "buffers": [{"uri": "data:application/octet-stream;base64,AAAAAAAAAAAAAAAAAACAPwAAAAAAAAAAAAAAAAAAgD8AAAAA", "byteLength": 36}],
        "bufferViews": [{"buffer": 0, "byteLength": 36}],
        "accessors": [{"bufferView": 0, "componentType": 5126, "count": 3, "type": "VEC3"}],
        "materials": [
        """)
    for index in count
    {
        result.append(index ? ", " : "")
        result.appendFormat("{\"name\": \"material %\", \"pbrMetallicRoughness\": {\"baseColorFactor\": [1, 0.5, 0.25, 1], \"roughnessFactor\": 0.5}}", index)
    }

    result.append("],\n\"meshes\": [")
    for index in count
    {
        result.append(index ? ", " : "")
        result.appendFormat("{\"name\": \"mesh %\", \"primitives\": [{\"attributes\": {\"POSITION\": 0}, \"material\": %}]}", index, index)
    }

    result.append("],\n\"nodes\": [{\"children\": [")
    for index in count
    {
        result.append(index ? ", " : "")
        result.appendFormat("%", index + 1)
    }

    result.append("]}")
    for index in count
    {
        result.append(", ")
        result.appendFormat("{\"name\": \"node %\", \"mesh\": %, \"translation\": [%, 0, 0]}", index, index, index)
    }

    result.append("]}")
    return result
}

// Returns the operating-system reservations the process makes while a document of `count`
// objects is imported, with its scene still alive. The count is process wide: any allocator
// reads it.
func importReservations(count: u32)->u64
{
    let document = manyObjectsDocument(count)
    var probe: Swag.Allocator
    probe.setup()
    defer probe.release()

    let before = probe.stats().countOsReserve
    let scene  = expect Scene.decode(document, "")
    let result = probe.stats().countOsReserve - before
    Swag.require(scene.nodes.count == count + 1)
    Swag.require(scene.meshes.count == count and scene.materials.count == count)
    Swag.require(scene.meshes[count - 1].primitives[0].material == count - 1)
    return result
}

// Importing many small objects costs a bounded number of reservations, which grows with the
// logarithm of the document's arrays, not one per object: each reservation is also looked up
// linearly when it is committed or released, so one per object made import quadratic. Allocator
// diagnostics give every block a reservation of their own, so the bound holds without them.
#test
{
    #static if not #hastag("Swag.AllocatorDiagnostics")
    {
        const Count = 512_u32
        let small = importReservations(Count)
        let large = importReservations(Count * 4)
        Swag.require(small < Count / 8)
        Swag.require(large < small + Count / 8)
    }
}
