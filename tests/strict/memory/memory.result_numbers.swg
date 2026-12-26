#global #[Swag.StrictSafety]
#global private
using Core

// The signature of a strict function names only bytes for its result: a view of a struct in this result shows no object of the caller, since
// bytes lead to none. The function made the object, or there is none.

struct Node
{
    bytes: Array!{u8}
    id:    u64
    #[Swag.View]
    name: [..] const u8 = []
}

struct Reader
{
    #[Swag.View]
    read: [..] const u8 = []
    #[Swag.View]
    write: maybe *Node
}

struct SecretReader
{
    private
    {
        #[Swag.View]
        read: [..] const u8 = []
        #[Swag.View]
        write: maybe *Node
    }
}

struct Chain
{
    #[Swag.View]
    node: maybe *Node
}

struct ChainReader
{
    #[Swag.View]
    chain: maybe *Chain
}

struct Holder
{
    nodes: Array!{Node}
}

tls var g_Node: maybe *Node = null

internal func openBytes(bytes: [..] const u8)->Reader
    where result from bytes
{
    var result: Reader
    result.read = bytes
    return result
}

internal func openSecret(bytes: [..] const u8)->SecretReader
    where result from bytes
{
    var result: SecretReader
    result.read = bytes
    return result
}

internal func openNode(bytes: [..] const u8, node: *Node)->Reader
    where result from bytes
    where result from node
{
    var result: Reader
    result.read  = bytes
    result.write = node
    return result
}

// A function of the source that has no clause: its body says what the result shows.
func openHere(bytes: [..] const u8, node: *Node)->Reader
{
    var result: Reader
    result.read  = bytes
    result.write = node
    return result
}

// Wrong: no clause names what the result shows.
internal func openGlobal(bytes: [..] const u8)->Reader
    where result from bytes
{
    var result: Reader
    result.read  = bytes
    result.write = g_Node
    return result     // swc-expected-error {{strict_err_wrong_result}}
}

internal func openUnsaid(bytes: [..] const u8, node: *Node)->Reader
    where result from bytes
{
    var result: Reader
    result.read  = bytes
    result.write = node
    return result     // swc-expected-error {{strict_err_wrong_result}}
}

// Right: the caller knows that a new node can show the bytes.
internal func openNew(bytes: [..] const u8)->Reader
    where result from bytes
{
    let node = Memory.new!{Node}()
    node.name = bytes
    var result: Reader
    result.write = node
    return result
}

// Wrong: the caller does not know what is behind the views of a new node.
internal func openDeep(bytes: [..] const u8)->ChainReader
    where result from bytes
{
    let node = Memory.new!{Node}()
    node.name = bytes
    let chain = Memory.new!{Chain}()
    chain.node = node
    var result: ChainReader
    result.chain = chain
    return result     // swc-expected-error {{strict_err_wrong_result}}
}

func makeDeep(bytes: [..] const u8)->ChainReader
{
    let node = Memory.new!{Node}()
    node.name = bytes
    let chain = Memory.new!{Chain}()
    chain.node = node
    var result: ChainReader
    result.chain = chain
    return result
}

impl Holder
{
    // Right: the list of the holder is not in the result.
    internal mtd load(image: [..] const u8)->Reader
        where ends .nodes
        where result from image
    {
        let reader = openBytes(image)
        .nodes.clear()
        return reader
    }

    internal mtd loadSecret(image: [..] const u8)->SecretReader
        where ends .nodes
        where result from image
    {
        let reader = openSecret(image)
        .nodes.clear()
        return reader
    }

    // Wrong: the result can show a node of the list.
    internal mtd loadNode(image: [..] const u8)->u64
        where ends .nodes
    {
        if .nodes.count == 0
        {
            return 0
        }

        let reader = openNode(image, ref .nodes[0])
        .nodes.clear()
        let node = reader.write     // swc-expected-error {{strict_err_ended_view}}
        return node ? node.id : 0
    }

    internal mtd loadHere(image: [..] const u8)->u64
        where ends .nodes
    {
        if .nodes.count == 0
        {
            return 0
        }

        let reader = openHere(image, ref .nodes[0])
        .nodes.clear()
        let node = reader.write     // swc-expected-error {{strict_err_ended_view}}
        return node ? node.id : 0
    }
}

// Wrong: the bytes of the result end.
internal func ofBytes(bytes: *Array!{u8})->u8
    where ends bytes.buffer
{
    let reader = openBytes(bytes.toSlice())
    bytes.add(1)
    return reader.read.count != 0 ? reader.read[0] : 0     // swc-expected-error {{strict_err_ended_view}}
}

// Wrong: the bytes belong to a node, and end with it.
internal func ofNode(holder: *Holder)->u8
    where ends holder.nodes
{
    if holder.nodes.count == 0
    {
        return 0
    }

    let reader = openBytes(holder.nodes[0].bytes.toSlice())
    holder.nodes.clear()
    return reader.read.count != 0 ? reader.read[0] : 0     // swc-expected-error {{strict_err_ended_view}}
}

// Wrong: a new node can show the bytes too.
internal func byNewNode(bytes: *Array!{u8})->u64
    where ends bytes.buffer
{
    let reader = openBytes(bytes.toSlice())
    bytes.add(1)
    let node = reader.write
    return node and node.name.count != 0 ? cast(u64, node.name[0]) : 0     // swc-expected-error {{strict_err_ended_view}}
}

// Wrong: the body of the function tells that its new objects show the bytes.
internal func byDeep(bytes: *Array!{u8})->u64
    where ends bytes.buffer
{
    let reader = makeDeep(bytes.toSlice())
    bytes.add(1)
    let chain = reader.chain     // swc-expected-error {{strict_err_ended_view}}
    return chain ? 1 : 0
}
