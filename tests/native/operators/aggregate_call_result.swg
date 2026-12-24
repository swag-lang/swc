#global private

var Drops: u32

struct Owner
{
    value:  u64
    pad:    [3] u64
    buffer: maybe *u64
}

impl Owner
{
    mtd opDrop()
    {
        Swag.assert(.value == 42 and .buffer == ref .value)
        Drops += 1
    }

    mtd opPostCopy() { .buffer = ref .value }
    mtd opPostMove() { .buffer = ref .value }
}

struct Settings
{
    preset: u8
    level:  u8
    value:  Owner
}

struct Request
{
    source:   Owner
    stage:    Owner
    kind:     u32
    settings: Settings
}

func makeOwner()->Owner
{
    var result: #returntype
    result.value  = 42
    result.buffer = ref result.value
    return result
}

func makeSettings()->Settings => {preset: 1, level: 2, value: makeOwner()}
func makeRequest()->Request => {source: makeOwner(), stage: makeOwner(), kind: 3, settings: makeSettings()}

// Inlined call results move into fields even when their storage has no pending drop.
// Copying a field out of the returned aggregate still leaves the aggregate to be dropped.
#test
{
    Drops = 0
    scope
    {
        let settings = makeRequest().settings
        Swag.require(settings.value.value == 42 and settings.value.buffer == ref settings.value.value)
        Swag.require(settings.preset == 1 and settings.level == 2)
        Swag.require(Drops == 3)
    }
    Swag.require(Drops == 4)
}
