#global namespace Spirv

using Swag, Core

// TEMP shim: removed at integration. The transcendental functions of GLSL.std.450 call the
// platform math of the compiler here, whose results are not reproducible across hosts. The
// integrator replaces the bodies of these functions, and nothing else uses them, by the
// functions of SoftGpu.Det, which are specified to give identical bits on every host.

// TEMP shim: removed at integration.
func detSin(x: f32)->f32 => Swag.sin(x)

// TEMP shim: removed at integration.
func detCos(x: f32)->f32 => Swag.cos(x)

// TEMP shim: removed at integration.
func detTan(x: f32)->f32 => Swag.tan(x)

// TEMP shim: removed at integration.
func detAsin(x: f32)->f32 => Swag.asin(x)

// TEMP shim: removed at integration.
func detAcos(x: f32)->f32 => Swag.acos(x)

// TEMP shim: removed at integration.
func detAtan(x: f32)->f32 => Swag.atan(x)

// TEMP shim: removed at integration.
func detAtan2(y, x: f32)->f32 => Swag.atan2(y, x)

// TEMP shim: removed at integration.
func detSinh(x: f32)->f32 => Swag.sinh(x)

// TEMP shim: removed at integration.
func detCosh(x: f32)->f32 => Swag.cosh(x)

// TEMP shim: removed at integration.
func detTanh(x: f32)->f32 => Swag.tanh(x)

// TEMP shim: removed at integration.
func detAsinh(x: f32)->f32 => Swag.log(x + Swag.sqrt(x * x + 1.0))

// TEMP shim: removed at integration.
func detAcosh(x: f32)->f32 => Swag.log(x + Swag.sqrt(x * x - 1.0))

// TEMP shim: removed at integration.
func detAtanh(x: f32)->f32 => 0.5 * Swag.log((1.0 + x) / (1.0 - x))

// TEMP shim: removed at integration.
func detExp(x: f32)->f32 => Swag.exp(x)

// TEMP shim: removed at integration.
func detExp2(x: f32)->f32 => Swag.exp2(x)

// TEMP shim: removed at integration.
func detLog(x: f32)->f32 => Swag.log(x)

// TEMP shim: removed at integration.
func detLog2(x: f32)->f32 => Swag.log2(x)

// TEMP shim: removed at integration.
func detPow(x, y: f32)->f32 => Swag.pow(x, y)

// TEMP shim: removed at integration. Fused multiply-add through binary64: the product is exact
// there and the sum rounds once to 53 bits before the final rounding to binary32.
func detFma(a, b, c: f32)->f32 => cast(f32, cast(f64, a) * cast(f64, b) + cast(f64, c))
