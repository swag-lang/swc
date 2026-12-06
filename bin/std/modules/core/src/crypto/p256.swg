#global public
#global namespace Crypto
#global #[Swag.Safety(.Overflow, false)]

// P-256 private scalar and coordinate size in bytes.
public const P256ScalarSize = 32

// P-256 uncompressed public key size in bytes, including the 0x04 prefix.
public const P256PublicKeySize = 65

private struct P256Field
{
    limbs: [4] u64
}

private struct P256Point
{
    x: P256Field
    y: P256Field
    z: P256Field
}

private const P256Modulus: [4] u64 = [
    0xFFFFFFFFFFFFFFFF, 0x00000000FFFFFFFF, 0x0000000000000000, 0xFFFFFFFF00000001]

private const P256Order: [4] u64 = [
    0xF3B9CAC2FC632551, 0xBCE6FAADA7179E84, 0xFFFFFFFFFFFFFFFF, 0xFFFFFFFF00000000]

private const P256ModulusMinusOrder: [4] u64 = [
    0x0C46353D039CDAAE, 0x4319055358E8617B, 0x0000000000000000, 0x0000000000000000]
private const P256MontgomeryOne: [4] u64 = [
    0x0000000000000001, 0xFFFFFFFF00000000, 0xFFFFFFFFFFFFFFFF, 0x00000000FFFFFFFE]

private const P256MontgomeryR2: [4] u64 = [
    0x0000000000000003, 0xFFFFFFFBFFFFFFFF, 0xFFFFFFFFFFFFFFFE, 0x00000004FFFFFFFD]

private const P256OrderMontgomeryR2: [4] u64 = [
    0x83244C95BE79EEA2, 0x4699799C49BD6FA6, 0x2845B2392B6BEC59, 0x66E12D94F3D95620]

private const P256OrderInverseExponent: [4] u64 = [
    0xF3B9CAC2FC63254F, 0xBCE6FAADA7179E84, 0xFFFFFFFFFFFFFFFF, 0xFFFFFFFF00000000]

private const P256OrderWordInverse = 0xCCD1C8AAEE00BC4F_u64

#[Swag.Inline]
private func p256MultiplyAdd(left, right, addend, carry: u64)->{word: u64, carry: u64}
{
    var high: u64
    let word = Swag.mulWide(left, right, addend, carry, ref high)
    return {word, high}
}

private func p256MontgomeryMultiply!{IsField: bool}(left, right: [4] u64)->[4] u64
{
    const Modulus = IsField ? P256Modulus : P256Order
    var temporary: [5] u64
    for multiplier in right
    {
        var carry = 0_u64
        for word in 4
        {
            let product = p256MultiplyAdd(left[word], multiplier, temporary[word], carry)
            temporary[word] = product.word
            carry = product.carry
        }

        let productTop   = temporary[4] + carry
        let productCarry = cast(u64, productTop < carry)
        #static if IsField
        {
            // The prime's least-significant word is 2^64 - 1. Its product
            // cancels word zero, with the reduction factor as the carry.
            let factor  = temporary[0]
            let shifted = factor << 32
            let word1   = temporary[1] + shifted
            let carry1  = (factor >> 32) + cast(u64, word1 < shifted)
            temporary[0] = word1

            // The middle words are 2^32 - 1 and zero. The carry from
            // word zero turns the first product into a single left shift.
            let word2  = temporary[2] + carry1
            let carry2 = cast(u64, word2 < carry1)
            temporary[1] = word2

            // The high word is 2^64 - 2^32 + 1.
            let low   = factor - shifted
            let high  = factor - (factor >> 32) - cast(u64, factor < shifted)
            let sum   = low + temporary[3]
            let word3 = sum + carry2
            temporary[2] = word3
            carry        = high + cast(u64, sum < low) + cast(u64, word3 < sum)
        }
        else
        {
            let reduction = temporary[0] * P256OrderWordInverse
            carry = p256MultiplyAdd(reduction, Modulus[0], temporary[0], 0).carry
            for word in 1 until 4
            {
                let product = p256MultiplyAdd(reduction, Modulus[word], temporary[word], carry)
                temporary[word - 1] = product.word
                carry = product.carry
            }
        }

        // Retain the carry from both top-word additions before shifting off word zero.
        let top = productTop + carry
        temporary[3] = top
        temporary[4] = productCarry + cast(u64, top < carry)
    }

    var difference: [4] u64
    var borrow = 0_u64
    for index in 4
    {
        let word = temporary[index] - Modulus[index]
        difference[index] = word - borrow
        borrow = cast(u64, temporary[index] < Modulus[index]) | cast(u64, word < borrow)
    }

    let useDifference = cast(u64, temporary[4] != 0) | cast(u64, borrow == 0)
    let mask = 0_u64 - useDifference
    var result: #returntype
    for index in 4
    {
        result[index] = (difference[index] & mask) | (temporary[index] & ~mask)

        // These local words are aligned. Atomic stores survive dead-store elimination.
    }

    for word in 4
    {
        Swag.atomicStore(ref temporary[word], 0)
        Swag.atomicStore(ref difference[word], 0)
    }

    Swag.atomicStore(ref temporary[4], 0)
    return result
}

private func p256ToMontgomery(value: P256Field)->P256Field
{
    var result: #returntype
    result.limbs = p256MontgomeryMultiply!{true}(value.limbs, P256MontgomeryR2)
    return result
}

private func p256FromMontgomery(value: P256Field)->P256Field
{
    var result: #returntype
    result.limbs = p256MontgomeryMultiply!{true}(value.limbs, [1, 0, 0, 0])
    return result
}

#[Swag.Inline]
private func p256AddWord(left, right, carry: u64)->{word: u64, carry: u64}
{
    let sum  = left + right
    let word = sum + carry
    return {word, cast(u64, sum < left) | cast(u64, word < sum)}
}

#[Swag.Inline]
private func p256SubtractWord(left, right, borrow: u64)->{word: u64, borrow: u64}
{
    let difference = left - right
    return {difference - borrow, cast(u64, left < right) | cast(u64, difference < borrow)}
}

#[Swag.Inline]
private func p256Reduce(value: P256Field, modulus: [4] u64, high: u64)->P256Field
{
    var reduced: P256Field
    var borrow = 0_u64
    for index in 4
    {
        let difference = p256SubtractWord(value.limbs[index], modulus[index], borrow)
        reduced.limbs[index] = difference.word
        borrow = difference.borrow
    }

    let useReduced = cast(u64, high != 0) | cast(u64, borrow == 0)
    return p256FieldSelect(value, reduced, useReduced != 0)
}

#[Swag.Inline]
private func p256AddMod(left, right: P256Field, modulus: [4] u64)->P256Field
{
    var result: P256Field
    var carry = 0_u64
    for index in 4
    {
        let sum = p256AddWord(left.limbs[index], right.limbs[index], carry)
        result.limbs[index] = sum.word
        carry = sum.carry
    }

    return p256Reduce(result, modulus, carry)
}

#[Swag.Inline]
private func p256SubtractMod(left, right: P256Field, modulus: [4] u64)->P256Field
{
    var result: P256Field
    var borrow = 0_u64
    for index in 4
    {
        let difference = p256SubtractWord(left.limbs[index], right.limbs[index], borrow)
        result.limbs[index] = difference.word
        borrow = difference.borrow
    }

    let mask  = 0_u64 - borrow
    var carry = 0_u64
    for index in 4
    {
        let sum = p256AddWord(result.limbs[index], modulus[index] & mask, carry)
        result.limbs[index] = sum.word
        carry = sum.carry
    }

    return result
}

#[Swag.Inline]
private func p256FieldAdd(left, right: P256Field)->P256Field => p256AddMod(left, right, P256Modulus)

#[Swag.Inline]
private func p256FieldSubtract(left, right: P256Field)->P256Field => p256SubtractMod(left, right, P256Modulus)

#[Swag.Inline]
private func p256FieldMultiply(left, right: P256Field)->P256Field
{
    var result: #returntype
    result.limbs = p256MontgomeryMultiply!{true}(left.limbs, right.limbs)
    return result
}

#[Swag.Inline]
private func p256FieldSquare(value: P256Field)->P256Field => p256FieldMultiply(value, value)

#[Swag.Inline]
private func p256FieldDouble(value: P256Field)->P256Field => p256FieldAdd(value, value)

#[Swag.Inline]
private func p256FieldTriple(value: P256Field)->P256Field => p256FieldAdd(p256FieldDouble(value), value)

private func p256FieldEqual(left, right: P256Field)->bool
{
    var difference = 0_u64
    for index in 4
    {
        difference |= left.limbs[index] ^ right.limbs[index]
    }

    return difference == 0
}

private func p256FieldSelect(left, right: P256Field, selectRight: bool)->P256Field
{
    let mask = Math.Simd.splat(0_u64 - cast(u64, selectRight))
    var result: #returntype
    for pair in 2
    {
        let index  = pair * 2
        let first  = Math.Simd.load(left.limbs.buffer + index)
        let second = Math.Simd.load(right.limbs.buffer + index)
        Math.Simd.store(result.limbs.buffer + index, first ^ ((first ^ second) & mask))
    }

    return result
}

private func p256FieldSquareRepeated(value: P256Field, count: u32)->P256Field
{
    var result = value
    for count
    {
        result = p256FieldSquare(result)
    }

    return result
}

private func p256FieldInverse!{Clear: bool}(value: P256Field)->P256Field
{
    // Build powers with exponents of the form 2^n - 1. The same 30-bit
    // prefix supplies both the leading word and the shortened low word.
    var powers: [5] P256Field
    powers[0] = p256FieldMultiply(p256FieldSquare(value), value)
    powers[1] = p256FieldMultiply(p256FieldSquareRepeated(powers[0], 2), powers[0])
    powers[2] = p256FieldMultiply(p256FieldSquareRepeated(powers[1], 4), powers[1])
    var prefix = p256FieldMultiply(p256FieldSquareRepeated(powers[2], 8), powers[2])
    prefix = p256FieldMultiply(p256FieldSquareRepeated(prefix, 8), powers[2])
    prefix = p256FieldMultiply(p256FieldSquareRepeated(prefix, 4), powers[1])
    prefix = p256FieldMultiply(p256FieldSquareRepeated(prefix, 2), powers[0])

    prefix    = p256FieldSquareRepeated(prefix, 2)
    powers[3] = p256FieldMultiply(prefix, powers[0])
    powers[4] = p256FieldMultiply(prefix, value)

    // Read the exponent p - 2 as eight 32-bit words, most significant first.
    prefix = p256FieldMultiply(p256FieldSquareRepeated(powers[3], 32), value)
    prefix = p256FieldMultiply(p256FieldSquareRepeated(prefix, 128), powers[3])
    prefix = p256FieldMultiply(p256FieldSquareRepeated(prefix, 32), powers[3])
    let result = p256FieldMultiply(p256FieldSquareRepeated(prefix, 32), powers[4])

    #static if Clear
    {
        Crypto.secureClear(powers)
        Crypto.secureClear(Swag.makeSlice(ref prefix, 1))
    }

    return result
}

private func p256OrderAdd(left, right: P256Field)->P256Field => p256AddMod(left, right, P256Order)

private func p256OrderSubtract(left, right: P256Field)->P256Field => p256SubtractMod(left, right, P256Order)

private func p256OrderMultiply(left, right: P256Field)->P256Field
{
    var result: #returntype
    result.limbs = p256MontgomeryMultiply!{false}(left.limbs, right.limbs)
    return result
}

private func p256OrderToMontgomery(value: P256Field)->P256Field
{
    var result: #returntype
    result.limbs = p256MontgomeryMultiply!{false}(value.limbs, P256OrderMontgomeryR2)
    return result
}

private func p256OrderFromMontgomery(value: P256Field)->P256Field
{
    var result: #returntype
    result.limbs = p256MontgomeryMultiply!{false}(value.limbs, [1, 0, 0, 0])
    return result
}

private func p256OrderInverse(value: P256Field)->P256Field
{
    var powers: [16] P256Field
    powers[1] = value
    for index in 2 until powers.count
    {
        powers[index] = p256OrderMultiply(powers[index - 1], value)

        // Every table index comes from the public exponent n - 2.
    }

    var result = powers[P256OrderInverseExponent[3] >> 60]
    for window in 63
    {
        for 4
        {
            result = p256OrderMultiply(result, result)
        }

        let nibbleIndex = 62 - window
        let digit       = (P256OrderInverseExponent[nibbleIndex / 16] >> ((nibbleIndex % 16) * 4)) & 15
        if digit
        {
            result = p256OrderMultiply(result, powers[digit])
        }
    }

    Crypto.secureClear(powers)
    return result
}

#[Swag.Inline]
private func p256ShiftRightOne(value: P256Field, high: u64 = 0)->P256Field
{
    let x0 = value.limbs[0]
    let x1 = value.limbs[1]
    let x2 = value.limbs[2]
    let x3 = value.limbs[3]
    return P256Field{limbs: [(x0 >> 1) | (x1 << 63), (x1 >> 1) | (x2 << 63),
                             (x2 >> 1) | (x3 << 63), (x3 >> 1) | (high << 63)]}
}

private func p256HalfOrderResidue(value: P256Field)->P256Field
{
    if not (value.limbs[0] & 1)
    {
        return p256ShiftRightOne(value)
    }

    var sum   = value
    var carry = 0_u64
    for index in 4
    {
        let word = p256AddWord(value.limbs[index], P256Order[index], carry)
        sum.limbs[index] = word.word
        carry = word.carry
    }

    return p256ShiftRightOne(sum, carry)
}

// Binary inversion is used only for a public, nonzero signature scalar.
// The branch decisions depend on that input. Signing uses p256OrderInverse.
private func p256InvertPublicScalar(value: P256Field)->P256Field
{
    const One = P256Field{limbs: [1, 0, 0, 0]}
    var left       = value
    var right      = P256Field{limbs: P256Order}
    var leftFactor = One
    var rightFactor: P256Field
    while true
    {
        while not (left.limbs[0] & 1)
        {
            left       = p256ShiftRightOne(left)
            leftFactor = p256HalfOrderResidue(leftFactor)
        }

        while not (right.limbs[0] & 1)
        {
            right       = p256ShiftRightOne(right)
            rightFactor = p256HalfOrderResidue(rightFactor)
        }

        if p256FieldEqual(left, One)
        {
            return leftFactor
        }

        if p256FieldEqual(right, One)
        {
            return rightFactor
        }

        // Two odd residuals have an even difference.
        if p256LessThan(left, right.limbs)
        {
            right       = p256ShiftRightOne(p256OrderSubtract(right, left))
            rightFactor = p256HalfOrderResidue(p256OrderSubtract(rightFactor, leftFactor))
        }
        else
        {
            left       = p256ShiftRightOne(p256OrderSubtract(left, right))
            leftFactor = p256HalfOrderResidue(p256OrderSubtract(leftFactor, rightFactor))
        }
    }
}

private func p256OrderReduce(value: P256Field)->P256Field => p256Reduce(value, P256Order, 0)

private func p256WriteInteger(value: P256Field, destination: [..] u8)
{
    let words = cast([*] u64, destination.buffer)
    for index in 4
    {
        words[3 - index] = Math.nativeToBigEndian(value.limbs[index])
    }
}

private func p256LessThan(value: P256Field, bound: [4] u64)->bool
{
    var borrow = 0_u64
    for index in 4
    {
        borrow = p256SubtractWord(value.limbs[index], bound[index], borrow).borrow
    }

    return borrow != 0
}

private func p256ScalarIsValid(value: P256Field)->bool
{
    let nonZero = not p256FieldEqual(value, P256Field{})
    return p256LessThan(value, P256Order) and nonZero
}

private func p256DigestBytes(digest: Hash.Sha256.Digest)->[32] u8
{
    var result: #returntype
    let words = cast([*] u32, result.buffer)
    for index in digest.count
    {
        words[index] = Math.nativeToBigEndian(digest[index])
    }

    return result
}

internal func p256Rfc6979Nonce(privateKey: [..] const u8, digest: [32] u8)->[32] u8
{
    Swag.assert(privateKey.count == P256ScalarSize)
    var key:      [32] u8
    var value:    [32] u8
    var material: [97] u8
    defer
    {
        Crypto.secureClear(key)
        Crypto.secureClear(value)
        Crypto.secureClear(material)
    }

    Memory.set(value.buffer, 1_u8, value.count)
    Swag.memcpy(material.buffer + 33, privateKey.buffer, P256ScalarSize)

    // RFC 6979 bits2octets reduces the SHA-256 digest modulo the group order.
    p256WriteInteger(p256OrderReduce(p256ReadInteger(digest)), material[65 to])
    for marker in [0_u8, 1]
    {
        Swag.memcpy(material.buffer, value.buffer, value.count)
        material[32] = marker
        key          = HmacSha256.compute(key, material)
        value        = HmacSha256.compute(key, value)
    }

    while true
    {
        value = HmacSha256.compute(key, value)
        var candidate = p256ReadInteger(value)
        let valid     = p256ScalarIsValid(candidate)
        Crypto.secureClear(Swag.makeSlice(ref candidate, 1))
        if valid
        {
            let result = value
            return result
        }

        Swag.memcpy(material.buffer, value.buffer, value.count)
        material[32] = 0
        key          = HmacSha256.compute(key, material[until 33])
        value        = HmacSha256.compute(key, value)
    }
}

private func p256ReadInteger(bytes: [..] const u8)->P256Field
{
    let words = cast([*] const u64, bytes.buffer)
    var result: P256Field
    for index in 4
    {
        result.limbs[index] = Math.bigEndianToNative(words[3 - index])
    }

    return result
}

private func p256FieldDecode(bytes: [..] const u8)->P256Field fail
{
    if bytes.count != P256ScalarSize
    {
        fail Errors.BadParameterError{"P-256 coordinates and scalars must be 32 bytes"}
    }

    let coordinate = p256ReadInteger(bytes)
    if not p256LessThan(coordinate, P256Modulus)
    {
        fail Errors.BadParameterError{"P-256 coordinate must be smaller than the field modulus"}
    }

    return p256ToMontgomery(coordinate)
}

private func p256ScalarDecode(bytes: [..] const u8)->P256Field fail
{
    if bytes.count != P256ScalarSize
    {
        fail Errors.BadParameterError{"P-256 private scalar must be 32 bytes"}
    }

    var scalar = p256ReadInteger(bytes)
    if not p256ScalarIsValid(scalar)
    {
        Crypto.secureClear(Swag.makeSlice(ref scalar, 1))
        fail Errors.BadParameterError{"P-256 private scalar must be between 1 and the curve order minus one"}
    }

    return scalar
}

private func p256FieldEncode(value: P256Field, destination: [..] u8)
{
    var ordinary = p256FromMontgomery(value)
    p256WriteInteger(ordinary, destination)
    Crypto.secureClear(Swag.makeSlice(ref ordinary, 1))
}

private func p256Infinity()->P256Point => P256Point{}

private func p256PointSelect(left, right: P256Point, selectRight: bool)->P256Point
{
    var result: #returntype
    result.x = p256FieldSelect(left.x, right.x, selectRight)
    result.y = p256FieldSelect(left.y, right.y, selectRight)
    result.z = p256FieldSelect(left.z, right.z, selectRight)
    return result
}

private func p256PointDouble(point: P256Point)->P256Point
{
    let delta = p256FieldSquare(point.z)
    let gamma = p256FieldSquare(point.y)
    let beta  = p256FieldMultiply(point.x, gamma)
    let alpha = p256FieldTriple(p256FieldMultiply(p256FieldSubtract(point.x, delta), p256FieldAdd(point.x, delta)))

    var result: P256Point
    let alphaSquared = p256FieldSquare(alpha)
    let fourBeta     = p256FieldDouble(p256FieldDouble(beta))
    let eightBeta    = p256FieldDouble(fourBeta)
    result.x = p256FieldSubtract(alphaSquared, eightBeta)

    let gammaSquared      = p256FieldSquare(gamma)
    let eightGammaSquared = p256FieldDouble(p256FieldDouble(p256FieldDouble(gammaSquared)))
    result.y = p256FieldSubtract(p256FieldMultiply(alpha, p256FieldSubtract(fourBeta, result.x)), eightGammaSquared)
    result.z = p256FieldDouble(p256FieldMultiply(point.y, point.z))
    return result
}

private func p256PointAdd(left, right, doubled: P256Point)->P256Point
{
    let z1Squared = p256FieldSquare(left.z)
    let z2Squared = p256FieldSquare(right.z)
    let u1        = p256FieldMultiply(left.x, z2Squared)
    let u2        = p256FieldMultiply(right.x, z1Squared)
    let s1        = p256FieldMultiply(left.y, p256FieldMultiply(right.z, z2Squared))
    let s2        = p256FieldMultiply(right.y, p256FieldMultiply(left.z, z1Squared))
    let zProduct  = p256FieldMultiply(left.z, right.z)
    return p256FinishPointAdd(left, right, doubled, u1, u2, s1, s2, zProduct)
}

#[Swag.Inline]
private func p256FinishPointAdd(left, right, doubled: P256Point, u1, u2, s1, s2, zProduct: P256Field)->P256Point
{
    let h        = p256FieldSubtract(u2, u1)
    let r        = p256FieldSubtract(s2, s1)
    let hSquared = p256FieldSquare(h)
    let hCubed   = p256FieldMultiply(h, hSquared)
    let u1h2     = p256FieldMultiply(u1, hSquared)
    let x3       = p256FieldSubtract(p256FieldSubtract(p256FieldSquare(r), hCubed), p256FieldDouble(u1h2))
    let y3       = p256FieldSubtract(p256FieldMultiply(r, p256FieldSubtract(u1h2, x3)), p256FieldMultiply(s1, hCubed))
    let z3       = p256FieldMultiply(h, zProduct)
    var sum: P256Point
    sum.x = x3
    sum.y = y3
    sum.z = z3

    let infinity = p256Infinity()
    let sameX    = cast(u32, p256FieldEqual(u1, u2))
    let sameY    = cast(u32, p256FieldEqual(s1, s2))
    var result   = p256PointSelect(sum, doubled, (sameX & sameY) != 0)
    result = p256PointSelect(result, infinity, (sameX & (sameY ^ 1)) != 0)
    result = p256PointSelect(result, right, p256FieldEqual(left.z, P256Field{}))
    result = p256PointSelect(result, left, p256FieldEqual(right.z, P256Field{}))
    return result
}

private struct P256AffinePoint
{
    x: P256Field
    y: P256Field
}

private struct P256HomogeneousPoint
{
    x: P256Field
    y: P256Field
    z: P256Field
}

private const P256MontgomeryB = P256Field{limbs: [0xD89CDF6229C4BDDF, 0xACF005CD78843090, 0xE5A220ABF7212ED6, 0xDC30061D04874834]}

#[Swag.Inline]
private func p256HomogeneousToJacobian(point: P256HomogeneousPoint)->P256Point
{
    return {x: p256FieldMultiply(point.x, point.z),
            y: p256FieldMultiply(point.y, p256FieldSquare(point.z)),
            z: point.z}
}

#[Swag.Inline]
private func p256HomogeneousFinishAdd(xx, yy, zz, xy, yz, xz: P256Field)->P256HomogeneousPoint
{
    let mixedZ   = p256FieldTriple(p256FieldSubtract(xz, p256FieldMultiply(P256MontgomeryB, zz)))
    let upper    = p256FieldAdd(yy, mixedZ)
    let lower    = p256FieldSubtract(yy, mixedZ)
    let scaledXZ = p256FieldTriple(p256FieldSubtract(p256FieldSubtract(p256FieldMultiply(P256MontgomeryB, xz), p256FieldTriple(zz)), xx))
    let scaledXX = p256FieldTriple(p256FieldSubtract(xx, zz))

    return {x: p256FieldSubtract(p256FieldMultiply(xy, upper), p256FieldMultiply(yz, scaledXZ)),
            y: p256FieldAdd(p256FieldMultiply(upper, lower), p256FieldMultiply(scaledXX, scaledXZ)),
            z: p256FieldAdd(p256FieldMultiply(yz, lower), p256FieldMultiply(xy, scaledXX))}
}

// The unified mixed addition of Renes, Costello and Batina uses a finite
// affine second point and also handles coincident and opposite points.
private func p256HomogeneousAdd(point: P256HomogeneousPoint, affine: P256AffinePoint)->P256HomogeneousPoint
{
    let xx = p256FieldMultiply(point.x, affine.x)
    let yy = p256FieldMultiply(point.y, affine.y)
    let xy = p256FieldSubtract(p256FieldMultiply(p256FieldAdd(point.x, point.y), p256FieldAdd(affine.x, affine.y)), p256FieldAdd(xx, yy))
    let yz = p256FieldAdd(p256FieldMultiply(affine.y, point.z), point.y)
    let xz = p256FieldAdd(p256FieldMultiply(affine.x, point.z), point.x)
    return p256HomogeneousFinishAdd(xx, yy, point.z, xy, yz, xz)
}

// Both operands are valid homogeneous points, including infinity.
private func p256HomogeneousAddProjective(left, right: P256HomogeneousPoint)->P256HomogeneousPoint
{
    let xx = p256FieldMultiply(left.x, right.x)
    let yy = p256FieldMultiply(left.y, right.y)
    let zz = p256FieldMultiply(left.z, right.z)
    let xy = p256FieldSubtract(p256FieldMultiply(p256FieldAdd(left.x, left.y), p256FieldAdd(right.x, right.y)), p256FieldAdd(xx, yy))
    let yz = p256FieldSubtract(p256FieldMultiply(p256FieldAdd(left.y, left.z), p256FieldAdd(right.y, right.z)), p256FieldAdd(yy, zz))
    let xz = p256FieldSubtract(p256FieldMultiply(p256FieldAdd(left.x, left.z), p256FieldAdd(right.x, right.z)), p256FieldAdd(xx, zz))
    return p256HomogeneousFinishAdd(xx, yy, zz, xy, yz, xz)
}

private func p256HomogeneousDouble(point: P256HomogeneousPoint)->P256HomogeneousPoint
{
    let w    = p256FieldTriple(p256FieldMultiply(p256FieldSubtract(point.x, point.z), p256FieldAdd(point.x, point.z)))
    let s    = p256FieldDouble(p256FieldMultiply(point.y, point.z))
    let r    = p256FieldMultiply(point.y, s)
    let beta = p256FieldDouble(p256FieldMultiply(point.x, r))
    let h    = p256FieldSubtract(p256FieldSquare(w), p256FieldDouble(beta))
    let y    = p256FieldSubtract(p256FieldMultiply(w, p256FieldSubtract(beta, h)), p256FieldDouble(p256FieldSquare(r)))

    // This doubling gives X = Z = 0 at infinity. Supply its nonzero Y.
    let infinity = p256FieldEqual(point.z, P256Field{})
    return {x: p256FieldMultiply(h, s),
            y: p256FieldSelect(y, P256Field{limbs: P256MontgomeryOne}, infinity),
            z: p256FieldMultiply(s, p256FieldSquare(s))}
}

// Every digit reads the complete table. Restore the vector working registers before returning.
#[Swag.NoInline]
private func p256SelectWindow!{Count: u64}(multiples: *const ([Count] P256HomogeneousPoint), magnitude: u64)->P256HomogeneousPoint
{
    using Math.Simd
    var xLow, xHigh, yLow, yHigh, zLow, zHigh: U64x2
    for index in (deref multiples).count
    {
        let candidate = ref (deref multiples)[index]
        let mask      = splat(0_u64 - cast(u64, cast(u64, index) == magnitude))
        xLow  |= load(candidate.x.limbs.buffer) & mask
        xHigh |= load(candidate.x.limbs.buffer + 2) & mask
        yLow  |= load(candidate.y.limbs.buffer) & mask
        yHigh |= load(candidate.y.limbs.buffer + 2) & mask
        zLow  |= load(candidate.z.limbs.buffer) & mask
        zHigh |= load(candidate.z.limbs.buffer + 2) & mask
    }

    var selected: #returntype
    store(selected.x.limbs.buffer, xLow)
    store(selected.x.limbs.buffer + 2, xHigh)
    store(selected.y.limbs.buffer, yLow)
    store(selected.y.limbs.buffer + 2, yHigh)
    store(selected.z.limbs.buffer, zLow)
    store(selected.z.limbs.buffer + 2, zHigh)
    return selected
}

private func p256ScalarMultiply(scalar: *const P256Field, point: P256Point)->P256Point
{
    const WindowBits  = 5
    const WindowCount = (256 + WindowBits - 1) / WindowBits
    const Radix       = 1_u64 << WindowBits
    const HalfRadix   = Radix / 2

    // Recode to balanced, fixed-width digits. The top carry is always consumed.
    var digits: [WindowCount] s8
    defer Crypto.secureClear(digits)
    var carry = 0_u64
    for window in WindowCount
    {
        let offset = window * WindowBits
        let word   = offset / 64
        let shift  = offset % 64
        var bits   = scalar.limbs[word] >> shift
        if shift > 64 - WindowBits and word < 3
        {
            bits |= scalar.limbs[word + 1] << (64 - shift)
        }

        let value = (bits & (Radix - 1)) + carry
        carry = (value + HalfRadix) >> WindowBits
        digits[window] = cast(s8, value) - cast(s8, carry * Radix)
    }

    // The table depends only on the peer point. Every window scans all entries.
    let one    = P256Field{limbs: P256MontgomeryOne}
    let affine = P256AffinePoint{x: point.x, y: point.y}
    var multiples: [HalfRadix + 1] P256HomogeneousPoint
    multiples[0] = P256HomogeneousPoint{y: one}
    multiples[1] = P256HomogeneousPoint{x: point.x, y: point.y, z: one}
    for index in 2 until multiples.count
    {
        multiples[index] = p256HomogeneousAdd(multiples[index - 1], affine)
    }

    // The highest window holds one scalar bit and the carry from the previous
    // window. Its digit is 0, 1 or 2 and never produces another carry.
    let top    = digits[WindowCount - 1]
    let isOne  = top == 1
    let isTwo  = top == 2
    var result = P256HomogeneousPoint{
        x: p256FieldSelect(p256FieldSelect(P256Field{}, point.x, isOne), multiples[2].x, isTwo),
        y: p256FieldSelect(p256FieldSelect(one, point.y, isOne), multiples[2].y, isTwo),
        z: p256FieldSelect(p256FieldSelect(P256Field{}, one, isOne), multiples[2].z, isTwo)}
    for window in WindowCount - 1
    {
        for WindowBits
        {
            result = p256HomogeneousDouble(result)
        }

        let digit     = cast(s64, digits[digits.count - 2 - window])
        let signMask  = digit >> 63
        let negative  = signMask != 0
        let magnitude = cast(u64, (digit ^ signMask) - signMask)
        var selected  = p256SelectWindow(ref multiples, magnitude)
        selected.y = p256FieldSelect(selected.y, p256FieldSubtract(P256Field{}, selected.y), negative)

        result = p256HomogeneousAddProjective(result, selected)
        Crypto.secureClear(Swag.makeSlice(ref selected, 1))
    }

    let converted = p256HomogeneousToJacobian(result)
    Crypto.secureClear(Swag.makeSlice(ref result, 1))
    return converted
}

// Verification alone uses direct indexing with digits from the public
// signature. ECDH continues to use the masked arbitrary-point multiplier.
private func p256MultiplyVerificationPoint(scalar: P256Field, point: P256Point)->P256HomogeneousPoint
{
    var digits: [257] s8
    var bit   = 0_u32
    var carry = 0_u64
    while bit < 256
    {
        let word   = bit / 64
        let shift  = bit % 64
        var window = scalar.limbs[word] >> shift
        if shift > 59 and word < 3
        {
            window |= scalar.limbs[word + 1] << (64 - shift)
        }

        let value = (window & 31) + carry
        if (value & 1) == 0
        {
            bit += 1
            continue
        }

        carry       = value >> 4
        digits[bit] = cast(s8, value) - cast(s8, carry * 32)
        bit         += 5
    }

    digits[256] = cast(s8, carry)
    var oddMultiples: [8] P256HomogeneousPoint
    let one = P256Field{limbs: P256MontgomeryOne}
    oddMultiples[0] = P256HomogeneousPoint{x: point.x, y: point.y, z: one}
    let doubled = p256HomogeneousDouble(oddMultiples[0])
    for index in 1 until oddMultiples.count
    {
        oddMultiples[index] = p256HomogeneousAddProjective(oddMultiples[index - 1], doubled)
    }

    var result = P256HomogeneousPoint{y: one}
    for step in digits.count
    {
        result = p256HomogeneousDouble(result)
        let digit = digits[digits.count - 1 - step]
        if digit == 0
        {
            continue
        }

        let magnitude = digit < 0 ? -digit : digit
        var selected  = oddMultiples[cast(u32, magnitude) / 2]
        if digit < 0
        {
            selected.y = p256FieldSubtract(P256Field{}, selected.y)
        }

        result = p256HomogeneousAddProjective(result, selected)
    }

    return result
}

private const P256GeneratorCombSteps   = 8
private const P256GeneratorCombColumns = 8
private const P256GeneratorCombSpacing = 32
private const P256GeneratorCombStripes = P256GeneratorCombSpacing / P256GeneratorCombSteps
private const P256GeneratorCombEntries = 1 << (P256GeneratorCombColumns - 1)

// Build the public generator table once in Montgomery coordinates. The
// last column is positive, and negating the point covers the other signs.
private func buildP256GeneratorComb()->[P256GeneratorCombStripes][P256GeneratorCombEntries] P256AffinePoint
{
    let one   = P256Field{limbs: P256MontgomeryOne}
    var point = P256HomogeneousPoint{
        x: P256Field{limbs: [0x79E730D418A9143C, 0x75BA95FC5FEDB601, 0x79FB732B77622510, 0x18905F76A53755C6]},
        y: P256Field{limbs: [0xDDF25357CE95560A, 0x8B4AB8E4BA19E45C, 0xD2E88688DD21F325, 0x8571FF1825885D85]},
        z: one}
    var columns: [P256GeneratorCombStripes][P256GeneratorCombColumns] P256HomogeneousPoint
    for column in P256GeneratorCombColumns
    {
        for stripe in P256GeneratorCombStripes
        {
            columns[stripe][column] = point
            for P256GeneratorCombSteps
            {
                point = p256HomogeneousDouble(point)
            }
        }
    }

    var points:   [P256GeneratorCombStripes][P256GeneratorCombEntries] P256HomogeneousPoint
    var prefixes: [P256GeneratorCombStripes][P256GeneratorCombEntries] P256Field
    var product = one
    for stripe in P256GeneratorCombStripes
    {
        for entry in P256GeneratorCombEntries
        {
            var value = columns[stripe][P256GeneratorCombColumns - 1]
            for column in P256GeneratorCombColumns - 1
            {
                var term = columns[stripe][column]
                if not (cast(u64, entry) & (1_u64 << cast(u64, column)))
                {
                    term.y = p256FieldSubtract(P256Field{}, term.y)
                }

                value = p256HomogeneousAddProjective(value, term)
            }

            points[stripe][entry]   = value
            prefixes[stripe][entry] = product
            product = p256FieldMultiply(product, value.z)
        }
    }

    // Recover each affine point with one inversion for the whole table.
    var inverse = p256FieldInverse!{false}(product)
    var result: #returntype
    for s in P256GeneratorCombStripes
    {
        let stripe = P256GeneratorCombStripes - 1 - s
        for e in P256GeneratorCombEntries
        {
            let entry = P256GeneratorCombEntries - 1 - e
            let value = points[stripe][entry]
            let scale = p256FieldMultiply(inverse, prefixes[stripe][entry])
            result[stripe][entry] = {p256FieldMultiply(value.x, scale), p256FieldMultiply(value.y, scale)}
            inverse = p256FieldMultiply(inverse, value.z)
        }
    }

    return result
}

private const P256GeneratorComb = #run buildP256GeneratorComb()

private func p256MultiplyGenerator(scalar: *const P256Field)->P256Point
{
    const Steps          = P256GeneratorCombSteps
    const Adjustment     = P256Field{limbs: [0x0C46353D039CDAAE, 0x4319055258E8617B, 0x0000000000000000, 0x00000000FFFFFFFF]}
    const HalfMontgomery = P256Field{limbs: [0, 0, 0, 0x8000000000000000]}

    // Interpret all 256 bits of (scalar + 2^256 - 1) / 2 modulo the order
    // as signs. A bit of one contributes +2^i and a zero contributes -2^i.
    var adjusted = p256OrderMultiply(p256OrderAdd(deref scalar, Adjustment), HalfMontgomery)
    defer Crypto.secureClear(Swag.makeSlice(ref adjusted, 1))

    var result = P256HomogeneousPoint{y: P256Field{limbs: P256MontgomeryOne}}
    for step in Steps
    {
        result = p256HomogeneousDouble(result)
        for stripe in P256GeneratorComb.count
        {
            let shift = Steps - 1 - step + stripe * Steps
            let low0  = (adjusted.limbs[0] >> shift) & 1
            let high0 = (adjusted.limbs[0] >> (shift + 32)) & 1
            let low1  = (adjusted.limbs[1] >> shift) & 1
            let high1 = (adjusted.limbs[1] >> (shift + 32)) & 1
            let low2  = (adjusted.limbs[2] >> shift) & 1
            let high2 = (adjusted.limbs[2] >> (shift + 32)) & 1
            let low3  = (adjusted.limbs[3] >> shift) & 1
            let high3 = (adjusted.limbs[3] >> (shift + 32)) & 1

            let digit = low0 |
                        (high0 << 1) |
                        (low1 << 2) |
                        (high1 << 3) |
                        (low2 << 4) |
                        (high2 << 5) |
                        (low3 << 6)
            let negate = 0_u64 - (high3 ^ 1)
            let entry  = digit ^ (negate & (P256GeneratorCombEntries - 1))

            using Math.Simd

            var xLow, xHigh, yLow, yHigh: U64x2
            for index in P256GeneratorComb[stripe].count
            {
                let point = ref P256GeneratorComb[stripe][index]
                let mask  = splat(0_u64 - cast(u64, index == entry))
                xLow  |= load(point.x.limbs.buffer) & mask
                xHigh |= load(point.x.limbs.buffer + 2) & mask
                yLow  |= load(point.y.limbs.buffer) & mask
                yHigh |= load(point.y.limbs.buffer + 2) & mask
            }

            var selection: P256AffinePoint
            store(selection.x.limbs.buffer, xLow)
            store(selection.x.limbs.buffer + 2, xHigh)
            store(selection.y.limbs.buffer, yLow)
            store(selection.y.limbs.buffer + 2, yHigh)

            // These finite table points have nonzero Y.
            var borrow = 0_u64
            for word in 4
            {
                let y = selection.y.limbs[word]
                let difference = p256SubtractWord(P256Modulus[word], y, borrow)
                selection.y.limbs[word] = y ^ ((y ^ difference.word) & negate)
                borrow = difference.borrow
            }

            result = p256HomogeneousAdd(result, selection)
            Crypto.secureClear(Swag.makeSlice(ref selection, 1))
        }
    }

    let converted = p256HomogeneousToJacobian(result)
    Crypto.secureClear(Swag.makeSlice(ref result, 1))
    return converted
}

private func p256ValidatePublicPoint(point: P256Point)->bool
{
    let xSquared = p256FieldSquare(point.x)
    let xCubed   = p256FieldMultiply(xSquared, point.x)
    let ySquared = p256FieldSquare(point.y)
    let threeX   = p256FieldTriple(point.x)
    let expected = p256FieldAdd(p256FieldSubtract(xCubed, threeX), P256MontgomeryB)
    return p256FieldEqual(ySquared, expected)
}

private func p256AffineX(point: P256Point)->P256Field
{
    var inverse = p256FieldInverse!{true}(point.z)
    let result  = p256FieldMultiply(point.x, p256FieldSquare(inverse))
    Crypto.secureClear(Swag.makeSlice(ref inverse, 1))
    return result
}

// Derives the uncompressed P-256 public key for a 32-byte private scalar.
//
// The scalar must be in the range 1 through the curve order minus one; `publicKey` must hold
// exactly 65 bytes and receives the SEC1 0x04 || X || Y encoding.
func p256PublicKey(privateKey: [..] const u8, publicKey: [..] u8) fail
{
    if publicKey.count != P256PublicKeySize
    {
        fail Errors.BadParameterError{"P-256 public key output must be 65 bytes"}
    }

    var scalar = try p256ScalarDecode(privateKey)
    defer Crypto.secureClear(Swag.makeSlice(ref scalar, 1))
    var point = p256MultiplyGenerator(ref scalar)
    defer Crypto.secureClear(Swag.makeSlice(ref point, 1))

    var inverse = p256FieldInverse!{true}(point.z)
    defer Crypto.secureClear(Swag.makeSlice(ref inverse, 1))
    var inverseSquared = p256FieldSquare(inverse)
    defer Crypto.secureClear(Swag.makeSlice(ref inverseSquared, 1))

    publicKey[0] = 4
    p256FieldEncode(p256FieldMultiply(point.x, inverseSquared), publicKey[1 until 33])
    p256FieldEncode(p256FieldMultiply(point.y, p256FieldMultiply(inverseSquared, inverse)),
                    publicKey[33 until 65])
}

// Derives a 32-byte P-256 ECDH shared secret from a private scalar and an uncompressed peer key.
//
// The peer key must use SEC1 0x04 || X || Y encoding and identify a point on P-256. Invalid key
// sizes, encodings, coordinates, or private scalars fail with [[Core.Errors.BadParameterError]].
func p256Ecdh(privateKey, peerPublicKey: [..] const u8, sharedSecret: [..] u8) fail
{
    if peerPublicKey.count != P256PublicKeySize or
       sharedSecret.count != P256ScalarSize or
       peerPublicKey[0] != 4
    {
        fail Errors.BadParameterError{"P-256 ECDH needs a 65-byte uncompressed peer key and a 32-byte output"}
    }

    var scalar = try p256ScalarDecode(privateKey)
    defer Crypto.secureClear(Swag.makeSlice(ref scalar, 1))
    var peer: P256Point
    peer.x       = try p256FieldDecode(peerPublicKey[1 until 33])
    peer.y       = try p256FieldDecode(peerPublicKey[33 until 65])
    peer.z.limbs = P256MontgomeryOne
    if not p256ValidatePublicPoint(peer)
    {
        fail Errors.BadParameterError{"P-256 peer public key is not on the curve"}
    }

    var shared = p256ScalarMultiply(ref scalar, peer)
    defer Crypto.secureClear(Swag.makeSlice(ref shared, 1))
    if p256FieldEqual(shared.z, P256Field{})
    {
        fail Errors.BadParameterError{"P-256 ECDH produced the point at infinity"}
    }

    p256FieldEncode(p256AffineX(shared), sharedSecret)
}

// Signs `message` with deterministic ECDSA using SHA-256 and a P-256 private scalar.
//
// `signature` must hold 64 bytes and receives the fixed-width, big-endian `r || s` encoding.
// The private scalar must be in the range 1 through the curve order minus one.
func p256EcdsaSign(privateKey, message: [..] const u8, signature: [..] u8) fail
{
    if signature.count != 64
    {
        fail Errors.BadParameterError{"P-256 ECDSA signature output must be 64 bytes"}
    }

    var privateScalar = try p256ScalarDecode(privateKey)
    defer Crypto.secureClear(Swag.makeSlice(ref privateScalar, 1))
    var messageDigest = p256DigestBytes(Hash.Sha256.compute(message))
    defer Crypto.secureClear(Swag.makeSlice(ref messageDigest, 1))
    var nonceBytes = p256Rfc6979Nonce(privateKey, messageDigest)
    defer Crypto.secureClear(Swag.makeSlice(ref nonceBytes, 1))
    var nonce = try p256ScalarDecode(nonceBytes)
    defer Crypto.secureClear(Swag.makeSlice(ref nonce, 1))

    var noncePoint = p256MultiplyGenerator(ref nonce)
    defer Crypto.secureClear(Swag.makeSlice(ref noncePoint, 1))
    var r = p256OrderReduce(p256FromMontgomery(p256AffineX(noncePoint)))
    if not p256ScalarIsValid(r)
    {
        fail Errors.BadParameterError{"P-256 ECDSA generated an invalid nonce"}
    }

    let zRaw = p256ReadInteger(messageDigest)
    var z    = p256OrderReduce(zRaw)
    defer Crypto.secureClear(Swag.makeSlice(ref z, 1))

    var nonceMontgomery = p256OrderToMontgomery(nonce)
    defer Crypto.secureClear(Swag.makeSlice(ref nonceMontgomery, 1))
    var rMontgomery = p256OrderToMontgomery(r)
    defer Crypto.secureClear(Swag.makeSlice(ref rMontgomery, 1))
    var privateMontgomery = p256OrderToMontgomery(privateScalar)
    defer Crypto.secureClear(Swag.makeSlice(ref privateMontgomery, 1))
    var zMontgomery = p256OrderToMontgomery(z)
    defer Crypto.secureClear(Swag.makeSlice(ref zMontgomery, 1))

    var inverseNonce = p256OrderInverse(nonceMontgomery)
    defer Crypto.secureClear(Swag.makeSlice(ref inverseNonce, 1))
    var rd = p256OrderMultiply(rMontgomery, privateMontgomery)
    defer Crypto.secureClear(Swag.makeSlice(ref rd, 1))
    var sum = p256OrderAdd(zMontgomery, rd)
    defer Crypto.secureClear(Swag.makeSlice(ref sum, 1))
    var sMontgomery = p256OrderMultiply(inverseNonce, sum)
    defer Crypto.secureClear(Swag.makeSlice(ref sMontgomery, 1))
    var s = p256OrderFromMontgomery(sMontgomery)
    defer Crypto.secureClear(Swag.makeSlice(ref s, 1))
    if not p256ScalarIsValid(s)
    {
        fail Errors.BadParameterError{"P-256 ECDSA generated an invalid signature"}
    }

    p256WriteInteger(r, signature[until 32])
    p256WriteInteger(s, signature[32 to])
    Crypto.secureClear(Swag.makeSlice(ref r, 1))
}

// Verifies a fixed-width P-256 ECDSA signature over `message` using SHA-256.
//
// The public key must use SEC1 0x04 || X || Y encoding. Invalid public keys fail with
// [[Core.Errors.BadParameterError]]; a malformed or incorrect signature returns false.
func p256EcdsaVerify(publicKey, message, signature: [..] const u8)->bool fail
{
    if publicKey.count != P256PublicKeySize or publicKey[0] != 4 or signature.count != 64
    {
        fail Errors.BadParameterError{"P-256 ECDSA needs a 65-byte uncompressed key and a 64-byte signature"}
    }

    var publicPoint: P256Point
    publicPoint.x       = try p256FieldDecode(publicKey[1 until 33])
    publicPoint.y       = try p256FieldDecode(publicKey[33 until 65])
    publicPoint.z.limbs = P256MontgomeryOne
    if not p256ValidatePublicPoint(publicPoint)
    {
        fail Errors.BadParameterError{"P-256 ECDSA public key is not on the curve"}
    }

    defer Crypto.secureClear(Swag.makeSlice(ref publicPoint, 1))

    var rBytes: [32] u8
    var sBytes: [32] u8
    Swag.memcpy(ref rBytes[0], signature.buffer, 32)
    Swag.memcpy(ref sBytes[0], signature.buffer + 32, 32)
    var r = p256ReadInteger(rBytes)
    var s = p256ReadInteger(sBytes)
    Crypto.secureClear(Swag.makeSlice(ref rBytes, 1))
    Crypto.secureClear(Swag.makeSlice(ref sBytes, 1))
    if not p256ScalarIsValid(r) or not p256ScalarIsValid(s)
    {
        Crypto.secureClear(Swag.makeSlice(ref r, 1))
        Crypto.secureClear(Swag.makeSlice(ref s, 1))
        return false
    }

    var messageDigest = p256DigestBytes(Hash.Sha256.compute(message))
    defer Crypto.secureClear(Swag.makeSlice(ref messageDigest, 1))
    let zRaw = p256ReadInteger(messageDigest)
    var z    = p256OrderReduce(zRaw)
    defer Crypto.secureClear(Swag.makeSlice(ref z, 1))
    var rMontgomery = p256OrderToMontgomery(r)
    defer Crypto.secureClear(Swag.makeSlice(ref rMontgomery, 1))
    var inverseS = p256OrderToMontgomery(p256InvertPublicScalar(s))
    defer Crypto.secureClear(Swag.makeSlice(ref inverseS, 1))
    var zMontgomery = p256OrderToMontgomery(z)
    defer Crypto.secureClear(Swag.makeSlice(ref zMontgomery, 1))
    var u1Montgomery = p256OrderMultiply(zMontgomery, inverseS)
    defer Crypto.secureClear(Swag.makeSlice(ref u1Montgomery, 1))
    var u2Montgomery = p256OrderMultiply(rMontgomery, inverseS)
    defer Crypto.secureClear(Swag.makeSlice(ref u2Montgomery, 1))
    var u1 = p256OrderFromMontgomery(u1Montgomery)
    defer Crypto.secureClear(Swag.makeSlice(ref u1, 1))
    var u2 = p256OrderFromMontgomery(u2Montgomery)
    defer Crypto.secureClear(Swag.makeSlice(ref u2, 1))

    var first = p256MultiplyGenerator(ref u1)
    defer Crypto.secureClear(Swag.makeSlice(ref first, 1))
    var second = p256HomogeneousToJacobian(p256MultiplyVerificationPoint(u2, publicPoint))
    defer Crypto.secureClear(Swag.makeSlice(ref second, 1))
    var sum = p256PointAdd(first, second, p256PointDouble(first))
    defer Crypto.secureClear(Swag.makeSlice(ref sum, 1))
    if p256FieldEqual(sum.z, P256Field{})
    {
        Crypto.secureClear(Swag.makeSlice(ref r, 1))
        Crypto.secureClear(Swag.makeSlice(ref s, 1))
        return false
    }

    // The affine X is either r or r + n because the field prime is below 2n.
    // Compare in Jacobian coordinates to avoid inverting the projective scale.
    let zSquared = p256FieldSquare(sum.z)
    let expected = p256FieldMultiply(p256ToMontgomery(r), zSquared)
    var valid    = p256FieldEqual(sum.x, expected)
    if not valid and p256LessThan(r, P256ModulusMinusOrder)
    {
        let candidate = p256AddMod(r, P256Field{limbs: P256Order}, P256Modulus)
        valid = p256FieldEqual(sum.x, p256FieldMultiply(p256ToMontgomery(candidate), zSquared))
    }

    Crypto.secureClear(Swag.makeSlice(ref s, 1))
    Crypto.secureClear(Swag.makeSlice(ref r, 1))
    return valid
}
