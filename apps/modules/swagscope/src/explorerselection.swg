#global internal

using Core

// The files chosen together in the Explorer, in the order they were chosen.
//
// A cell asks whether it is chosen each time it is painted, and every reading of the choice asks
// it of the whole listing, so the entries are hashed beside their order: choosing a folder of
// thousands of files must not cost a scan of the choice per file.
struct ExplorerSelection
{
    order:   Array!{u64}
    members: HashSet!{u64}
}

impl ExplorerSelection
{
    mtd const isEmpty()->bool => .order.isEmpty()
    mtd const contains(index: u64)->bool => .members.contains(index)

    // Returns the entry chosen last. The selection must not be empty.
    mtd const last()->u64 => .order.back()

    // Chooses the entry `index`, which keeps its place when it is chosen already.
    mtd add(index: u64)
        where ends .order
    {
        if .members.contains(index)
        {
            return
        }

        .members.add(index)
        .order.add(index)
    }

    mtd remove(index: u64)
    {
        .members.remove(index)
        .order.removeOrdered(index)
    }

    mtd clear()
    {
        .members.clear()
        .order.clear()
    }
}
