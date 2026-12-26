#global #[Swag.StrictSafety]
#global internal

// A part of which a function of the module reads as many bytes as the number says.
struct TakenPart
{
    #[Swag.View]
    takenBytes: maybe [*] u8
    takenCount: u64
}

#[Swag.Trusted("The part has as many bytes as its number says")]
func lastTaken(part: *const TakenPart)->u8 => part.takenBytes ? part.takenBytes[part.takenCount - 1] : 0
