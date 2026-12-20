#global public
#global namespace Ogl

using Swag

// BEGIN GENERATED ogl.1.3.swg 0
// swc-format off

#[Swag.CallingConvention(.C)]
internal alias extType_glActiveTexture = func(texture: GLenum)
internal var ext_glActiveTexture: maybe extType_glActiveTexture
public func glActiveTexture(texture: GLenum)
{
    let exfn_ = unwrap ext_glActiveTexture
    exfn_(texture)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glClientActiveTexture = func(texture: GLenum)
internal var ext_glClientActiveTexture: maybe extType_glClientActiveTexture
public func glClientActiveTexture(texture: GLenum)
{
    let exfn_ = unwrap ext_glClientActiveTexture
    exfn_(texture)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glCompressedTexImage1D = func(target: GLenum, level: GLint, internalformat: GLenum, width: GLsizei, border: GLint, imageSize: GLsizei, data: maybe *const void)
internal var ext_glCompressedTexImage1D: maybe extType_glCompressedTexImage1D
public func glCompressedTexImage1D(target: GLenum, level: GLint, internalformat: GLenum, width: GLsizei, border: GLint, imageSize: GLsizei, data: maybe *const void)
{
    let exfn_ = unwrap ext_glCompressedTexImage1D
    exfn_(target, level, internalformat, width, border, imageSize, data)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glCompressedTexImage2D = func(target: GLenum, level: GLint, internalformat: GLenum, width: GLsizei, height: GLsizei, border: GLint, imageSize: GLsizei, data: maybe *const void)
internal var ext_glCompressedTexImage2D: maybe extType_glCompressedTexImage2D
public func glCompressedTexImage2D(target: GLenum, level: GLint, internalformat: GLenum, width: GLsizei, height: GLsizei, border: GLint, imageSize: GLsizei, data: maybe *const void)
{
    let exfn_ = unwrap ext_glCompressedTexImage2D
    exfn_(target, level, internalformat, width, height, border, imageSize, data)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glCompressedTexImage3D = func(target: GLenum, level: GLint, internalformat: GLenum, width: GLsizei, height: GLsizei, depth: GLsizei, border: GLint, imageSize: GLsizei, data: maybe *const void)
internal var ext_glCompressedTexImage3D: maybe extType_glCompressedTexImage3D
public func glCompressedTexImage3D(target: GLenum, level: GLint, internalformat: GLenum, width: GLsizei, height: GLsizei, depth: GLsizei, border: GLint, imageSize: GLsizei, data: maybe *const void)
{
    let exfn_ = unwrap ext_glCompressedTexImage3D
    exfn_(target, level, internalformat, width, height, depth, border, imageSize, data)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glCompressedTexSubImage1D = func(target: GLenum, level: GLint, xoffset: GLint, width: GLsizei, format: GLenum, imageSize: GLsizei, data: maybe *const void)
internal var ext_glCompressedTexSubImage1D: maybe extType_glCompressedTexSubImage1D
public func glCompressedTexSubImage1D(target: GLenum, level: GLint, xoffset: GLint, width: GLsizei, format: GLenum, imageSize: GLsizei, data: maybe *const void)
{
    let exfn_ = unwrap ext_glCompressedTexSubImage1D
    exfn_(target, level, xoffset, width, format, imageSize, data)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glCompressedTexSubImage2D = func(target: GLenum, level: GLint, xoffset: GLint, yoffset: GLint, width: GLsizei, height: GLsizei, format: GLenum, imageSize: GLsizei, data: maybe *const void)
internal var ext_glCompressedTexSubImage2D: maybe extType_glCompressedTexSubImage2D
public func glCompressedTexSubImage2D(target: GLenum, level: GLint, xoffset: GLint, yoffset: GLint, width: GLsizei, height: GLsizei, format: GLenum, imageSize: GLsizei, data: maybe *const void)
{
    let exfn_ = unwrap ext_glCompressedTexSubImage2D
    exfn_(target, level, xoffset, yoffset, width, height, format, imageSize, data)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glCompressedTexSubImage3D = func(target: GLenum, level: GLint, xoffset: GLint, yoffset: GLint, zoffset: GLint, width: GLsizei, height: GLsizei, depth: GLsizei, format: GLenum, imageSize: GLsizei, data: maybe *const void)
internal var ext_glCompressedTexSubImage3D: maybe extType_glCompressedTexSubImage3D
public func glCompressedTexSubImage3D(target: GLenum, level: GLint, xoffset: GLint, yoffset: GLint, zoffset: GLint, width: GLsizei, height: GLsizei, depth: GLsizei, format: GLenum, imageSize: GLsizei, data: maybe *const void)
{
    let exfn_ = unwrap ext_glCompressedTexSubImage3D
    exfn_(target, level, xoffset, yoffset, zoffset, width, height, depth, format, imageSize, data)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetCompressedTexImage = func(target: GLenum, lod: GLint, img: maybe *void)
internal var ext_glGetCompressedTexImage: maybe extType_glGetCompressedTexImage
public func glGetCompressedTexImage(target: GLenum, lod: GLint, img: maybe *void)
{
    let exfn_ = unwrap ext_glGetCompressedTexImage
    exfn_(target, lod, img)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glLoadTransposeMatrixd = func(m: [16] const GLdouble)
internal var ext_glLoadTransposeMatrixd: maybe extType_glLoadTransposeMatrixd
public func glLoadTransposeMatrixd(m: [16] const GLdouble)
{
    let exfn_ = unwrap ext_glLoadTransposeMatrixd
    exfn_(m)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glLoadTransposeMatrixf = func(m: [16] const GLfloat)
internal var ext_glLoadTransposeMatrixf: maybe extType_glLoadTransposeMatrixf
public func glLoadTransposeMatrixf(m: [16] const GLfloat)
{
    let exfn_ = unwrap ext_glLoadTransposeMatrixf
    exfn_(m)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMultTransposeMatrixd = func(m: [16] const GLdouble)
internal var ext_glMultTransposeMatrixd: maybe extType_glMultTransposeMatrixd
public func glMultTransposeMatrixd(m: [16] const GLdouble)
{
    let exfn_ = unwrap ext_glMultTransposeMatrixd
    exfn_(m)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMultTransposeMatrixf = func(m: [16] const GLfloat)
internal var ext_glMultTransposeMatrixf: maybe extType_glMultTransposeMatrixf
public func glMultTransposeMatrixf(m: [16] const GLfloat)
{
    let exfn_ = unwrap ext_glMultTransposeMatrixf
    exfn_(m)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMultiTexCoord1d = func(target: GLenum, s: GLdouble)
internal var ext_glMultiTexCoord1d: maybe extType_glMultiTexCoord1d
public func glMultiTexCoord1d(target: GLenum, s: GLdouble)
{
    let exfn_ = unwrap ext_glMultiTexCoord1d
    exfn_(target, s)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMultiTexCoord1dv = func(target: GLenum, v: maybe *const GLdouble)
internal var ext_glMultiTexCoord1dv: maybe extType_glMultiTexCoord1dv
public func glMultiTexCoord1dv(target: GLenum, v: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glMultiTexCoord1dv
    exfn_(target, v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMultiTexCoord1f = func(target: GLenum, s: GLfloat)
internal var ext_glMultiTexCoord1f: maybe extType_glMultiTexCoord1f
public func glMultiTexCoord1f(target: GLenum, s: GLfloat)
{
    let exfn_ = unwrap ext_glMultiTexCoord1f
    exfn_(target, s)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMultiTexCoord1fv = func(target: GLenum, v: maybe *const GLfloat)
internal var ext_glMultiTexCoord1fv: maybe extType_glMultiTexCoord1fv
public func glMultiTexCoord1fv(target: GLenum, v: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glMultiTexCoord1fv
    exfn_(target, v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMultiTexCoord1i = func(target: GLenum, s: GLint)
internal var ext_glMultiTexCoord1i: maybe extType_glMultiTexCoord1i
public func glMultiTexCoord1i(target: GLenum, s: GLint)
{
    let exfn_ = unwrap ext_glMultiTexCoord1i
    exfn_(target, s)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMultiTexCoord1iv = func(target: GLenum, v: maybe *const GLint)
internal var ext_glMultiTexCoord1iv: maybe extType_glMultiTexCoord1iv
public func glMultiTexCoord1iv(target: GLenum, v: maybe *const GLint)
{
    let exfn_ = unwrap ext_glMultiTexCoord1iv
    exfn_(target, v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMultiTexCoord1s = func(target: GLenum, s: GLshort)
internal var ext_glMultiTexCoord1s: maybe extType_glMultiTexCoord1s
public func glMultiTexCoord1s(target: GLenum, s: GLshort)
{
    let exfn_ = unwrap ext_glMultiTexCoord1s
    exfn_(target, s)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMultiTexCoord1sv = func(target: GLenum, v: maybe *const GLshort)
internal var ext_glMultiTexCoord1sv: maybe extType_glMultiTexCoord1sv
public func glMultiTexCoord1sv(target: GLenum, v: maybe *const GLshort)
{
    let exfn_ = unwrap ext_glMultiTexCoord1sv
    exfn_(target, v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMultiTexCoord2d = func(target: GLenum, s: GLdouble, t: GLdouble)
internal var ext_glMultiTexCoord2d: maybe extType_glMultiTexCoord2d
public func glMultiTexCoord2d(target: GLenum, s: GLdouble, t: GLdouble)
{
    let exfn_ = unwrap ext_glMultiTexCoord2d
    exfn_(target, s, t)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMultiTexCoord2dv = func(target: GLenum, v: maybe *const GLdouble)
internal var ext_glMultiTexCoord2dv: maybe extType_glMultiTexCoord2dv
public func glMultiTexCoord2dv(target: GLenum, v: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glMultiTexCoord2dv
    exfn_(target, v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMultiTexCoord2f = func(target: GLenum, s: GLfloat, t: GLfloat)
internal var ext_glMultiTexCoord2f: maybe extType_glMultiTexCoord2f
public func glMultiTexCoord2f(target: GLenum, s: GLfloat, t: GLfloat)
{
    let exfn_ = unwrap ext_glMultiTexCoord2f
    exfn_(target, s, t)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMultiTexCoord2fv = func(target: GLenum, v: maybe *const GLfloat)
internal var ext_glMultiTexCoord2fv: maybe extType_glMultiTexCoord2fv
public func glMultiTexCoord2fv(target: GLenum, v: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glMultiTexCoord2fv
    exfn_(target, v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMultiTexCoord2i = func(target: GLenum, s: GLint, t: GLint)
internal var ext_glMultiTexCoord2i: maybe extType_glMultiTexCoord2i
public func glMultiTexCoord2i(target: GLenum, s: GLint, t: GLint)
{
    let exfn_ = unwrap ext_glMultiTexCoord2i
    exfn_(target, s, t)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMultiTexCoord2iv = func(target: GLenum, v: maybe *const GLint)
internal var ext_glMultiTexCoord2iv: maybe extType_glMultiTexCoord2iv
public func glMultiTexCoord2iv(target: GLenum, v: maybe *const GLint)
{
    let exfn_ = unwrap ext_glMultiTexCoord2iv
    exfn_(target, v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMultiTexCoord2s = func(target: GLenum, s: GLshort, t: GLshort)
internal var ext_glMultiTexCoord2s: maybe extType_glMultiTexCoord2s
public func glMultiTexCoord2s(target: GLenum, s: GLshort, t: GLshort)
{
    let exfn_ = unwrap ext_glMultiTexCoord2s
    exfn_(target, s, t)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMultiTexCoord2sv = func(target: GLenum, v: maybe *const GLshort)
internal var ext_glMultiTexCoord2sv: maybe extType_glMultiTexCoord2sv
public func glMultiTexCoord2sv(target: GLenum, v: maybe *const GLshort)
{
    let exfn_ = unwrap ext_glMultiTexCoord2sv
    exfn_(target, v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMultiTexCoord3d = func(target: GLenum, s: GLdouble, t: GLdouble, r: GLdouble)
internal var ext_glMultiTexCoord3d: maybe extType_glMultiTexCoord3d
public func glMultiTexCoord3d(target: GLenum, s: GLdouble, t: GLdouble, r: GLdouble)
{
    let exfn_ = unwrap ext_glMultiTexCoord3d
    exfn_(target, s, t, r)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMultiTexCoord3dv = func(target: GLenum, v: maybe *const GLdouble)
internal var ext_glMultiTexCoord3dv: maybe extType_glMultiTexCoord3dv
public func glMultiTexCoord3dv(target: GLenum, v: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glMultiTexCoord3dv
    exfn_(target, v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMultiTexCoord3f = func(target: GLenum, s: GLfloat, t: GLfloat, r: GLfloat)
internal var ext_glMultiTexCoord3f: maybe extType_glMultiTexCoord3f
public func glMultiTexCoord3f(target: GLenum, s: GLfloat, t: GLfloat, r: GLfloat)
{
    let exfn_ = unwrap ext_glMultiTexCoord3f
    exfn_(target, s, t, r)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMultiTexCoord3fv = func(target: GLenum, v: maybe *const GLfloat)
internal var ext_glMultiTexCoord3fv: maybe extType_glMultiTexCoord3fv
public func glMultiTexCoord3fv(target: GLenum, v: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glMultiTexCoord3fv
    exfn_(target, v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMultiTexCoord3i = func(target: GLenum, s: GLint, t: GLint, r: GLint)
internal var ext_glMultiTexCoord3i: maybe extType_glMultiTexCoord3i
public func glMultiTexCoord3i(target: GLenum, s: GLint, t: GLint, r: GLint)
{
    let exfn_ = unwrap ext_glMultiTexCoord3i
    exfn_(target, s, t, r)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMultiTexCoord3iv = func(target: GLenum, v: maybe *const GLint)
internal var ext_glMultiTexCoord3iv: maybe extType_glMultiTexCoord3iv
public func glMultiTexCoord3iv(target: GLenum, v: maybe *const GLint)
{
    let exfn_ = unwrap ext_glMultiTexCoord3iv
    exfn_(target, v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMultiTexCoord3s = func(target: GLenum, s: GLshort, t: GLshort, r: GLshort)
internal var ext_glMultiTexCoord3s: maybe extType_glMultiTexCoord3s
public func glMultiTexCoord3s(target: GLenum, s: GLshort, t: GLshort, r: GLshort)
{
    let exfn_ = unwrap ext_glMultiTexCoord3s
    exfn_(target, s, t, r)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMultiTexCoord3sv = func(target: GLenum, v: maybe *const GLshort)
internal var ext_glMultiTexCoord3sv: maybe extType_glMultiTexCoord3sv
public func glMultiTexCoord3sv(target: GLenum, v: maybe *const GLshort)
{
    let exfn_ = unwrap ext_glMultiTexCoord3sv
    exfn_(target, v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMultiTexCoord4d = func(target: GLenum, s: GLdouble, t: GLdouble, r: GLdouble, q: GLdouble)
internal var ext_glMultiTexCoord4d: maybe extType_glMultiTexCoord4d
public func glMultiTexCoord4d(target: GLenum, s: GLdouble, t: GLdouble, r: GLdouble, q: GLdouble)
{
    let exfn_ = unwrap ext_glMultiTexCoord4d
    exfn_(target, s, t, r, q)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMultiTexCoord4dv = func(target: GLenum, v: maybe *const GLdouble)
internal var ext_glMultiTexCoord4dv: maybe extType_glMultiTexCoord4dv
public func glMultiTexCoord4dv(target: GLenum, v: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glMultiTexCoord4dv
    exfn_(target, v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMultiTexCoord4f = func(target: GLenum, s: GLfloat, t: GLfloat, r: GLfloat, q: GLfloat)
internal var ext_glMultiTexCoord4f: maybe extType_glMultiTexCoord4f
public func glMultiTexCoord4f(target: GLenum, s: GLfloat, t: GLfloat, r: GLfloat, q: GLfloat)
{
    let exfn_ = unwrap ext_glMultiTexCoord4f
    exfn_(target, s, t, r, q)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMultiTexCoord4fv = func(target: GLenum, v: maybe *const GLfloat)
internal var ext_glMultiTexCoord4fv: maybe extType_glMultiTexCoord4fv
public func glMultiTexCoord4fv(target: GLenum, v: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glMultiTexCoord4fv
    exfn_(target, v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMultiTexCoord4i = func(target: GLenum, s: GLint, t: GLint, r: GLint, q: GLint)
internal var ext_glMultiTexCoord4i: maybe extType_glMultiTexCoord4i
public func glMultiTexCoord4i(target: GLenum, s: GLint, t: GLint, r: GLint, q: GLint)
{
    let exfn_ = unwrap ext_glMultiTexCoord4i
    exfn_(target, s, t, r, q)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMultiTexCoord4iv = func(target: GLenum, v: maybe *const GLint)
internal var ext_glMultiTexCoord4iv: maybe extType_glMultiTexCoord4iv
public func glMultiTexCoord4iv(target: GLenum, v: maybe *const GLint)
{
    let exfn_ = unwrap ext_glMultiTexCoord4iv
    exfn_(target, v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMultiTexCoord4s = func(target: GLenum, s: GLshort, t: GLshort, r: GLshort, q: GLshort)
internal var ext_glMultiTexCoord4s: maybe extType_glMultiTexCoord4s
public func glMultiTexCoord4s(target: GLenum, s: GLshort, t: GLshort, r: GLshort, q: GLshort)
{
    let exfn_ = unwrap ext_glMultiTexCoord4s
    exfn_(target, s, t, r, q)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMultiTexCoord4sv = func(target: GLenum, v: maybe *const GLshort)
internal var ext_glMultiTexCoord4sv: maybe extType_glMultiTexCoord4sv
public func glMultiTexCoord4sv(target: GLenum, v: maybe *const GLshort)
{
    let exfn_ = unwrap ext_glMultiTexCoord4sv
    exfn_(target, v)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glSampleCoverage = func(value: GLclampf, invert: GLboolean)
internal var ext_glSampleCoverage: maybe extType_glSampleCoverage
public func glSampleCoverage(value: GLclampf, invert: GLboolean)
{
    let exfn_ = unwrap ext_glSampleCoverage
    exfn_(value, invert)
}
// swc-format on
// END GENERATED

const GL_MULTISAMPLE                    = 0x809D
const GL_SAMPLE_ALPHA_TO_COVERAGE       = 0x809E
const GL_SAMPLE_ALPHA_TO_ONE            = 0x809F
const GL_SAMPLE_COVERAGE                = 0x80A0
const GL_SAMPLE_BUFFERS                 = 0x80A8
const GL_SAMPLES                        = 0x80A9
const GL_SAMPLE_COVERAGE_VALUE          = 0x80AA
const GL_SAMPLE_COVERAGE_INVERT         = 0x80AB
const GL_CLAMP_TO_BORDER                = 0x812D
const GL_TEXTURE0                       = 0x84C0
const GL_TEXTURE1                       = 0x84C1
const GL_TEXTURE2                       = 0x84C2
const GL_TEXTURE3                       = 0x84C3
const GL_TEXTURE4                       = 0x84C4
const GL_TEXTURE5                       = 0x84C5
const GL_TEXTURE6                       = 0x84C6
const GL_TEXTURE7                       = 0x84C7
const GL_TEXTURE8                       = 0x84C8
const GL_TEXTURE9                       = 0x84C9
const GL_TEXTURE10                      = 0x84CA
const GL_TEXTURE11                      = 0x84CB
const GL_TEXTURE12                      = 0x84CC
const GL_TEXTURE13                      = 0x84CD
const GL_TEXTURE14                      = 0x84CE
const GL_TEXTURE15                      = 0x84CF
const GL_TEXTURE16                      = 0x84D0
const GL_TEXTURE17                      = 0x84D1
const GL_TEXTURE18                      = 0x84D2
const GL_TEXTURE19                      = 0x84D3
const GL_TEXTURE20                      = 0x84D4
const GL_TEXTURE21                      = 0x84D5
const GL_TEXTURE22                      = 0x84D6
const GL_TEXTURE23                      = 0x84D7
const GL_TEXTURE24                      = 0x84D8
const GL_TEXTURE25                      = 0x84D9
const GL_TEXTURE26                      = 0x84DA
const GL_TEXTURE27                      = 0x84DB
const GL_TEXTURE28                      = 0x84DC
const GL_TEXTURE29                      = 0x84DD
const GL_TEXTURE30                      = 0x84DE
const GL_TEXTURE31                      = 0x84DF
const GL_ACTIVE_TEXTURE                 = 0x84E0
const GL_CLIENT_ACTIVE_TEXTURE          = 0x84E1
const GL_MAX_TEXTURE_UNITS              = 0x84E2
const GL_TRANSPOSE_MODELVIEW_MATRIX     = 0x84E3
const GL_TRANSPOSE_PROJECTION_MATRIX    = 0x84E4
const GL_TRANSPOSE_TEXTURE_MATRIX       = 0x84E5
const GL_TRANSPOSE_COLOR_MATRIX         = 0x84E6
const GL_SUBTRACT                       = 0x84E7
const GL_COMPRESSED_ALPHA               = 0x84E9
const GL_COMPRESSED_LUMINANCE           = 0x84EA
const GL_COMPRESSED_LUMINANCE_ALPHA     = 0x84EB
const GL_COMPRESSED_INTENSITY           = 0x84EC
const GL_COMPRESSED_RGB                 = 0x84ED
const GL_COMPRESSED_RGBA                = 0x84EE
const GL_TEXTURE_COMPRESSION_HINT       = 0x84EF
const GL_NORMAL_MAP                     = 0x8511
const GL_REFLECTION_MAP                 = 0x8512
const GL_TEXTURE_CUBE_MAP               = 0x8513
const GL_TEXTURE_BINDING_CUBE_MAP       = 0x8514
const GL_TEXTURE_CUBE_MAP_POSITIVE_X    = 0x8515
const GL_TEXTURE_CUBE_MAP_NEGATIVE_X    = 0x8516
const GL_TEXTURE_CUBE_MAP_POSITIVE_Y    = 0x8517
const GL_TEXTURE_CUBE_MAP_NEGATIVE_Y    = 0x8518
const GL_TEXTURE_CUBE_MAP_POSITIVE_Z    = 0x8519
const GL_TEXTURE_CUBE_MAP_NEGATIVE_Z    = 0x851A
const GL_PROXY_TEXTURE_CUBE_MAP         = 0x851B
const GL_MAX_CUBE_MAP_TEXTURE_SIZE      = 0x851C
const GL_COMBINE                        = 0x8570
const GL_COMBINE_RGB                    = 0x8571
const GL_COMBINE_ALPHA                  = 0x8572
const GL_RGB_SCALE                      = 0x8573
const GL_ADD_SIGNED                     = 0x8574
const GL_INTERPOLATE                    = 0x8575
const GL_CONSTANT                       = 0x8576
const GL_PRIMARY_COLOR                  = 0x8577
const GL_PREVIOUS                       = 0x8578
const GL_SOURCE0_RGB                    = 0x8580
const GL_SOURCE1_RGB                    = 0x8581
const GL_SOURCE2_RGB                    = 0x8582
const GL_SOURCE0_ALPHA                  = 0x8588
const GL_SOURCE1_ALPHA                  = 0x8589
const GL_SOURCE2_ALPHA                  = 0x858A
const GL_OPERAND0_RGB                   = 0x8590
const GL_OPERAND1_RGB                   = 0x8591
const GL_OPERAND2_RGB                   = 0x8592
const GL_OPERAND0_ALPHA                 = 0x8598
const GL_OPERAND1_ALPHA                 = 0x8599
const GL_OPERAND2_ALPHA                 = 0x859A
const GL_TEXTURE_COMPRESSED_IMAGE_SIZE  = 0x86A0
const GL_TEXTURE_COMPRESSED             = 0x86A1
const GL_NUM_COMPRESSED_TEXTURE_FORMATS = 0x86A2
const GL_COMPRESSED_TEXTURE_FORMATS     = 0x86A3
const GL_DOT3_RGB                       = 0x86AE
const GL_DOT3_RGBA                      = 0x86AF
const GL_MULTISAMPLE_BIT                = 0x20000000
