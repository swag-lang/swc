#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core

// Crossing a power-of-two client width must not double the backing allocation. Nearby sizes
// reuse it, and growing the other axis must not discard the width already reserved for a drag.
#test
{
    var host: Testing.HeadlessHost
    host.setup(2048, 64)

    host.surface.paintWnd(ref host.root)
    Swag.require(host.surface.rt.colorBuffer.width == 2048)

    host.surface.setPosition({0, 0, 2049, 64})
    host.surface.paintWnd(ref host.root)
    let capacity = host.surface.rt.colorBuffer.width
    Swag.require(capacity >= 2049 and capacity < 2049 + 256)
    let handle = host.surface.rt.handle

    host.surface.setPosition({0, 0, 2050, 64})
    host.surface.paintWnd(ref host.root)
    Swag.require(host.surface.rt.handle == handle)

    host.surface.setPosition({0, 0, 512, 257})
    host.surface.paintWnd(ref host.root)
    Swag.require(host.surface.rt.colorBuffer.width == capacity)
    Swag.require(host.surface.rt.colorBuffer.height >= 257 and host.surface.rt.colorBuffer.height < 257 + 256)
    let tallerHandle = host.surface.rt.handle

    host.surface.setPosition({0, 0, 2049, 257})
    host.surface.paintWnd(ref host.root)
    Swag.require(host.surface.rt.handle == tallerHandle)
}

// Ordinary painting of a resized surface consumes the pending dirty region.
#test
{
    var host: Testing.HeadlessHost
    host.setup(256, 128)

    host.surface.setPosition({0, 0, 384, 224})
    host.surface.paint()
    Swag.require(not host.surface.isDirty)
}
