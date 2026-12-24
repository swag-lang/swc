#global #[Swag.StrictSafety]
#global public
using Core

// A field with 'Swag.Owns' is released by the 'opDrop' of its struct, and a view of what it owns ends with it.

struct Root
{
    value: u32
}

struct Holder
{
    #[Swag.Owns]
    root: maybe *Root
}

impl Holder
{
    mtd opDrop()
        where ends .root
    {
        #[Swag.Trusted("Only this field owns the object")]
        {
            if .root
            {
                freeBytes(cast(*void, .root), #sizeof(Root))
                .root = null
            }
        }
    }

    // Right.
    mtd const find()->maybe *const Root
        where result from .root => .root

    mtd findSilently(other: *Root)->maybe *Root => .root ? .root : other     // swc-expected-error {{strict_err_wrong_result}}
}

func afterTheEnd()->u32
{
    var root: maybe *const Root
    scope
    {
        let holder = Holder{}
        root = holder.find()
    }

    return root ? root.value : 0     // swc-expected-error {{strict_err_ended_view}}
}

func afterTheReplacement(holder: *Holder)->u32
    where ends holder.root
{
    let root = holder.find()
    deref holder = Holder{}
    return root ? root.value : 0     // swc-expected-error {{strict_err_ended_view}}
}

// Right.
func beforeTheEnd(holder: *const Holder)->u32
{
    let root = holder.find()
    return root ? root.value : 0
}
