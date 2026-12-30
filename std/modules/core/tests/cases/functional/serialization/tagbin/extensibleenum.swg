#global private

using Core.Errors

#[Swag.Extensible]
enum ExtensibleStatus: u8 { Idle, Ready }

const ExtensibleRecordId = "a262b99d-d5a8-4fe6-8bd5-5e1bea80c6d9"

#[Serialization.TagBinTypeId(ExtensibleRecordId)]
struct ExtensibleRecord
{
    #[Serialization.TagBinFieldId(1)]
    status: ExtensibleStatus
}

#test
{
    var record = ExtensibleRecord{.Ready}
    let bytes = expect Serialization.TagBin.encodeTyped(ref record, #typeof(ExtensibleRecord))
    expect Serialization.TagBin.decodeTyped(bytes.toSlice(), ref record, #typeof(ExtensibleRecord))
    Swag.require(record.status == .Ready)

    let typeId = expect Guid128.parse(ExtensibleRecordId)
    var valid  = expect Serialization.Value.record(typeId, 0)
    expect valid.addField(1, Serialization.Value.fromU64(0))
    let encoded = expect Serialization.TagBin.encode(ref valid)
    expect Serialization.TagBin.decodeTyped(encoded.toSlice(), ref record, #typeof(ExtensibleRecord))
    Swag.require(record.status == .Idle)

    var wire = expect Serialization.Value.record(typeId, 0)
    expect wire.addField(1, Serialization.Value.fromU64(7))
    let invalid = expect Serialization.TagBin.encode(ref wire)
    requireError(try Serialization.TagBin.decodeTyped(invalid.toSlice(), ref record, #typeof(ExtensibleRecord)), Errors.SerializationError)
}
