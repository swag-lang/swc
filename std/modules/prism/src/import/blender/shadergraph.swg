#global #[Swag.StrictSafety]
#global namespace Blender

using Core, Core.Math

struct ShaderLink
{
    node:   u64
    socket: u64
}

struct ShaderGraph
{
    #[Swag.View]
    document:         *const Document
    owner:            u64
    private incoming: HashTable!{u64, ShaderLink}
}

impl ShaderGraph
{
    mtd read(tree: Record) fail
    {
        .owner = tree.owner
        var address = try .document.first(tree, "links")
        var count   = 0_u64
        while address
        {
            let item        = try .record(address, "bNodeLink")
            let destination = try .document.pointerIf(item, "tosock")
            let source      = ShaderLink{try .document.pointerIf(item, "fromnode"),
                                         try .document.pointerIf(item, "fromsock")}

            // A muted link is saved in the graph but does not feed its input.
            if destination and
               source.node and
               source.socket and
               (try .document.numberIf(item, "flag") & (1 << 4)) == 0
            {
                .incoming.add(destination, source, updateValue: false)
            }

            address = try .document.pointerIf(item, "next")
            count   += 1
            if count > .document.blocks.count
            {
                fail invalidError("Blender shader links contain a cycle")
            }

            if count % 256 == 0
            {
                try checkImportCancellation("Blender")
            }
        }
    }

    mtd const surface(tree: Record, output = "ShaderNodeOutputMaterial")->ShaderLink fail
    {
        var address = try .document.first(tree, "nodes")
        var fallback: ShaderLink
        var count   = 0_u64
        while address
        {
            let node = try .record(address, "bNode")
            if try .nodeType(node) == output
            {
                let surface = try .link(try .input(node, "Surface"))
                if (try .document.numberIf(node, "flag")) & (1 << 6)
                {
                    return surface
                }

                if not fallback.node
                {
                    fallback = surface
                }
            }

            address = try .document.pointerIf(node, "next")
            count   += 1
            if count > .document.blocks.count
            {
                fail invalidError("Blender shader nodes contain a cycle")
            }
        }

        return fallback
    }

    mtd const record(address: u64, type: string)->Record fail
        => try .document.record(try .document.requireBlock(address, .owner), type)

    mtd const nodeType(node: Record)->String fail
        => try .document.name(node, try .document.field(node, "idname"))

    mtd const socketName(address: u64)->String fail
    {
        let socket = try .record(address, "bNodeSocket")
        return try .document.name(socket, try .document.field(socket, "identifier"))
    }

    mtd const input(node: Record, name: string)->u64 fail
    {
        var address = try .document.first(node, "inputs")
        var count   = 0_u64
        while address
        {
            let socket = try .record(address, "bNodeSocket")
            if try .document.name(socket, try .document.field(socket, "identifier")) == name
            {
                return address
            }

            address = try .document.pointerIf(socket, "next")
            count   += 1
            if count > .document.blocks.count
            {
                fail invalidError("Blender shader input sockets contain a cycle")
            }
        }

        return 0
    }

    // Returns input `index` of a node in the order Blender names them, 0 when it has fewer.
    mtd const inputAt(node: Record, index: u64)->u64 fail
    {
        var address = try .document.first(node, "inputs")
        var count   = 0_u64
        while address and count < index
        {
            address = try .document.pointerIf(try .record(address, "bNodeSocket"), "next")
            count   += 1
            if count > .document.blocks.count
            {
                fail invalidError("Blender shader input sockets contain a cycle")
            }
        }

        return address
    }

    mtd const link(input: u64)->ShaderLink fail
    {
        if let entry = .incoming.tryFind(input)
        {
            return entry.value
        }

        return {}
    }

    mtd const scalar(node: Record, name: string, fallback: f32)->f32 fail
    {
        let socket = try .input(node, name)
        let actual = try .constantSocket(socket, "ShaderNodeValue")
        if not actual
        {
            return fallback
        }

        let address = try .document.pointerIf(try .record(actual, "bNodeSocket"), "default_value")
        if not address
        {
            return fallback
        }

        let data  = try .record(address, "bNodeSocketValueFloat")
        let value = .document.reader.floatAt(try .document.fieldOffset(data, try .document.field(data, "value"), 4))
        return Math.isFinite(value) ? value : fallback
    }

    mtd const color(node: Record, name: string, fallback: Vector4)->Vector4 fail
    {
        let socket = try .input(node, name)
        let actual = try .constantSocket(socket, "ShaderNodeRGB")
        if not actual
        {
            return fallback
        }

        let address = try .document.pointerIf(try .record(actual, "bNodeSocket"), "default_value")
        if not address
        {
            return fallback
        }

        let data   = try .record(address, "bNodeSocketValueRGBA")
        let offset = try .document.fieldOffset(data, try .document.field(data, "value"), 16)
        let reader = ref .document.reader
        let value  = Vector4{reader.floatAt(offset), reader.floatAt(offset + 4),
                             reader.floatAt(offset + 8), reader.floatAt(offset + 12)}
        return value.isFinite() ? value : fallback
    }

    private mtd const constantSocket(destination: u64, nodeType: string)->u64 fail
    {
        let source = try .link(destination)
        if source.node and try .nodeType(try .record(source.node, "bNode")) == nodeType
        {
            return source.socket
        }

        return destination
    }
}
