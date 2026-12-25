#global internal
#global namespace Shading

// What every shader written in Swag starts from: the vectors, and the tables of the device.
//
// The files of this namespace are compiled twice. They are a part of Prism, which shares their structures and checks their
// code. Their text is also given to the compiler that Prism holds, for each shader and each of its variants. So they
// only use each other and `Swag`.

alias F32x2 = #simd [2] f32
alias F32x3 = #simd [3] f32
alias F32x4 = #simd [4] f32
alias U32x2 = #simd [2] u32
alias U32x3 = #simd [3] u32
alias U32x4 = #simd [4] u32
alias S32x2 = #simd [2] s32
alias S32x3 = #simd [3] s32
alias S32x4 = #simd [4] s32

// The bytes of a `Matrix4x4`: the columns that multiply a vector, one after the other.
alias Columns4x4 = [4] F32x4

// Set of the tables, and place of each one in it. Every pipeline has the same layout.
const TableSet    = 0_u32
const BufferTable = 2_u32

// Returns the buffer of a descriptor, to read it.
func bufferAt!{T}(descriptor: u32)->[*] const T => Swag.Gpu.readBuffer!{T}(TableSet, BufferTable, descriptor)

// Returns the buffer of a descriptor, to write it.
func writableAt!{T}(descriptor: u32)->[*] T => Swag.Gpu.buffer!{T}(TableSet, BufferTable, descriptor)

// Returns a vector moved by a matrix.
func transform(m: Columns4x4, v: F32x4)->F32x4 => m[3] * v.w + m[2] * v.z + m[1] * v.y + m[0] * v.x

// Place of the tables of textures and of samplers.
const TextureTable = 0_u32
const SamplerTable = 1_u32

// Weights of the linear channels in the luminance of Rec. 709.
const Luminance: F32x3 = [0.2126, 0.7152, 0.0722]

// Returns a texel of level `level` of the texture of a descriptor.
func fetchTexel(texture: u32, at: S32x2, level = 0_s32)->F32x4 => Swag.Gpu.fetch(Swag.Gpu.texture2D(TableSet, TextureTable, texture), at, level)

// Returns `x` kept between `low` and `high`, lane by lane.
func clamp!{T}(x, low, high: T)->T => Swag.min(Swag.max(x, low), high)

// Returns the value at `t` between `a` and `b`.
func mix!{T}(a, b: T, t: f32)->T => a + (b - a) * t

// Place of the table of the images that a shader writes.
const ImageTable = 3_u32

// Returns the image of a descriptor.
func imageAt!{Format: Swag.Gpu.ImageFormat}(descriptor: u32)->*Swag.Gpu.Image2D => Swag.Gpu.image2D(TableSet, ImageTable, descriptor, Format)
