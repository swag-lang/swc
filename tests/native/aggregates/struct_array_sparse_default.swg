#global private

struct Page
{
    before: [2048] u64
    marker: u64 = 0x123456789ABCDEF0
    after:  [2048] u64
}

struct Bank
{
    generation: u8     = 7
    pages:      [3] Page
    label:      string = "ready"
}

#[Swag.NoInline]
func checkBanks(banks: [..] const Bank)
{
    for ref bank in banks
    {
        Swag.require(bank.generation == 7)
        Swag.require(bank.label == "ready")
        for ref page in bank.pages
        {
            Swag.require(page.before[2047] == 0)
            Swag.require(page.marker == 0x123456789ABCDEF0)
            Swag.require(page.after[0] == 0)
        }
    }
}

#test
{
    var banks: [3] Bank
    checkBanks(banks)
    banks[1].pages[1].marker = 0
    Swag.require(banks[0].pages[1].marker == 0x123456789ABCDEF0)
    Swag.require(banks[2].pages[1].marker == 0x123456789ABCDEF0)
}
