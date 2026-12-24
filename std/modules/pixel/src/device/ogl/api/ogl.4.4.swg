#global public
#global namespace Ogl

using Swag

// BEGIN GENERATED ogl.4.4.swg 0
// swc-format off

#[Swag.CallingConvention(.C)]
internal alias extType_glBindBuffersBase = func(target: GLenum, first: GLuint, count: GLsizei, buffers: maybe *const GLuint)
internal var ext_glBindBuffersBase: maybe extType_glBindBuffersBase
public func glBindBuffersBase(target: GLenum, first: GLuint, count: GLsizei, buffers: maybe *const GLuint)
{
    let exfn_ = unwrap ext_glBindBuffersBase
    exfn_(target, first, count, buffers)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glBindBuffersRange = func(target: GLenum, first: GLuint, count: GLsizei, buffers: maybe *const GLuint, offsets: maybe *const GLintptr, sizes: maybe *const GLsizeiptr)
internal var ext_glBindBuffersRange: maybe extType_glBindBuffersRange
public func glBindBuffersRange(target: GLenum, first: GLuint, count: GLsizei, buffers: maybe *const GLuint, offsets: maybe *const GLintptr, sizes: maybe *const GLsizeiptr)
{
    let exfn_ = unwrap ext_glBindBuffersRange
    exfn_(target, first, count, buffers, offsets, sizes)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glBindImageTextures = func(first: GLuint, count: GLsizei, textures: maybe *const GLuint)
internal var ext_glBindImageTextures: maybe extType_glBindImageTextures
public func glBindImageTextures(first: GLuint, count: GLsizei, textures: maybe *const GLuint)
{
    let exfn_ = unwrap ext_glBindImageTextures
    exfn_(first, count, textures)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glBindSamplers = func(first: GLuint, count: GLsizei, samplers: maybe *const GLuint)
internal var ext_glBindSamplers: maybe extType_glBindSamplers
public func glBindSamplers(first: GLuint, count: GLsizei, samplers: maybe *const GLuint)
{
    let exfn_ = unwrap ext_glBindSamplers
    exfn_(first, count, samplers)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glBindTextures = func(first: GLuint, count: GLsizei, textures: maybe *const GLuint)
internal var ext_glBindTextures: maybe extType_glBindTextures
public func glBindTextures(first: GLuint, count: GLsizei, textures: maybe *const GLuint)
{
    let exfn_ = unwrap ext_glBindTextures
    exfn_(first, count, textures)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glBindVertexBuffers = func(first: GLuint, count: GLsizei, buffers: maybe *const GLuint, offsets: maybe *const GLintptr, strides: maybe *const GLsizei)
internal var ext_glBindVertexBuffers: maybe extType_glBindVertexBuffers
public func glBindVertexBuffers(first: GLuint, count: GLsizei, buffers: maybe *const GLuint, offsets: maybe *const GLintptr, strides: maybe *const GLsizei)
{
    let exfn_ = unwrap ext_glBindVertexBuffers
    exfn_(first, count, buffers, offsets, strides)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glBufferStorage = func(target: GLenum, size: GLsizeiptr, data: maybe *const void, flags: GLbitfield)
internal var ext_glBufferStorage: maybe extType_glBufferStorage
public func glBufferStorage(target: GLenum, size: GLsizeiptr, data: maybe *const void, flags: GLbitfield)
{
    let exfn_ = unwrap ext_glBufferStorage
    exfn_(target, size, data, flags)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glClearTexImage = func(texture: GLuint, level: GLint, format: GLenum, type: GLenum, data: maybe *const void)
internal var ext_glClearTexImage: maybe extType_glClearTexImage
public func glClearTexImage(texture: GLuint, level: GLint, format: GLenum, type: GLenum, data: maybe *const void)
{
    let exfn_ = unwrap ext_glClearTexImage
    exfn_(texture, level, format, type, data)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glClearTexSubImage = func(texture: GLuint, level: GLint, xoffset: GLint, yoffset: GLint, zoffset: GLint, width: GLsizei, height: GLsizei, depth: GLsizei, format: GLenum, type: GLenum, data: maybe *const void)
internal var ext_glClearTexSubImage: maybe extType_glClearTexSubImage
public func glClearTexSubImage(texture: GLuint, level: GLint, xoffset: GLint, yoffset: GLint, zoffset: GLint, width: GLsizei, height: GLsizei, depth: GLsizei, format: GLenum, type: GLenum, data: maybe *const void)
{
    let exfn_ = unwrap ext_glClearTexSubImage
    exfn_(texture, level, xoffset, yoffset, zoffset, width, height, depth, format, type, data)
}
// swc-format on
// END GENERATED

const GL_PRIMITIVE_RESTART_FOR_PATCHES_SUPPORTED = 0x8221
const GL_MAX_VERTEX_ATTRIB_STRIDE                = 0x82E5
const GL_TEXTURE_BUFFER_BINDING                  = 0x8C2A
const GL_MAP_PERSISTENT_BIT                      = 0x0040
const GL_MAP_COHERENT_BIT                        = 0x0080
const GL_DYNAMIC_STORAGE_BIT                     = 0x0100
const GL_CLIENT_STORAGE_BIT                      = 0x0200
const GL_CLIENT_MAPPED_BUFFER_BARRIER_BIT        = 0x00004000
const GL_BUFFER_IMMUTABLE_STORAGE                = 0x821F
const GL_BUFFER_STORAGE_FLAGS                    = 0x8220
const GL_CLEAR_TEXTURE                           = 0x9365
const GL_LOCATION_COMPONENT                      = 0x934A
const GL_TRANSFORM_FEEDBACK_BUFFER_INDEX         = 0x934B
const GL_TRANSFORM_FEEDBACK_BUFFER_STRIDE        = 0x934C
const GL_QUERY_BUFFER                            = 0x9192
const GL_QUERY_BUFFER_BARRIER_BIT                = 0x00008000
const GL_QUERY_BUFFER_BINDING                    = 0x9193
const GL_QUERY_RESULT_NO_WAIT                    = 0x9194
const GL_MIRROR_CLAMP_TO_EDGE                    = 0x8743
