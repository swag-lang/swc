#global private

using Core

// Points and lines draw no triangle: they are left out and counted, one per element.
#test
{
    let faces = "v 0 0 0\nv 1 0 0\nv 0 1 0\nf 1 2 3\n"
    let plain = expect Scene.decode(faces, "part.obj")
    let mixed = expect Scene.decode(Format.toString("%p 1\np 1 2 3\nl 1 2\nl 1 2 3 1\n", faces), "part.obj")
    Swag.require(plain.skippedPrimitives == 0 and plain.triangleCount() == 1)
    Swag.require(mixed.skippedPrimitives == 4 and mixed.triangleCount() == 1)
}
