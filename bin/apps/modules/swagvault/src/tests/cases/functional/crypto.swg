#global if #command == Swag.CompilerCommand.Test
#global private

using Core

func testMasterKey(seed: u8)->[Crypto.MasterKeySize] u8
{
    var result: #returntype
    for i in Crypto.MasterKeySize
    {
        result[i] = cast(u8, ((i * 7 + seed) & 0xFF))
    }

    return result
}

#test
{
    // A record is bound to its key, its kind, and its position, so it cannot be
    // moved, duplicated, or replayed from another offset.
    let master = testMasterKey(1)
    var keys   = expect Crypto.deriveKeys(master)

    let plain:  [6] u8 = [1, 2, 3, 4, 5, 6]
    var nonce:  [Crypto.NonceSize] u8
    var cipher: [6] u8
    var tag:    [Crypto.TagSize] u8
    expect Crypto.seal(ref keys, 7, 11, plain, nonce, cipher, tag)
    Swag.require(not Slice.equals(cipher, plain))

    var opened: [6] u8
    var authenticated = expect Crypto.open(ref keys, 7, 11, nonce, cipher, tag, opened)
    Swag.require(authenticated)
    Swag.require(Slice.equals(opened, plain))

    cipher[0]     ^= 1
    authenticated = expect Crypto.open(ref keys, 7, 11, nonce, cipher, tag, opened)
    Swag.require(not authenticated)
    cipher[0]     ^= 1
    tag[Crypto.TagSize - 1] ^= 1
    authenticated = expect Crypto.open(ref keys, 7, 11, nonce, cipher, tag, opened)
    Swag.require(not authenticated)
    tag[Crypto.TagSize - 1] ^= 1
    nonce[0]      ^= 1
    authenticated = expect Crypto.open(ref keys, 7, 11, nonce, cipher, tag, opened)
    Swag.require(not authenticated)
    nonce[0]      ^= 1
    authenticated = expect Crypto.open(ref keys, 8, 11, nonce, cipher, tag, opened)
    Swag.require(not authenticated)
    authenticated = expect Crypto.open(ref keys, 7, 12, nonce, cipher, tag, opened)
    Swag.require(not authenticated)

    // Another master key never opens the same record.
    var otherKeys = expect Crypto.deriveKeys(testMasterKey(2))
    authenticated = expect Crypto.open(ref otherKeys, 7, 11, nonce, cipher, tag, opened)
    Swag.require(not authenticated)

    var shortNonce: [Crypto.NonceSize - 1] u8
    authenticated = expect Crypto.open(ref keys, 7, 11, shortNonce, cipher, tag, opened)
    Swag.require(not authenticated)

    keys.clear()
    for byte in keys.record
    {
        Swag.require(byte == 0)
    }

    for byte in keys.locator
    {
        Swag.require(byte == 0)
    }

    otherKeys.clear()
}

#test
{
    // The record key and the locator key are derived from the same master key
    // but are unrelated, and each one is reproducible.
    let master = testMasterKey(3)
    var first  = expect Crypto.deriveKeys(master)
    var second = expect Crypto.deriveKeys(master)
    Swag.require(Slice.equals(first.record, second.record))
    Swag.require(Slice.equals(first.locator, second.locator))
    Swag.require(not Slice.equals(first.record, first.locator))

    var different = expect Crypto.deriveKeys(testMasterKey(4))
    Swag.require(not Slice.equals(first.record, different.record))
    Swag.require(not Slice.equals(first.locator, different.locator))

    let locator = expect Crypto.recordLocator(first.locator, 3, 0)
    Swag.require(Slice.equals(locator, expect Crypto.recordLocator(first.locator, 3, 0)))
    Swag.require(not Slice.equals(locator, expect Crypto.recordLocator(first.locator, 3, 1)))
    Swag.require(not Slice.equals(locator, expect Crypto.recordLocator(first.locator, 4, 0)))
    Swag.require(not Slice.equals(locator, expect Crypto.recordLocator(first.record, 3, 0)))

    first.clear()
    second.clear()
    different.clear()
}

#test
{
    // A key slot wraps the master key under the key derived once for the whole
    // slot area. Wrapped bytes never repeat because each slot draws a fresh nonce.
    let master        = testMasterKey(5)
    let password      = cast([..] const u8, "slot password")
    let wrongPassword = cast([..] const u8, "slot passwore")
    let salt: [Crypto.SaltSize] u8 = [11]
    var slotKey       = expect Crypto.deriveSlotKey(password, salt)
    var wrongSlotKey  = expect Crypto.deriveSlotKey(wrongPassword, salt)

    var slot  = expect KeySlot.create(slotKey, master, 0)
    var other = expect KeySlot.create(slotKey, master, 0)
    Swag.require(not Slice.equals(slot.wrapped, other.wrapped))

    var unwrapped: [Crypto.MasterKeySize] u8
    Swag.require(expect slot.unwrapKey(slotKey, 0, unwrapped))
    Swag.require(Slice.equals(unwrapped, master))

    // The slot index is bound into the record, so a slot cannot be copied to
    // another position.
    Swag.require(not (expect slot.unwrapKey(slotKey, 1, unwrapped)))

    Swag.require(not (expect slot.unwrapKey(wrongSlotKey, 0, unwrapped)))

    // A slot survives a round trip through its on-disk record, padding included.
    let record = expect slot.encode()
    Swag.require(record.count == KeySlotPayloadSize)
    var decoded = KeySlot.decode(record)
    Swag.require(expect decoded.unwrapKey(slotKey, 0, unwrapped))
    Swag.require(Slice.equals(unwrapped, master))

    // Two encodings of the same slot differ only in their random padding.
    let again = expect slot.encode()
    Swag.require(not Slice.equals(record, again))
    Swag.require(Slice.equals(record[0 until KeySlotPlainSize], again[0 until KeySlotPlainSize]))

    // Pure noise decodes without failing and simply does not unwrap, which is
    // what makes an unused slot indistinguishable from a used one.
    var noise: [KeySlotPayloadSize] u8
    expect Core.Crypto.randomBytes(noise)
    var fromNoise = KeySlot.decode(noise)
    Swag.require(not (expect fromNoise.unwrapKey(slotKey, 0, unwrapped)))

    slot.clear()
    other.clear()
    decoded.clear()
    fromNoise.clear()
    Core.Crypto.secureClear(slotKey)
    Core.Crypto.secureClear(wrongSlotKey)
    Core.Crypto.secureClear(unwrapped)
}

#test
{
    // Version 1 uses one fixed KDF profile. Derivation is reproducible and both
    // the password and the common salt contribute to the resulting key.
    let password = cast([..] const u8, "profiles")
    let differentPassword = cast([..] const u8, "profilet")
    let salt: [Crypto.SaltSize] u8 = [17]
    let differentSalt: [Crypto.SaltSize] u8 = [18]

    var first             = expect Crypto.deriveSlotKey(password, salt)
    var second            = expect Crypto.deriveSlotKey(password, salt)
    var withOtherPassword = expect Crypto.deriveSlotKey(differentPassword, salt)
    var withOtherSalt     = expect Crypto.deriveSlotKey(password, differentSalt)
    Swag.require(Slice.equals(first, second))
    Swag.require(not Slice.equals(first, withOtherPassword))
    Swag.require(not Slice.equals(first, withOtherSalt))
    Core.Crypto.secureClear(first)
    Core.Crypto.secureClear(second)
    Core.Crypto.secureClear(withOtherPassword)
    Core.Crypto.secureClear(withOtherSalt)
}
