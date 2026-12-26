#global export

using Swag

// Finds the field marked with [[Swag.Up]], in the type or in the ones that it starts from with `using`.
#[ConstExpr]
internal func upOffset(type: typeinfo)->u32
{
    let typeStruct = assume cast(*const TypeInfoStruct, type)
    for ref field in typeStruct.fields
    {
        if Reflection.hasAttribute(field, Up)
        {
            return field.offset
        }
    }

    for ref field in typeStruct.usingFields
    {
        let inner = unwrap field.pointedType()
        if inner.kind == .Struct
        {
            let offset = upOffset(inner)
            if offset != U32.Max
            {
                return field.offset + offset
            }
        }
    }

    return U32.Max
}

// Returns whether a type has a field marked with [[Swag.Up]].
#[ConstExpr]
internal func hasUp(type: typeinfo)->bool => upOffset(type) != U32.Max

// Owns the objects of a tree that are directly under another one, and keeps their link to it.
//
// It is a field of the object that owns them, of type `Owner`. `T` has one field marked with [[Swag.Up]], of type
// `maybe *Owner`: it shows the owner as long as the object is here, and is null otherwise. Nothing else
// writes this field. It stays right when the owner is moved.
//
// ```swag
// struct Node
// {
//     #[Swag.Up] parent: maybe *Node
//     children:          Children!{Node}
//     name:              String
// }
//
// let leaf = root.children.addNew(ref root, Node{name: "leaf"})
// ```
#[Swag.Opaque]
struct Children!{T, Owner = T}
{
    private
    {
        items:  Array!{Own!{T}}
        offset: u64     // Bytes from the owner to this field, known since the first object
    }
}

impl Children
{
    // The owner is at another place, but the objects are where they were.
    mtd opPostMove()
    {
        .link()
    }

    mtd opDrop()
        where drops T
        where never writes
    {
        .unlink()
    }

    // Adds an object after the others, and returns it.
    //
    // `owner` is the object that has this field.
    mtd add(owner: *Owner, child: #move Own!{T}, loc = #callerlocation)->*T
        where hasUp(T)
        where result from .items
        where ends .items.buffer => .insertAt(.count(), owner, #move child, loc)

    // Moves `value` to the heap, adds it after the others, and returns it.
    mtd addNew!{D}(owner: *Owner, value: #move D, loc = #callerlocation)->*T
        where hasUp(T)
        where result from .items
        where ends .items.buffer => .add(owner, Own!{T}.create(#move value), loc)

    // Adds an object before the one at `index`, or after the last one, and returns it.
    //
    // `owner` is the object that has this field. Panics when `owner` is `child` or under it, since nobody would own
    // this circle.
    // This is not seen when `Owner` is another type than `T`.
    mtd insertAt(index: u64, owner: *Owner, child: #move Own!{T}, loc = #callerlocation)->*T
        where hasUp(T)
        where result from .items
        where ends .items.buffer
    {
        let place = cast(u64, me)
        let start = cast(u64, owner)
        if place < start or place - start >= #sizeof(Owner)
        {
            Swag.panic("the owner of the children needs to be the object that has them", loc)
        }

        let object = child.getMutable()
        #static if Owner == T
        {
            var above: maybe *T = owner
            while above
            {
                if above == object
                {
                    Swag.panic("an object cannot be put inside itself", loc)
                }

                above = deref Children.linkOf(above)
            }
        }

        .offset = place - start
        .items.insertAt(index, #move child)
        deref Children.linkOf(object) = owner
        return object
    }

    // Takes the object at `index` out, keeping the order of the others. Its link to the owner becomes null.
    mtd take(index: u64)->Own!{T}
        where ends .items.buffer
    {
        Debug.safetyBoundCheck(index < .count(), "index out of range")
        var child = #move .items[index]
        .items.removeAtOrdered(index)
        deref Children.linkOf(child.getMutable()) = null
        return #move child
    }

    // Deletes the object at `index`, keeping the order of the others.
    mtd deleteAt(index: u64)
        where ends .items.buffer
    {
        discard .take(index)
    }

    // Deletes every object. The links to the owner are all null before the first one ends.
    mtd clear()
        where ends .items.buffer
    {
        .unlink()
        .items.clear()
    }

    // Returns the number of objects.
    mtd const count()->u64 => .items.count

    // Returns whether there is no object.
    mtd const isEmpty()->bool => .items.count == 0

    // Returns the object at `index`.
    mtd const at(index: u64)->*const T
        where result from .items => .items.opIndexPtr(index).get()

    // Returns the object at `index` for modification.
    mtd atMutable(index: u64)->*T
        where result from .items => .items.opIndexPtr(index).getMutable()

    // Returns the index of an object, compared by address, or `Swag.U64.Max` when it is not here.
    mtd const indexOf(child: *const T)->u64
    {
        for i in .count() where .at(i) == child
        {
            return i
        }

        return U64.Max
    }

    private
    {
        // Returns the address of the link that an object has to its owner.
        func linkOf(child: *T)->*maybe *Owner
        {
            return cast(*maybe *Owner, cast([*] u8, child) + upOffset(T))
        }

        mtd link()
        {
            let owner = cast(*Owner, cast([*] u8, me) - .offset)
            for i in .count()
            {
                deref Children.linkOf(.atMutable(i)) = owner
            }
        }

        mtd unlink()
        {
            for i in .count()
            {
                deref Children.linkOf(.atMutable(i)) = null
            }
        }
    }
}
