#global #[Swag.StrictSafety]
#global private
using Core

// A value that holds a `const` view gives nothing to write below it, whatever its methods return.

struct Leaf { value: u32 }

struct Owner
{
    #[Swag.Owns]
    leaf: maybe *Leaf
}

impl Owner
{
    mtd opDrop() { .leaf = null; }

    mtd const shows()->maybe *Leaf => .leaf
}

struct Holder
{
    #[Swag.View]
    owner: *const Owner
    kind:  u32
}

impl Holder
{
    mtd const leaf()->maybe *Leaf => .owner.shows()
}

func writesThroughAHolder(owner: *const Owner)
{
    let holder = Holder{owner, 1}
    if let leaf = holder.leaf()
    {
        leaf.value = 1     // swc-expected-error {{strict_err_unguarded_storage}}
    }
}

struct Job
{
    #[Swag.View]
    source: *const Owner
    blocks: Array!{Array!{u8}}
    kind:   u32
}

// Right.
func writesWhatItOwns(source: *const Owner)
{
    var job = Job{source: source}
    job.blocks.resize(1)
    for ref block in job.blocks
    {
        block.toSlice()[0] = 1
    }
}
