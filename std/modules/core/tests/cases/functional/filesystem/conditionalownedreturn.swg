#global #[Swag.StrictSafety]
#global private

using Swag

func resolveOwnedPath(currentName, legacyName: string)->String
{
    let current = Path.combine(currentName)
    let legacy  = Path.combine(legacyName)

    if File.exists(current)
    {
        return current
    }

    return File.exists(legacy) ? legacy : current
}

#test
{
    var allocator: Swag.Allocator
    allocator.setup()
    allocator.configure(false, false, false, false, false)
    var backing: Swag.IAllocator
    #[Swag.Trusted("The allocator is a local of this test: its release runs after what it gave is dropped")]
    {
        backing = ref allocator
    }
    let context = Swag.getContext()
    let originalAllocator        = context.allocator
    context.allocator = backing
    defer context.allocator = originalAllocator

    scope
    {
        let existing = unwrap #curlocation.fileName
        let missing  = Path.combine(existing, ".missing")

        let current = resolveOwnedPath(missing, missing)
        discard Format.toString("allocation after return: %", 1)
        Swag.require(Path.equals(current, missing))

        let legacy = resolveOwnedPath(missing, existing)
        discard Format.toString("allocation after return: %", 2)
        Swag.require(Path.equals(legacy, existing))

        let early = resolveOwnedPath(existing, missing)
        discard Format.toString("allocation after return: %", 3)
        Swag.require(Path.equals(early, existing))
    }

    Swag.require(allocator.stats().countAlloc == 0)
}

#[Swag.NoInline]
func requireConditionalFileRead(fileName, expected: string, strict: bool, allocator: *Swag.Allocator)
{
    let text = strict ? (expect File.readAllText(fileName)) :
               (expect File.readAllText(fileName, encoding: .Utf8))
    Swag.require(allocator.stats().countAlloc > 0)
    Swag.require(Slice.equals(text.toSlice(), expected))
}

// A conditional read releases the owned string after the chosen branch leaves scope.
#test
{
    const Content = "a whole file with heap-owned UTF-8 text"
    #assert(Content.count >= StringSmallSize)
    let fileName = CoreTests.makeFilesystemTestPath("core_file_conditional_owned_return.tmp")
    defer discard catch File.delete(fileName)
    discard expect File.writeAllText(fileName, Content)

    for strict in [false, true]
    {
        var allocator: Swag.Allocator
        allocator.setup()
        allocator.configure(false, false, false, false, false)
        var backing: Swag.IAllocator
        #[Swag.Trusted("The allocator is a local of this test: its release runs after what it gave is dropped")]
        {
            backing = ref allocator
        }
        Memory.withAllocator(backing)
        {
            requireConditionalFileRead(fileName, Content, strict, ref allocator)
        }

        Swag.check(allocator.stats().countAlloc == 0,
                   strict ? "Implicit UTF-8 read retained an allocation" : "Explicit UTF-8 read retained an allocation")
    }
}
