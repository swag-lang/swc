#global #[Swag.StrictSafety]
#global internal

// What the system reads, and nothing here does: no code of this module names the block.
struct GivenPart
{
    #[Swag.View]
    givenBytes: maybe [*] u8
    givenCount: u64
}
