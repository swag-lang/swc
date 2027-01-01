#global #[Swag.StrictSafety]
#global public
using Core

struct Child
{
    #[Swag.View]
    callback: maybe func||()
}

struct Holder
{
    #[Swag.View]
    public callback: maybe func||()
    #[Swag.View]
    public other: maybe func||()
    #[Swag.Owns]
    child: maybe *Child
}

impl Holder
{
    mtd opDrop()
        where ends .child
        where drops Child
    {
        .callback = null
        .other    = null
        if let child = .child
        {
            Memory.delete(child)
        }
    }

    // Right: the child receives the closure already in this field.
    mtd publish()
        where .child keeps .callback
    {
        let child = unwrap .child
        child.callback = .callback
    }

    // Right: both contracts tell the caller where the replacement comes from.
    mtd replacedFirst()
        where .callback keeps .other
        where .child keeps .callback
    {
        .callback = .other
        let child = unwrap .child
        child.callback = .callback
    }

    // The clause does not name this other closure.
    mtd wrong()
        where .child keeps .callback
    {
        let child = unwrap .child
        child.callback = .other     // swc-expected-error {{strict_err_missing_clause}}
    }
}

// Right: the same contract with separate parameters.
func publishFrom(holder, other: *Holder)
    where holder.child keeps other.callback
{
    let child = unwrap holder.child
    child.callback = other.callback
}

// A choice can carry a different field, even when one arm is the named one.
func chooses(holder: *Holder, useOther: bool)
    where holder.child keeps holder.callback
{
    let child  = unwrap holder.child
    let chosen = useOther ? holder.other : holder.callback
    child.callback = chosen     // swc-expected-error {{strict_err_missing_clause}}
}

// A closure from a different object needs that object's field in the contract.
func otherObject(holder, other: *Holder)
    where holder.child keeps holder.callback
{
    let child = unwrap holder.child
    child.callback = other.callback     // swc-expected-error {{strict_err_missing_clause}}
}

struct Recursive
{
    #[Swag.View]
    callback: maybe func||()
    #[Swag.Owns]
    child: maybe *Recursive
}

impl Recursive
{
    mtd opDrop()
        where ends .child
        where drops Recursive
    {
        .callback = null
        if let child = .child
        {
            Memory.delete(child)
        }
    }

    // Right: the receiver's field, even when the child has the same type.
    mtd publish()
        where .child keeps .callback
    {
        let child = unwrap .child
        child.callback = .callback
    }

}

// The replacement still borrows its original capture after both parent fields are cleared.
func usesReplacementAfterItsEnd()
{
    var holder: Holder
    holder.child = Memory.new!{Child}()
    scope
    {
        var name = String.from("temporary")
        holder.other = func|ref name|() { discard name.length }
        holder.replacedFirst()
        holder.callback = null
        holder.other    = null
    }

    let child = holder.child
    child.callback!()     // swc-expected-error {{strict_err_ended_view}}
}
