#global #[Swag.StrictSafety]
#global if #os == Swag.TargetOs.Linux

// A recording that passes the real 4 GiB. Windows writes the zeros of the hole to the disk, so the file
// is only made where it stays sparse. The small one of `file.rf64.swg` covers every system.
#[Swag.TestTag("stress")]
#test
{
    requireRf64Growth(silenceBytes: 0xFFFF_FF00, shortSizeLimit: Swag.U32.Max - 1)
}
