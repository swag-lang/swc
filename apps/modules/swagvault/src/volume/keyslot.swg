#global #[Swag.StrictSafety]

using Core

// One key slot: an independent way to unwrap the same master key.
//
// The encryption keys are derived from a random master key, never from a
// password. A password only ever unwraps that master key, which is what makes
// changing a password a hundred-byte write instead of a rewrite of the whole
// container, and what allows several passwords to coexist.
//
// One random salt at the start of the slot area feeds every password derivation.
// A password therefore costs one Argon2id call and can try every slot with cheap
// authenticated opens. Each slot keeps a random prefix at the same position as
// that salt, so the area carries no structural distinction.
struct KeySlot
{
    nonce:   [Crypto.NonceSize] u8
    wrapped: [Crypto.MasterKeySize] u8     // The master key, sealed by the container-wide password key.
    tag:     [Crypto.TagSize] u8
}

const KeySlotPlainSize = Crypto.NonceSize + Crypto.MasterKeySize + Crypto.TagSize

// Slots use a fixed width so the headers and every data block stay
// at the same physical offset. The first 32 bytes of each record are random;
// in slot zero those bytes are the container-wide salt.
const KeySlotSize        = 256_u64
const KeySlotCount       = 4_u64
const KeySlotAreaSize    = KeySlotCount * KeySlotSize
const KeySlotPrefixSize  = cast(u64, Crypto.SaltSize)
const KeySlotPayloadSize = KeySlotSize - KeySlotPrefixSize

#assert(KeySlotCount == 4)

// Record kind mixed into the nonce and the associated data of a wrapped key.
const KeySlotKind = 8_u32

// Bit that marks the slot at `index` as holding a password, in the mask the
// volume header carries.
func keySlotBit(index: u64)->u32 => cast(u32, (1_u64 << index))

// The byte range one slot owns after its uniformly random prefix.
func keySlotPayloadOffset(index: u64)->u64 => KeySlotAreaOffset + index * KeySlotSize + KeySlotPrefixSize

// Maps a uniformly random word onto the four physical slots without bias.
func keySlotIndex(random: u64)->u64 => random & (KeySlotCount - 1)

// Returns a slot index drawn from the system's secure random generator.
func randomKeySlotIndex()->u64 fail
{
    var random: [4] u8
    try Core.Crypto.randomBytes(random)
    return keySlotIndex(Crypto.load32(random))
}

impl KeySlot
{
    // Builds a slot that unwraps `master` with the container-wide password key.
    func create(slotKey, master: [..] const u8, index: u64)->KeySlot fail
    {
        Swag.assert(slotKey.count == Crypto.KeySize)
        Swag.assert(master.count == Crypto.MasterKeySize)

        var result: #returntype
        try Core.Crypto.randomBytes(result.nonce)
        try Core.Crypto.chacha20Poly1305Seal(slotKey, result.nonce, master, Crypto.associatedData(KeySlotKind, index), result.wrapped, result.tag)
        return result
    }

    // Unwraps the master key into `master`, reporting whether this slot belongs
    // to the already-derived password key.
    mtd const unwrapKey(slotKey: [..] const u8, index: u64, master: [..] u8)->bool fail
        where lends master
    {
        Swag.assert(slotKey.count == Crypto.KeySize)
        Swag.assert(master.count == Crypto.MasterKeySize)
        return try Core.Crypto.chacha20Poly1305Open(slotKey, .nonce, .wrapped, .tag, Crypto.associatedData(KeySlotKind, index), master)
    }

    // Serializes the authenticated payload after the slot's random prefix.
    mtd const encode()->[KeySlotPayloadSize] u8 fail
    {
        var result: #returntype
        try Core.Crypto.randomBytes(result)

        var offset = 0_u64
        Slice.copy(result[offset until offset + Crypto.NonceSize], .nonce)
        offset += Crypto.NonceSize
        Slice.copy(result[offset until offset + Crypto.MasterKeySize], .wrapped)
        offset += Crypto.MasterKeySize
        Slice.copy(result[offset until offset + Crypto.TagSize], .tag)
        return result
    }

    // Rebuilds a slot from its on-disk payload. Any byte pattern decodes: an
    // unused slot simply fails to unwrap.
    func decode(record: [..] const u8)->KeySlot
    {
        Swag.assert(record.count == KeySlotPayloadSize)

        var result: #returntype
        var offset = 0_u64
        Slice.copy(result.nonce, record[offset until offset + Crypto.NonceSize])
        offset += Crypto.NonceSize
        Slice.copy(result.wrapped, record[offset until offset + Crypto.MasterKeySize])
        offset += Crypto.MasterKeySize
        Slice.copy(result.tag, record[offset until offset + Crypto.TagSize])
        return result
    }

    // Wipes the wrapped master key and its nonce.
    mtd clear()
    {
        Core.Crypto.secureClear(.wrapped)
        Core.Crypto.secureClear(.nonce)
    }
}
