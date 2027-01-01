#global #[Swag.StrictSafety]
#global namespace Pdf

using Core, Pixel

const InvalidNode = Swag.U32.Max

enum NodeKind
{
    Null
    Boolean
    Integer
    Real
    Name
    String
    Array
    Dictionary
    Reference
}

struct Node
{
    kind:             NodeKind
    integer:          s64
    real:             f64
    boolean:          bool
    text:             String
    values:           Array!{u32}
    entries:          HashTable!{String, u32}
    reference:        u32
    stream:           [..] const u8 = []     // Borrows the document input or active inline image data.
    objectNumber:     u32
    objectGeneration: u16
    hasObjectNumber:  bool

    // Generation of an indirect reference. Two objects may carry the same number with
    // different generations, and only the pair names one of them.
    referenceGeneration: u16
}

// Where the cross-reference index says one object is written.
enum XrefKind
{
    Free         // A hole: the number names no object in this revision.
    Offset       // Written in the file, at a byte offset from the header.
    InStream     // Written inside a compressed object stream.
}

struct XrefEntry
{
    kind:          XrefKind
    offset:        u64     // Offset form: where `N G obj` starts.
    container:     u32     // Stream form: object number of the containing object stream.
    indexInStream: u32     // Stream form: position of the object inside that stream.
    generation:    u16
}

// One expanded object stream, kept so the objects sharing it are decompressed once.
//
// The pointer handed out must stay valid while an object is parsed out of it, and parsing one
// object can pull another stream in, so these live in an ArrayPtr rather than in the table.
struct ObjectStream
{
    data:    Array!{u8}
    numbers: Array!{u32}
    offsets: Array!{u64}
    first:   u64
}

struct Type3Stencil
{
    outline: Type3Outline
    bytes:   u64
    stream:  u32
    evenOdd: bool
}

struct JpxPreviewKey
{
    imageKey:      u64
    width, height: s32
}

impl JpxPreviewKey
{
    mtd const opEquals(other: JpxPreviewKey)->bool
    {
        return .imageKey == other.imageKey and .width == other.width and .height == other.height
    }
}

struct FormCommand
{
    offset, size: u32
    first, count: u32
}

struct FormSyntax
{
    commands: Array!{FormCommand}
    operands: Array!{ContentOperand}
    checked:  bool
}

struct PdfParser
{
    bytes:   [..] const u8 = cast([..] const u8, "")
    pos:     u64
    nodes:   Array!{Node}
    objects: HashTable!{u32, u32}

    // Filled by the trailer scan: the catalog and metadata dictionaries the file itself
    // names, and whether it declares a security handler.
    trailerRoot:         u32  = InvalidNode
    catalogId:           u32  = InvalidNode
    trailerInfo:         u32  = InvalidNode
    trailerEncrypt:      u32  = InvalidNode
    trailerId:           u32  = InvalidNode
    isEncrypted:         bool
    encryptionKey:       [32] u8
    encryptionKeyLength: u64
    encryptionRevision:  s64
    encryptionMethod:    String
    stringEncryption:    String
    encryptMetadata:     bool = true

    // Where each object lives, from the file's own cross-reference chain, and how deep the
    // lazy parse currently is. An object is parsed the first time something asks for it, and
    // `objects` is where the parsed node is remembered.
    xref:        HashTable!{u32, XrefEntry}
    objectDepth: u32

    // Set by the repair scan. `objectOffsets` tells where it found each object, `isRepairing` makes a
    // damaged value cost itself and not its container, and `isUnlocked` says that streams can be decrypted.
    hasScanned:           bool
    isRepairing:          bool
    isUnlocked:           bool
    hasExpandedStreams:   bool
    hasUnclosedString:    bool
    valueDepth:           u32
    searchedLengthBytes:  u64
    objectOffsets:        HashTable!{u32, u64}

    objectStreams:     ArrayPtr!{ObjectStream}
    objectStreamIndex: HashTable!{u32, u32}

    optionalContentRead:        bool
    hasOptionalContent:         bool
    optionalContentBaseVisible: bool = true
    optionalContentOverrides:   HashTable!{u32, bool}

    // Images already decoded from this document, keyed by the image object together with the
    // resource dictionary that resolved its color space.
    //
    // A slide deck paints its template on every page and a report repeats its letterhead, so the
    // same object is asked for once per page that shows it. Decoding it again each time is the
    // single largest cost of walking such a document, and the result is byte-identical every
    // time. The pair is the key because a named color space is defined by the resources in
    // force, so the same object under different resources is not the same image.
    retainEncodedStreams: bool
    imageCache:           HashTable!{u64, ImageReference}
    deviceImageCache:     HashTable!{u32, ImageReference}
    stencilPlanes:        HashTable!{u32, SamplePlane}
    tintedStencils:       HashTable!{StencilImageKey, ImageReference}
    imageCacheBytes:      u64

    sampledPaintTints: HashTable!{u32, SampledTint}

    // Reduced resolutions belong to the dimensioned raster call. The native cache remains
    // available to readers and editors of full-size pages.
    jpxPreviewScale: f32

    // Set while a reader returns partial pages: an image, form, font or content stream that
    // cannot be decoded is recorded on the page as an omission instead of failing the page.
    keepPartial:          bool
    jpxPreviewCache:      HashTable!{JpxPreviewKey, ImageReference}
    jpxPreviewCacheBytes: u64

    // Fonts keep per-object encoding and widths, and share the immutable program streams.
    fontCache:    HashTable!{u32, FontResource}
    fontPrograms: HashTable!{u32, FontProgram}

    // Soft mask groups already decoded, keyed by the group object and the transform it was
    // established under.
    //
    // A drop shadow is one mask group per shadowed object, and a template repeating a shadowed
    // element can reuse the decoded group. The key includes the transform that remains after
    // extracting any integral translation, along with the coverage mode and backdrop.
    softMaskCache:       HashTable!{SoftMaskKey, SoftMaskGroup}
    maskedShadingPixels: u64
    maskedShadingCount:  u32

    // Work spent compositing isolated forms on this page, including nested groups.
    isolatedGroupPixels: u64
    isolatedGroupCount:  u32
    isolatedGroupMarks:  u64

    // A form's decoded content is independent of the resources and transform at each use.
    formContentCache: HashTable!{u32, Array!{u8}}
    formContentBytes: u64
    formSyntaxCache:  HashTable!{u32, FormSyntax}

    // Type3 glyphs retain one path per stencil in the current page. Indices keep the objects
    // stable while the hash table grows, and the budgets bound copying and program replay.
    type3StencilIndex: HashTable!{u32, u32}
    type3Stencils:     ArrayPtr!{Type3Stencil}
    type3StencilBytes: u64
    type3PlacedBytes:  u64
    type3Bytes:        u64
}

// How much decoded image data one document keeps.
//
// The cache exists to stop a repeated image being decoded once per page, not to hold a whole
// document's rasters: past this, a document with many distinct large images would trade an
// unbounded amount of memory for pages it has already left behind.
const MinImageCacheBudget = 64 * 1024 * 1024_u64

func imageCacheBudget()->u64 => Hardware.memoryShare(MinImageCacheBudget)

// Limit the retained buffers and hash slots for decoded form contents.
const MinFormContentCacheBudget = 4 * 1024 * 1024_u64

func formContentCacheBudget()->u64 => Hardware.memoryShare(MinFormContentCacheBudget)

// Returns the cache key of one decoded image.
func imageCacheKey(imageId, resourcesId: u32)->u64 => (cast(u64, imageId) << 32) | cast(u64, resourcesId)
