#global private

using Core

struct HeldItem
{
    text:  String
    items: Array!{u64}
    next:  maybe *HeldItem
}

// The blocks of a memory never overlap, are aligned, and come back when they are free.
#test
{
    let memory = unwrap Driver.HeldMemory.make(Hash.xxHash64(cast([..] const u8, Format.toString("%", Guid64.random()).toString())))
    defer memory.drop()
    let allocator = memory.allocator()
    var dice      = IrDice{7}

    struct Block { address: *u8, size: u64, mark: u8, }

    var blocks:  Array!{Block}
    var largest: u64
    for i in 20000
    {
        let isLarge = i % 16 == 0
        let size    = 1 + dice.below(isLarge ? 300_000 : 700)
        if blocks.count < 400
        {
            let block = Block{cast(*u8, Memory.alloc(size, allocator)), size, cast(u8, i & 0xFF)}
            Swag.require(memory.holds(cast(u64, block.address)) and cast(u64, block.address) & 15 == 0)
            Swag.memset(cast([*] void, block.address), block.mark, size)
            blocks.add(block)
            continue
        }

        let place = dice.below(cast(u32, blocks.count))
        let block = blocks[place]
        for byte in Swag.makeSlice(cast([*] const u8, block.address), block.size)
        {
            Swag.require(byte == block.mark)
        }

        Memory.free(block.address, block.size, allocator)
        blocks.removeAt(place)
        largest = Math.max(largest, memory.bytes())
    }

    // Four hundred blocks take less than ten megabytes.
    Swag.require(largest < 0x200_0000)
}

// A file gives back what it was written from, at the same address, and the memory then only lends.
#test
{
    let path = Path.combine(Env.getSpecialDirectory(Env.SpecialDirectory.Temp), Format.toString("swag_held_%", Guid64.random()))
    defer { discard catch File.delete(path) }
    let key      = Hash.xxHash64(cast([..] const u8, Format.toString("%", Guid64.random()).toString()))
    let memory   = unwrap Driver.HeldMemory.make(key)
    let context  = Swag.getContext()
    let previous = context.allocator
    context.allocator = memory.allocator()
    let first = Memory.new!{HeldItem}()
    first.text = "a text that is too long to be kept in the string itself, and that needs a block"
    first.next = Memory.new!{HeldItem}()
    for i in 10000_u64
    {
        first.next.items.add(i)
    }

    memory.setContent(first)
    context.allocator = previous
    memory.close()
    Swag.require(memory.save(path))

    // What is written can still be read and changed, and the file does not follow.
    Swag.require(first.text.startsWith("a text that") and first.next.items[9999] == 9999)
    first.next.items[9999] = 1
    Swag.require(first.next.items[9999] == 1 and first.next.items[9998] == 9998)
    memory.drop()

    Swag.require(Driver.HeldMemory.read(path, key + 1) == null)
    let again = unwrap Driver.HeldMemory.read(path, key)
    let item  = cast(*HeldItem, unwrap again.content())
    Swag.require(cast(u64, item) == cast(u64, first))
    Swag.require(item.text.startsWith("a text that") and
                 item.next!.items.count == 10000 and
                 item.next!.items[9999] == 9999)

    // What grows now leaves the memory, which stays as it is.
    let size = again.bytes()
    for i in 100000_u64
    {
        item.next!.items.add(i)
    }

    Swag.require(again.bytes() == size and not again.holds(cast(u64, item.next!.items.storage())))
    Swag.require(item.next!.items[9999] == 9999 and item.next.items[109999] == 99999)
    item.next.items.free()
    Swag.require(again.bytes() == size)

    // Two of them cannot be at the same place, and a file that was cut is no memory.
    Swag.require(Driver.HeldMemory.read(path, key) == null)
    let bytes = expect File.readAllBytes(path)
    let half  = Format.toString("%.half", path)
    defer { discard catch File.delete(half) }
    expect File.writeAllBytes(half, bytes.toSlice()[0 until bytes.count / 2])
    again.drop()
    Swag.require(Driver.HeldMemory.read(half, key) == null)
    let last = unwrap Driver.HeldMemory.read(path, key)
    defer last.drop()
    let items = ref cast(*HeldItem, unwrap last.content()).next!.items
    Swag.require(items.count == 10000)

    // Room for one more item is enough to leave the pages of the file, even where the block has that room.
    items.reserve(items.capacity + 1)
    Swag.require(not last.holds(cast(u64, items.storage())) and items.count == 10000 and items[9999] == 9999)
}

// What a program asks for is its own, even when it starts from the imports that another one
// lowered: that one, and the strings it passed, may be gone.
#test
{
    var lowering = Lowering{}
    lowering.startImports([], LoweringOptions{sourceRoot: "first/root"})
    lowering.startOwn([], LoweringOptions{sourceRoot: "second/root"})
    Swag.require(lowering.program.sourceRoot == "second/root")
}
