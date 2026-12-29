#global #[Swag.StrictSafety]
#global private

// Branch fields can represent negative displacements in checked builds.
#test
{
    var thumb: [4] u8 = [0x00, 0xF0, 0x00, 0xF8]
    Compress.Filters.armThumb(thumb)
    Swag.require(thumb == [0xFF, 0xF7, 0xFE, 0xFF])

    var powerPc: [8] u8 = [0, 0, 0, 0, 0x48, 0, 0, 1]
    Compress.Filters.powerPc(powerPc)
    Swag.require(powerPc == [0, 0, 0, 0, 0x4B, 0xFF, 0xFF, 0xFD])

    var sparc: [8] u8 = [0, 0, 0, 0, 0x40, 0, 0, 0]
    Compress.Filters.sparc(sparc)
    Swag.require(sparc == [0, 0, 0, 0, 0x7F, 0xFF, 0xFF, 0xFF])

    var arm64: [4100] u8
    arm64[4099] = 0x90
    Compress.Filters.arm64(arm64)
    Swag.require(arm64[4096] == 0xE0 and arm64[4097] == 0xFF and arm64[4098] == 0xFF and arm64[4099] == 0xF0)
}
