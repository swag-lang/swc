#global #[Swag.StrictSafety]
#global public

using Core

// Stores one opaque metadata record associated with an image.
//
// Codecs use `signature` and `tag` to identify a record and keep `value` as its
// format-specific byte payload. Unknown records can therefore survive a
// decode/encode round trip without Pixel interpreting their contents.
//
// Structured TagBin payloads are decoded through the statically requested type, so the
// source type name is not part of this record's persisted identity.
#[Core.Serialization.TagBinTypeId("04e85c7d-7a41-405f-8bf5-983105cff280")]
struct ImageMetadata
{
    public
    {
        #[Core.Serialization.Key("signature")]
        #[Core.Serialization.TagBinFieldId(1)]
        signature: u32     // Codec-defined signature or namespace identifier.

        #[Core.Serialization.Key("tag")]
        #[Core.Serialization.TagBinFieldId(2)]
        tag: Array!{u8}     // Owned byte tag that identifies the record within `signature`.

        #[Core.Serialization.Key("value")]
        #[Core.Serialization.TagBinFieldId(3)]
        value: Array!{u8}     // Owned, codec-defined payload bytes.
    }
}

impl ImageMetadata
{
    // Compares metadata lexicographically by signature, tag, then value.
    mtd const opCompare(other: ImageMetadata)->s32
    {
        let sigCmp = .signature <=> other.signature
        if sigCmp
        {
            return sigCmp
        }

        let tagCmp = compareBytes(.tag.toSlice(), other.tag.toSlice())
        return tagCmp ? tagCmp : compareBytes(.value.toSlice(), other.value.toSlice())
    }

    // Compares two byte strings lexicographically: a prefix comes before what it starts.
    private func compareBytes(left, right: [..] const u8)->s32
    {
        for index in Math.min(left.count, right.count) where left[index] != right[index]
        {
            return left[index] <=> right[index]
        }

        return left.count <=> right.count
    }

    // Reports whether the tag exactly matches `val`, including its length.
    mtd const isTag(val: [..] const u8)->bool => Slice.equals(val, .tag.toSlice())

    // Borrows the metadata value as a read-only slice.
    //
    // The slice remains valid until this record is mutated or released.
    mtd const toSlice()->[..] const u8 => .value.toSlice()
}
