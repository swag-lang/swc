#global #[Swag.StrictSafety]
#global private
using Core

// Right, all of them: what ended before a place was taken has nothing to do with what is taken after it.

struct Item
{
    name: String
}

struct Box
{
    name:    String
    numbers: Array!{u32}
}

struct Registry
{
    owners: Array!{Own!{Item}}
}

impl Registry
{
    mtd create(name: string)
        where ends .owners.buffer
    {
        .owners.add(Own!{Item}.create(Item{String.from(name)}))
    }

    mtd release()
        where ends .owners
        where ends any Item
    {
        .owners.clear()
    }
}

func givenByAClosure()
{
    var name = String.from("a")
    name.append("b")
    let give = func|ref name|()->string { return name.toString(); }
    let text = give()
    discard text.count
}

func givenAndTakenAgain()
{
    var name = String.from("a")
    name.append("b")
    let give = func|ref name|()->string { return name.toString(); }
    var text = give()
    discard text.count
    text = name.toString()
    discard text.count
}

func takenAndTakenAgain()
{
    var name = String.from("a")
    name.append("b")
    var text = name.toString()
    discard text.count
    text = name.toString()
    discard text.count
}

func groupAfterARelease() fail
    where ends any Item
{
    var registry: Registry
    registry.create("a")
    registry.release()
    var group: Swag.TaskGroup
    try group.join()
}

func groupAfterAClear() fail
{
    var name = String.from("a")
    name.clear()
    var group: Swag.TaskGroup
    try group.join()
}

func closureAfterARelease()
    where ends any Item
{
    var registry: Registry
    registry.create("a")
    registry.release()
    var box  = Box{name: String.from("a")}
    let give = func|ref box|()->string { return box.name.toString(); }
    let text = give()
    discard text.count
}

func closureOfAnotherOwner()
{
    var name = String.from("a")
    name.clear()
    let other = String.from("b")
    let give  = func|const other|()->string { return other.toString(); }
    let text  = give()
    discard text.count
}

func addedByATask() fail
{
    var box: Box
    let some = box.numbers.toSlice()
    discard some.count
    var group: Swag.TaskGroup
    group.spawn(func|ref box|()
    {
        box.numbers.add(2)
        discard box.numbers[0]
    })

    try group.join()
}

func addedByATaskAlone() fail
{
    var box:   Box
    var group: Swag.TaskGroup
    group.spawn(func|ref box|()
    {
        box.numbers.add(2)
        discard box.numbers[0]
    })

    try group.join()
}

func addedByAClosure()
{
    var box: Box
    let some = box.numbers.toSlice()
    discard some.count
    let add = func|ref box|()
    {
        box.numbers.add(2)
        discard box.numbers[0]
    }

    add()
}

func errorAfterARelease() fail
    where ends any Item
{
    func load() fail {}
    var registry: Registry
    registry.create("a")
    registry.release()
    try load()
}
