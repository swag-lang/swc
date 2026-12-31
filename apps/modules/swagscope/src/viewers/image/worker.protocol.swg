#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Picture.Worker

const Argument       = "--scope-qoi-worker"
const Version        = 1_u16
const MaxInputBytes  = 8 * 1024 * 1024_u64
const MaxRangeBytes  = 64 * 1024_u32
const MaxSide        = 2048_u32
const MaxRasterBytes = MaxSide * MaxSide * 4

// Version 1 accepts one full-size QOI decode and returns top-down RGBA8. All fields are fixed
// little-endian integers. Ready has job zero and an empty body. Every subsequent frame names
// the same nonzero job, and every source reply contains exactly the requested number of bytes.
enum MessageKind: u16
{
    Ready = 1
    Decode
    ReadRange
    SourceBytes
    Raster
    Failure
}

enum Failure: u32
{
    Limit = 1
    UnsupportedFormat
    Decode
}

enum ExitStatus: s32
{
    Completed   = 0
    Unavailable = 72
    Protocol    = 73
    Transport   = 74
}

struct Header
{
    version: u16 = Version
    kind:    u16
    jobId:   u32
    size:    u32
}

struct Request
{
    sourceSize: u64
    maxWidth:   u32
    maxHeight:  u32
}

struct SourceRange
{
    offset:   u64
    size:     u32
    reserved: u32
}

struct Raster
{
    width:  u32
    height: u32
    stride: u32
}

#assert(#sizeof(Header) == 12)
#assert(#sizeof(Request) == 16)
#assert(#sizeof(SourceRange) == 16)
#assert(#sizeof(Raster) == 12)

impl Header
{
    mtd const matches(kind: MessageKind, jobId, size: u32)->bool => .version == Version and .kind == cast(u16, kind) and .jobId == jobId and .size == size
}
