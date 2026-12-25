#global #[Swag.StrictSafety]
#global private

// A value given to several tasks lets write one thing, and has a `const` view of another one.

struct Plan
{
    levels: u32
}

struct Leaf
{
    value: u32
}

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

struct Work
{
    #[Swag.View]
    plan: *const Plan
    #[Swag.View]
    leaf: maybe *Leaf
    size: u32
}

struct Shared
{
    #[Swag.View]
    owner: *const Owner
    #[Swag.View]
    leaf: maybe *Leaf
}

func writesTheLeaf(plan: *const Plan, leaf: *Leaf)
{
    let work  = Work{plan, leaf, 1}
    let input = ref work
    var group: Swag.TaskGroup
    group.spawn(func|input|() { if let leaf = input.leaf { leaf.value = 1; } })
    group.spawn(func|input|() { if let leaf = input.leaf { leaf.value = 2; } })     // swc-expected-error {{strict_err_shared_write}}
    catch group.join()
}

// The leaf belongs to the owner, which is not 'const' for its own caller.
func writesWhatTheOwnerShows(owner: *const Owner)
{
    let work  = Shared{owner, owner.shows()}
    let input = ref work
    var group: Swag.TaskGroup
    group.spawn(func|input|() { if let leaf = input.leaf { leaf.value = 1; } })
    group.spawn(func|input|() { if let leaf = input.leaf { leaf.value = 2; } })     // swc-expected-error {{strict_err_shared_write}}
    catch group.join()
}

// Right. The plan is only read, and each task has a leaf of its own.
func readsThePlan(plan: *const Plan, first, second: *Leaf)
{
    let work  = Work{plan, first, 1}
    let other = Work{plan, second, 2}
    let left  = ref work
    let right = ref other
    var group: Swag.TaskGroup
    group.spawn(func|left|() { if let leaf = left.leaf { leaf.value = left.plan.levels; } })
    group.spawn(func|right|() { if let leaf = right.leaf { leaf.value = right.plan.levels; } })
    catch group.join()
}
