#global private

// Each detached with subject re-expands an inline index operator in its own context.

struct Items!{T} { buffer: [*] T }
impl Items
{
    #[Swag.Inline]
    mtd opIndexPtr(index: u64)->*T => .buffer + index
}
struct Child { value: u64 }
struct Cell { value: u64, child: Child, hook: maybe func||()->u64 }
struct Owner { cells: Items!{*Cell}, value: u64 = 42 }
func setup(owner: *Owner)
{
    for slot in 3
    {
        with owner.cells[slot]
        {
            .value = slot
            .hook  = func|owner|()->u64 { return owner.value }
        }

        with owner.cells[slot].child
        {
            .value = slot + 5
        }
    }
}
#test
{
    var cells: [3] Cell
    var pointers = [ref cells[0], ref cells[1], ref cells[2]]
    var owner    = Owner{cells: {buffer: pointers.buffer}}
    setup(ref owner)
    for slot in 3_u32
    {
        Swag.require(cells[slot].value == slot and
                     cells[slot].child.value == slot + 5 and
                     cells[slot].hook!() == 42)
    }
}
