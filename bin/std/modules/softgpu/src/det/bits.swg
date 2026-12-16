#global internal
#global namespace Det
#global #[Swag.Safety(.All, false)]

// Binary32 and binary64 layout helpers.
//
// Every classification in SoftGpu.Det reads the bit pattern instead of comparing floats: the
// release preset tells the optimizer that no value is NaN or infinite, and a float comparison
// is then allowed to ignore those cases. Integer tests on the bits stay exact in every preset.

// Bit pattern of the canonical quiet NaN that every invalid operation returns.
const NanBits:     u32 = 0x7FC00000
const InfBits:     u32 = 0x7F800000
const SignBit:     u32 = 0x80000000
const AbsMask:     u32 = 0x7FFFFFFF
const F64InfBits:  u64 = 0x7FF0000000000000
const F64SignBit:  u64 = 0x8000000000000000
const F64FracMask: u64 = 0x000FFFFFFFFFFFFF
const F64OneBits:  u64 = 0x3FF0000000000000

// Returns the IEEE 754 bit pattern of `x`.
#[Swag.Inline]
func bitsOf(x: f32)->u32 => cast #bit (u32, x)

// Returns the `f32` whose bit pattern is `b`.
#[Swag.Inline]
func f32FromBits(b: u32)->f32 => cast #bit (f32, b)

// Returns the IEEE 754 bit pattern of `x`.
#[Swag.Inline]
func bitsOf(x: f64)->u64 => cast #bit (u64, x)

// Returns the `f64` whose bit pattern is `b`.
#[Swag.Inline]
func f64FromBits(b: u64)->f64 => cast #bit (f64, b)

// Returns the canonical quiet NaN.
#[Swag.Inline]
func nan()->f32 => f32FromBits(NanBits)

// Returns the infinity with the given sign.
#[Swag.Inline]
func inf(negative: bool)->f32 => f32FromBits(negative ? SignBit | InfBits : InfBits)

// Returns whether the bit pattern `b` encodes a NaN.
#[Swag.Inline]
func isNanBits(b: u32)->bool => (b & AbsMask) > InfBits

// Returns whether the bit pattern `b` encodes an infinity.
#[Swag.Inline]
func isInfBits(b: u32)->bool => (b & AbsMask) == InfBits

// Returns whether `x` is a NaN, without a float comparison.
#[Swag.Inline]
func isNaN(x: f32)->bool => isNanBits(bitsOf(x))

// Returns whether `x` is an infinity of either sign.
#[Swag.Inline]
func isInf(x: f32)->bool => isInfBits(bitsOf(x))

// Returns `a * b + c` with the product rounded before the sum, never fused.
//
// The release preset contracts a plain `a * b + c` into a fused multiply-add, which rounds once
// instead of twice. Every product that feeds an addition or a subtraction in SoftGpu.Det goes
// through this function so that the result is the same in every preset and on every host.
#[Swag.Inline]
func mad(a, b, c: f64)->f64 => Swag.mulAdd(a, b, c)

// Returns `2^k` as a binary64 for `k` in `[-1022, 1023]`.
#[Swag.Inline]
func pow2(k: s32)->f64 => f64FromBits(cast(u64, k + 1023) << 52)

// Returns `-v` when `negative` is set and `v` otherwise.
//
// The sign is flipped on the bits, not by negation, so that a zero keeps the sign it should
// have even when the optimizer is allowed to ignore the sign of zero.
#[Swag.Inline]
func flipSign(v: f32, negative: bool)->f32 => f32FromBits(negative ? bitsOf(v) ^ SignBit : bitsOf(v))
