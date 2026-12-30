#global private

using Core.Math

// Calls the generic functions of the collections with elements that own something, that show something, and that do neither. A generic
// function has a body to compare with its clauses only where something calls it, so `tool.py clauses` reads this file beside the module.

struct Thing
{
    text: String
    view: maybe string
}

func arrays!{T}(a: *Array!{T}, v: T, s: [..] const T, w: [..] T, m: [..] T)
{
    a[0]    = v
    deref a = s
    a.fill(v)
    a.addOnce(v)
    a.addOnceBorrowed(ref v)
    a.add(v)
    a.addBorrowed(ref v)
    discard a.emplaceAddress()
    discard a.emplaceInitAddress()
    a.insertAt(0, v)
    a.insertBorrowedAt(0, ref v)
    a.insertAt(0, s)
    a.emplaceAt(0, w)
    a.add(s)
    a.swap(0, 1)
    a.remove(0, 1)
    a.remove(v)
    a.removeAt(0)
    a.removeAtOrdered(0)
    a.removeOrdered(v)
    discard a.front()
    discard a.back()
    discard a.popBack()
    a.removeBack()
    a.reserve(3)
    a.resize(3)
    a.clear()
    a.free()
    discard a.toSlice()
    discard a.frontPtr()
    discard a.backPtr()
}

func deques!{T}(a: *Deque!{T}, v: T)
{
    a[0] = v
    a.pushFront(v)
    a.pushBack(v)
    discard a.frontPtr()
    discard a.backPtr()
    discard a.front()
    discard a.back()
    discard a.popFront()
    discard a.popBack()
    a.clear()
    a.free()
    a.reserve(3)
}

func lists!{T}(a: *List!{T}, v: T)
{
    let n = a.addFront(v)
    discard a.addBack(v)
    discard a.insertBefore(n, v)
    discard a.insertAfter(n, v)
    a.remove(n)
    a.clear()
}

func sets!{T}(a: *HashSet!{T}, v: T, s: [..] const T)
{
    deref a = s
    discard a.add(v)
    discard a.toggle(v)
    a.remove(v)
    discard a.contains(v)
    a.clear()
    a.free()
    a.reserve(3)
}

func statics!{T}(a: *StaticArray!{T, 4}, v: T, s: [..] const T, w: [..] T)
{
    a[0]    = v
    deref a = s
    a.addOnce(v)
    a.add(v)
    discard a.emplaceAddress()
    discard a.emplaceInitAddress()
    a.insertAt(0, v)
    a.insertBorrowedAt(0, ref v)
    a.insertAt(0, s)
    a.emplaceAt(0, w)
    a.add(s)
    a.remove(0, 1)
    a.remove(v)
    a.removeAt(0)
    a.removeAtOrdered(0)
    a.removeOrdered(v)
    discard a.front()
    discard a.back()
    discard a.popBack()
    a.removeBack()
    a.resize(3)
    a.clear()
    a.free()
    discard a.toSlice()
}

func tables!{K, V}(a: *HashTable!{K, V}, k: K, v: V, s: [..] const struct { k: K, v: V })
{
    deref a = s
    a[k]    = v
    discard a.add(k, v)
    discard a.addBorrowed(ref k, ref v)
    a.remove(k)
    discard a.contains(k)
    discard a.tryFind(k)
    discard a.find(k)
    discard a.getOrDefault(k, v)
    discard a.findOrAdd(k)
    discard a.findOrAddBorrowed(ref k)
    a.clear()
    a.free()
    a.reserve(3)
}

func maps!{K, V}(a: *OrderedMap!{K, V}, k: K, v: V)
{
    a[k] = v
    discard a.add(k, v)
    discard a.remove(k)
    discard a.contains(k)
    discard a.tryFind(k)
    discard a.find(k)
    discard a.lowerBound(k)
    discard a.upperBound(k)
    discard a.range(k, k)
    a.clear()
    a.free()
    a.reserve(3)
}

func osets!{K}(a: *OrderedSet!{K}, k: K)
{
    discard a.add(k)
    discard a.remove(k)
    discard a.contains(k)
    discard a.range(k, k)
    a.clear()
    a.free()
    a.reserve(3)
}

func queues!{T}(a: *PriorityQueue!{T}, v: T)
{
    a.push(v)
    discard a.peekPtr()
    discard a.peek()
    discard a.pop()
    a.clear()
    a.free()
    a.reserve(3)
}

func shareds!{T}(a: *SharedList!{T}, v: T)
{
    discard a.at(0)
    discard a.add(v)
    discard a.addOnce(v, func(i) => false)
}

func all!{T}(v: T)
{
    var a: Array!{T}
    arrays(ref a, v, a.toSlice(), a.toSlice(), a.toSlice())
    var d: Deque!{T}
    deques(ref d, v)
    var l: List!{T}
    lists(ref l, v)
    var t: StaticArray!{T, 4}
    statics(ref t, v, a.toSlice(), a.toSlice())
    var q: PriorityQueue!{T}
    queues(ref q, v)
}

func keys!{K, V}(k: K, v: V)
{
    var a: Array!{K}
    var h: HashSet!{K}
    sets(ref h, k, a.toSlice())
    var b: HashTable!{K, V}
    var e: Array!{struct { k: K, v: V }}
    tables(ref b, k, v, e.toSlice())
    var m: OrderedMap!{K, V}
    maps(ref m, k, v)
    var s: OrderedSet!{K}
    osets(ref s, k)
}

func ofCollections()
{
    var x: Thing
    all(x)
    all!{maybe *Thing}(ref x)
    all!{maybe string}("a")
    var o: SharedList!{maybe *Thing}
    shareds!{maybe *Thing}(ref o, ref x)
    var u: SharedList!{Thing}
    shareds(ref u, x)
    keys(String.from("a"), x)
    keys!{String, maybe *Thing}(String.from("a"), ref x)
    keys!{string, maybe *Thing}("a", ref x)
    var e: Array!{struct { k: string, v: Thing }}
    var b: HashTable!{string, Thing}
    tables(ref b, "a", x, e.toSlice())
    keys!{u32, maybe *Thing}(1, ref x)
}

struct Node
{
    #[Swag.Up]
    up:   maybe *Node
    text: String
}

func ofOwners()
{
    var owner = Own!{Thing}.create(Thing{})
    discard owner.isEmpty()
    discard owner.get()
    discard owner.getMutable()
    let shared = Shared!{Thing}.create(Thing{})
    discard shared.hasValue()
    discard shared.get()
    discard shared.getMutable()
    var thing:   Thing
    var handles: HandleTable!{Thing}
    let handle = handles.add(ref thing)
    discard handles.find(handle)
    discard handles.remove(handle)
    var node:     Node
    var children: Children!{Node}
    discard children.addNew(ref node, Node{})
    discard children.add(ref node, Own!{Node}.create(Node{}))
    discard children.insertAt(0, ref node, Own!{Node}.create(Node{}))
    discard children.at(0)
    discard children.atMutable(0)
    discard children.take(0)
    children.deleteAt(0)
    children.clear()
    var list: ArrayPtr!{Thing}
    list.destroy(list.allocate())
    discard list.addNew()
    discard list.insertNew(0)
    discard list.first()
    discard list.last()
    list.deleteAt(0)
    list.deleteAtUnordered(0)
    list.deleteBack()
    list.clear()
    list.detachAll()
}

func ofSlices!{T}(values: [..] T)
{
    Slice.forEachMutable(values, func(item) { discard item })
    discard Slice.map!{T, T}(values, func(item) => item)
    discard Slice.reduce(values, func(a, b) => a)
    discard Slice.fold(values, values[0], func(a, b) => b)
    discard Slice.allOf(values, func(item) => true)
    discard Slice.anyOf(values, func(item) => true)
    discard Slice.noneOf(values, func(item) => true)
    Slice.sort(values, func(a, b) => 0)
    discard Slice.isSorted(values, func(a, b) => 0)
    Slice.reverse(values)
    var generator: Random.Generator
    generator.shuffle(values)
}

func ofStreams(sink: *ByteSink, source: *ByteSource, stream: *ByteStream, buffer: *ConcatBuffer) fail
{
    try sink.writeNative(1_u32)
    try sink.writeLittleEndian(1_u32)
    try sink.writeBigEndian(1_u32)
    discard try source.readNative!{u32}()
    discard try source.readLittleEndian!{u32}()
    discard try source.readBigEndian!{u32}()
    stream.writeNative(1_u32)
    stream.writeLittleEndian(1_u32)
    stream.writeBigEndian(1_u32)
    discard try stream.readNative!{u32}()
    discard try stream.readLittleEndian!{u32}()
    discard try stream.readBigEndian!{u32}()
    buffer.addNative(1_u32)
    buffer.addLittleEndian(1_u32)
    buffer.addBigEndian(1_u32)
    buffer.addStruct(Vector2{})
}

func ofRest() fail
{
    var things: Array!{Thing}
    ofSlices(things.toSlice())
    var views: Array!{maybe *Thing}
    ofSlices(views.toSlice())
    discard try CommandLine.parse(ref things[0], [])
    discard try Commands.parse(ref things[0], [])
}

public struct ClauseWorkOwner
{
    value: u32
}

// The entry address of Work has no captures. The scheduled closure keeps a view of `owner`.
public func submitReadingOwner(owner: *ClauseWorkOwner, work: *Swag.Work)
    where work.body keeps owner
{
    work.submit(func|owner|() { discard owner.value })
}

// The scheduled closure can release the buffer, including when submission runs it inline.
public func submitFreeingItems(items: *Array!{u32}, work: *Swag.Work)
    where work.body keeps items
    where ends items.buffer
{
    work.submit(func|items|() { items.free() })
}
