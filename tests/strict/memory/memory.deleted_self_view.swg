#global #[Swag.StrictSafety]
#global public

using Core

struct LabelView
{
    text: string = ""
}

struct LabelOwner
{
    text:  String
    label: LabelView
}

// The label ends with the whole owner that holds it.
func deleteOwner(owner: *LabelOwner)
    where ends owner
    where drops LabelOwner
{
    Memory.delete(owner)
}

#test
{
    let owner = Memory.new!{LabelOwner}()
    owner.text       = String.from("held text")
    owner.label.text = owner.text.toString()
    Swag.require(owner.label.text == "held text")
    deleteOwner(owner)
}
