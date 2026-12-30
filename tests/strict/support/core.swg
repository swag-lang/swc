#global namespace Core
#global public
using Swag

// What the cases need of the module `core`, with the same names and the same clauses: a suite imports no module.
//
// This source is not strict. It stands for the trusted code that the cases rest on, so a mistake here is not a finding.

internal func allocateBytes(size: u64)->*void
    where result from nothing
{
    var request: AllocatorRequest
    request.size = size
    Swag.getContext().allocator!.alloc(ref request)
    return unwrap request.address
}

internal func freeBytes(address: *void, size: u64)
    where ends address
{
    var request: AllocatorRequest
    request.address = address
    request.size    = size
    Swag.getContext().allocator!.free(ref request)
}

// Tells the interpreter that watches a program that a new view starts here. It does nothing elsewhere.
internal func watchView!{T}(address: T)->T
    where never writes => address

// Tells it that the views of these bytes end here, whether they are released or not.
internal func watchEnd(address: maybe *const void, size: u64)
{
    discard address
    discard size
}

// Owns a growable list of elements.
struct Array!{T}
{
    public
    {
        #[Swag.Owns]
        buffer:   maybe [*] T
        count:    u64
        capacity: u64
    }
}

impl Array
{
    mtd const opCount()->u64
        where never writes => .count

    mtd opDrop()
        where ends .buffer
        where drops T
        where never writes
    {
        .clear()
        if .buffer
        {
            freeBytes(cast(*void, .buffer), .capacity * #sizeof(T))
        }

        .buffer   = null
        .capacity = 0
    }

    mtd const isEmpty()->bool
        where never writes => .count == 0

    mtd toSlice()->[..] T
        where result from .buffer
        where never writes => Swag.makeSlice(watchView(.buffer), .count)

    mtd const toSlice()->[..] const T
        where result from .buffer
        where never writes => Swag.makeSlice(watchView(.buffer), .count)

    mtd swap(idx0, idx1: u64)
        where drops T
    {
        Swag.assert(idx0 < .count and idx1 < .count, "index out of range")
        if idx0 != idx1
        {
            let buffer = unwrap .buffer
            let first  = #relocate buffer[idx0]
            buffer[idx0] = #relocate buffer[idx1]
            buffer[idx1] = #relocate first
        }
    }

    mtd const opIndexPtr(index: u64)->*const T
        where result from .buffer
        where never writes
    {
        Swag.assert(index < .count, "index out of range")
        return watchView(unwrap .buffer + index)
    }

    mtd opIndexPtr(index: u64)->*T
        where result from .buffer
        where never writes
    {
        Swag.assert(index < .count, "index out of range")
        return watchView(unwrap .buffer + index)
    }

    #[Macro]
    mtd opVisit!{ptr: bool}(stmt: #code(item, index: u64))
    {
        if not .count
        {
            return
        }

        let watchedBuffer = watchView(unwrap .buffer)
        for visitIdx in .count
        {
            let element = watchedBuffer + visitIdx
            #static if ptr
            {
                #inject(stmt, item = cast(*T, element), index = visitIdx)
            }
            else if #typeof(#type T).kind == .Struct
            {
                #inject(stmt, item = cast(*const T, element), index = visitIdx)
            }
            else
            {
                #inject(stmt, item = element[0], index = visitIdx)
            }
        }
    }

    #[Macro]
    mtd const opVisit!{ptr: bool}(stmt: #code(item, index: u64))
    {
        if not .count
        {
            return
        }

        let watchedBuffer = watchView(cast([*] const T, unwrap .buffer))
        for visitIdx in .count
        {
            let element = watchedBuffer + visitIdx
            #static if ptr
            {
                #inject(stmt, item = cast(*const T, element), index = visitIdx)
            }
            else if #typeof(#type T).kind == .Struct
            {
                #inject(stmt, item = cast(*const T, element), index = visitIdx)
            }
            else
            {
                #inject(stmt, item = element[0], index = visitIdx)
            }
        }
    }

    mtd clear()
        where ends .buffer
        where drops T
    {
        if .count
        {
            Swag.drop(unwrap .buffer, .count)
        }

        watchEnd(.buffer, .capacity * #sizeof(T))

        .count = 0
    }

    mtd reserve(capacity: u64)
        where ends .buffer
        where drops T
    {
        if capacity <= .capacity
        {
            return
        }

        let buffer = cast([*] T, allocateBytes(capacity * #sizeof(T)))
        for i in .count
        {
            buffer[i] = #relocate .buffer![i]
        }

        if .buffer
        {
            freeBytes(cast(*void, .buffer), .capacity * #sizeof(T))
        }

        .buffer   = buffer
        .capacity = capacity
    }

    mtd add(value: #fwd T)
        where .buffer keeps value
        where ends .buffer
        where drops T
    {
        var staged: T = #fwd value
        watchEnd(.buffer, .capacity * #sizeof(T))
        if .count == .capacity
        {
            .reserve(.count * 2 + 1)
        }

        .buffer![.count] = #relocate staged
        .count += 1
    }

    mtd resize(count: u64)
        where ends .buffer
        where drops T
    {
        .clear()
        .reserve(count)
        if count
        {
            Swag.init(unwrap .buffer, count)
        }

        .count = count
    }

    mtd removeAt(index: u64)
        where ends .buffer
        where drops T
    {
        discard .take(index)
    }

    // Moves the element at `index` out.
    mtd take(index: u64)->T
        where result from nothing
        where ends .buffer
    {
        Swag.assert(index < .count, "index out of range")
        var result: #returntype
        let buffer = unwrap .buffer
        result = #relocate buffer[index]
        watchEnd(.buffer, .capacity * #sizeof(T))
        .count -= 1
        for i in index until .count
        {
            buffer[i] = #relocate buffer[i + 1]
        }

        return result
    }

    mtd popBack()->T
        where result from nothing
        where ends .buffer => .take(.count - 1)
}

// Owns a text.
struct String
{
    public
    {
        #[Swag.Owns]
        buffer:    maybe [*] u8
        length:    u64
        capacity:  u64
        allocator: maybe Swag.IAllocator
    }
}

impl String
{
    func from(text: string)->String
        where result from nothing
        where never writes
    {
        var result: #returntype
        result.append(text)
        return result
    }

    mtd opDrop()
        where ends .buffer
        where never writes
    {
        if .buffer
        {
            freeBytes(cast(*void, .buffer), .capacity)
        }

        .buffer = null
    }

    mtd opPostCopy()
    {
        let buffer = cast([*] u8, allocateBytes(.length + 1))
        for i in .length
        {
            buffer[i] = .buffer![i]
        }

        .buffer   = buffer
        .capacity = .length + 1
    }

    mtd append(text: string)
        where ends .buffer
    {
        let length = .length + text.count
        let buffer = cast([*] u8, allocateBytes(length + 1))
        for i in .length
        {
            buffer[i] = .buffer![i]
        }

        for i in text.count
        {
            buffer[.length + i] = text[i]
        }

        if .buffer
        {
            freeBytes(cast(*void, .buffer), .capacity)
        }

        .buffer   = buffer
        .length   = length
        .capacity = length + 1
    }

    // Empties the text and releases its bytes.
    mtd clear()
        where ends .buffer
    {
        .opDrop()
        .length   = 0
        .capacity = 0
    }

    mtd const toString()->string
        where result from .buffer
        where never writes => Swag.makeString(watchView(.buffer), .length)

    mtd const isEmpty()->bool
        where never writes => .length == 0
}

// Owns one object, which can be of a type that starts with `T`.
struct Own!{T}
{
    private
    {
        #[Swag.Owns]
        object: maybe *T
        type:   maybe typeinfo
    }
}

impl Own
{
    func create!{D}(value: #move D)->Own!{T}
        where result from nothing
        where never writes
    {
        let whole = cast(*D, allocateBytes(#sizeof(D)))
        Swag.init(whole)
        deref whole = #move value
        let object: *T = whole
        return {object, #typeof(D)}
    }

    mtd opDrop()
        where ends .object
        where drops T
        where never writes
    {
        let object = .object
        .object = null
        if object
        {
            let type = assume cast(*const TypeInfoStruct, unwrap .type)
            if type.opDrop
            {
                type.opDrop!(cast(*void, object))
            }

            freeBytes(cast(*void, object), type.sizeof)
        }
    }

    mtd const isEmpty()->bool
        where never writes => .object == null

    mtd const get()->*const T
        where result from .object
        where never writes => watchView(unwrap .object)

    mtd getMutable()->*T
        where result from .object
        where never writes => watchView(unwrap .object)
}

#[ConstExpr]
private func upOffset(type: typeinfo)->u32
{
    let typeStruct = assume cast(*const TypeInfoStruct, type)
    for ref field in typeStruct.fields
    {
        for ref attribute in field.attributes()
        {
            if attribute.type == #typeof(Swag.Up)
            {
                return field.offset
            }
        }
    }

    return U32.Max
}

// Owns the objects of a tree that are directly under another one, and keeps their field `Up`.
struct Children!{T, Owner = T}
{
    private
    {
        items:  Array!{Own!{T}}
        offset: u64     // Bytes from the owner to this field
    }
}

impl Children
{
    mtd opPostMove()
    {
        let owner = cast(*Owner, cast([*] u8, me) - .offset)
        for i in .count()
        {
            deref Children.linkOf(.atMutable(i)) = owner
        }
    }

    mtd opDrop()
        where ends .items
        where drops T
        where never writes
    {
        .unlink()
    }

    mtd add(owner: *Owner, child: #move Own!{T})->*T
        where result from .items
        where ends .items.buffer
    {
        let object = child.getMutable()
        .offset = cast(u64, me) - cast(u64, owner)
        .items.add(#move child)
        deref Children.linkOf(object) = owner
        return object
    }

    mtd addNew!{D}(owner: *Owner, value: #move D)->*T
        where result from .items
        where ends .items.buffer => .add(owner, Own!{T}.create(#move value))

    mtd take(index: u64)->Own!{T}
        where result from nothing
        where never writes
        where ends .items.buffer
    {
        var child = .items.take(index)
        deref Children.linkOf(child.getMutable()) = null
        return #move child
    }

    mtd deleteAt(index: u64)
        where ends .items
        where drops T
    {
        discard .take(index)
    }

    mtd clear()
        where ends .items
        where drops T
    {
        .unlink()
        .items.clear()
    }

    mtd const count()->u64 => .items.count

    mtd const at(index: u64)->*const T
        where result from .items => .items.opIndexPtr(index).get()

    mtd atMutable(index: u64)->*T
        where result from .items => .items.opIndexPtr(index).getMutable()

    private func linkOf(child: *T)->*maybe *Owner => cast(*maybe *Owner, cast([*] u8, child) + upOffset(T))

    private mtd unlink()
    {
        for i in .count()
        {
            deref Children.linkOf(.atMutable(i)) = null
        }
    }
}

// Finds an object in a table, or nothing once it left.
struct Handle!{T}
{
    public
    {
        index:      u32
        generation: u32
    }
}

impl Handle
{
    mtd const isNone()->bool => .generation == 0
}

private struct HandleSlot!{T}
{
    #[Swag.View]
    object:     maybe *T
    generation: u32
}

// Gives handles to objects that it does not own.
struct HandleTable!{T}
{
    private slots: Array!{HandleSlot!{T}}
}

impl HandleTable
{
    mtd add(object: *T)->Handle!{T}
        where result from nothing
        where .slots.buffer keeps object
        where ends .slots.buffer
    {
        .slots.add({object, 1})
        return {cast(u32, .slots.count - 1), 1}
    }

    mtd const find(handle: Handle!{T})->maybe *T
    {
        if handle.index >= .slots.count
        {
            return null
        }

        let slot = .slots.opIndexPtr(handle.index)
        return slot.generation == handle.generation ? slot.object : null
    }

    mtd remove(handle: Handle!{T})->bool
    {
        if .find(handle) == null
        {
            return false
        }

        let slot = .slots.opIndexPtr(handle.index)
        slot.object     = null
        slot.generation += 1
        return true
    }
}

// The copies of `Core.Slice`, for the bytes of the cases.
namespace Slice
{
    func copy(target: [..] u8, source: [..] const u8)
    {
        Swag.assert(target.count == source.count)
        Swag.memcpy(target.buffer, source.buffer, target.count)
    }

    func clear(target: [..] u8)->void => Swag.memset(target.buffer, 0, target.count)
}

// The raw calls of `Core.Memory`, without their checks.
namespace Memory
{
    // Releases a value through a function value, as the untyped 'delete' does with the description of its type.
    func releaseValue(value: *u32, release: maybe func(*u32))
        where ends value
    {
        if release
        {
            release(value)
        }
    }

    func copy(destination: [*] void, source: [*] const void, size: u64)->void => Swag.memcpy(destination, source, size)
    func copyOverlapping(destination: [*] void, source: [*] const void, size: u64)->void => Swag.memmove(destination, source, size)
    func compare(left, right: [*] const void, size: u64)->s32 => Swag.memcmp(left, right, size)
    func clear(dest: [*] void, size: u64)->void => Swag.memset(dest, 0, size)
    func set(dest: [*] void, value: u8, size: u64)->void => Swag.memset(dest, value, size)

    // Runs `stmt` with `allocator` installed as the context allocator, then restores the previous one.
    //
    // The previous allocator also comes back when an error leaves `stmt`.
    #[Swag.Macro]
    func withAllocator(allocator: maybe Swag.IAllocator, stmt: #code)
    {
        // The context also carries the raised error, so it stays the same one through the statement.
        let context  = Swag.getContext()
        let previous = context.allocator
        defer context.allocator = previous
        context.allocator = allocator

        #inject(stmt)
    }

    // Installs the default allocator of the thread as the context allocator until the end of the calling scope.
    //
    // A table that the whole process shares fills with this: what its first caller puts there must live longer than the
    // allocator that this caller happens to have.
    #[Swag.Mixin]
    func useProcessAllocator()
    {
        let processContext    = Swag.getContext()
        let previousAllocator = processContext.allocator
        defer processContext.allocator = previousAllocator
        processContext.allocator = processContext.defaultAllocator
    }

    // Runs `stmt` with the temporary allocator installed as the context allocator, then restores the previous one.
    #[Swag.Macro]
    func withTemporaryAllocator(stmt: #code)
    {
        withAllocator(Swag.getContext().tempAllocator)
        {
            #inject(stmt)
        }
    }

    func new!{T}()->*T
    {
        let object = cast(*T, allocateBytes(#sizeof(T)))
        Swag.init(object, 1)
        return object
    }

    func delete!{T}(object: maybe *T)
        where ends object
        where drops T
    {
        if object
        {
            Swag.drop(object)
            freeBytes(cast(*void, object), #sizeof(T))
        }
    }
}

// Gives a number to an object.
interface IDigest
{
    mtd const digest()->u32
}

func digestOf(object: IDigest)->u32 => object.digest()

// Puts the smallest element first.
func sortFirst!{T}(list: *Array!{T})
    where ends list
{
    for i in 1 until list.count
    {
        if list.toSlice()[i] < list.toSlice()[0]
        {
            swap(ref list.toSlice()[i], ref list.toSlice()[0])
        }
    }
}

// Calls a method by its name, whatever the type of the object is.
func measured!{T}(object: *const T)->u64 => object.measure()

// Does the same for the object that a field of this one shows.
func ownerMeasured!{T}(object: *const T)->u64 => object.owner.measure()
