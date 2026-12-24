#global public
#global namespace Ogl

using Swag

// BEGIN GENERATED ogl.4.5.swg 0
// swc-format off

#[Swag.CallingConvention(.C)]
internal alias extType_glBindTextureUnit = func(unit: GLuint, texture: GLuint)
internal var ext_glBindTextureUnit: maybe extType_glBindTextureUnit
public func glBindTextureUnit(unit: GLuint, texture: GLuint)
{
    let exfn_ = unwrap ext_glBindTextureUnit
    exfn_(unit, texture)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glBlitNamedFramebuffer = func(readFramebuffer: GLuint, drawFramebuffer: GLuint, srcX0: GLint, srcY0: GLint, srcX1: GLint, srcY1: GLint, dstX0: GLint, dstY0: GLint, dstX1: GLint, dstY1: GLint, mask: GLbitfield, filter: GLenum)
internal var ext_glBlitNamedFramebuffer: maybe extType_glBlitNamedFramebuffer
public func glBlitNamedFramebuffer(readFramebuffer: GLuint, drawFramebuffer: GLuint, srcX0: GLint, srcY0: GLint, srcX1: GLint, srcY1: GLint, dstX0: GLint, dstY0: GLint, dstX1: GLint, dstY1: GLint, mask: GLbitfield, filter: GLenum)
{
    let exfn_ = unwrap ext_glBlitNamedFramebuffer
    exfn_(readFramebuffer, drawFramebuffer, srcX0, srcY0, srcX1, srcY1, dstX0, dstY0, dstX1, dstY1, mask, filter)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glCheckNamedFramebufferStatus = func(framebuffer: GLuint, target: GLenum)->GLenum
internal var ext_glCheckNamedFramebufferStatus: maybe extType_glCheckNamedFramebufferStatus
public func glCheckNamedFramebufferStatus(framebuffer: GLuint, target: GLenum)->GLenum
{
    let exfn_ = unwrap ext_glCheckNamedFramebufferStatus
    return exfn_(framebuffer, target)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glClearNamedBufferData = func(buffer: GLuint, internalformat: GLenum, format: GLenum, type: GLenum, data: maybe *const void)
internal var ext_glClearNamedBufferData: maybe extType_glClearNamedBufferData
public func glClearNamedBufferData(buffer: GLuint, internalformat: GLenum, format: GLenum, type: GLenum, data: maybe *const void)
{
    let exfn_ = unwrap ext_glClearNamedBufferData
    exfn_(buffer, internalformat, format, type, data)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glClearNamedBufferSubData = func(buffer: GLuint, internalformat: GLenum, offset: GLintptr, size: GLsizeiptr, format: GLenum, type: GLenum, data: maybe *const void)
internal var ext_glClearNamedBufferSubData: maybe extType_glClearNamedBufferSubData
public func glClearNamedBufferSubData(buffer: GLuint, internalformat: GLenum, offset: GLintptr, size: GLsizeiptr, format: GLenum, type: GLenum, data: maybe *const void)
{
    let exfn_ = unwrap ext_glClearNamedBufferSubData
    exfn_(buffer, internalformat, offset, size, format, type, data)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glClearNamedFramebufferfi = func(framebuffer: GLuint, buffer: GLenum, drawbuffer: GLint, depth: GLfloat, stencil: GLint)
internal var ext_glClearNamedFramebufferfi: maybe extType_glClearNamedFramebufferfi
public func glClearNamedFramebufferfi(framebuffer: GLuint, buffer: GLenum, drawbuffer: GLint, depth: GLfloat, stencil: GLint)
{
    let exfn_ = unwrap ext_glClearNamedFramebufferfi
    exfn_(framebuffer, buffer, drawbuffer, depth, stencil)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glClearNamedFramebufferfv = func(framebuffer: GLuint, buffer: GLenum, drawbuffer: GLint, value: maybe *const GLfloat)
internal var ext_glClearNamedFramebufferfv: maybe extType_glClearNamedFramebufferfv
public func glClearNamedFramebufferfv(framebuffer: GLuint, buffer: GLenum, drawbuffer: GLint, value: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glClearNamedFramebufferfv
    exfn_(framebuffer, buffer, drawbuffer, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glClearNamedFramebufferiv = func(framebuffer: GLuint, buffer: GLenum, drawbuffer: GLint, value: maybe *const GLint)
internal var ext_glClearNamedFramebufferiv: maybe extType_glClearNamedFramebufferiv
public func glClearNamedFramebufferiv(framebuffer: GLuint, buffer: GLenum, drawbuffer: GLint, value: maybe *const GLint)
{
    let exfn_ = unwrap ext_glClearNamedFramebufferiv
    exfn_(framebuffer, buffer, drawbuffer, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glClearNamedFramebufferuiv = func(framebuffer: GLuint, buffer: GLenum, drawbuffer: GLint, value: maybe *const GLuint)
internal var ext_glClearNamedFramebufferuiv: maybe extType_glClearNamedFramebufferuiv
public func glClearNamedFramebufferuiv(framebuffer: GLuint, buffer: GLenum, drawbuffer: GLint, value: maybe *const GLuint)
{
    let exfn_ = unwrap ext_glClearNamedFramebufferuiv
    exfn_(framebuffer, buffer, drawbuffer, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glClipControl = func(origin: GLenum, depth: GLenum)
internal var ext_glClipControl: maybe extType_glClipControl
public func glClipControl(origin: GLenum, depth: GLenum)
{
    let exfn_ = unwrap ext_glClipControl
    exfn_(origin, depth)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glCompressedTextureSubImage1D = func(texture: GLuint, level: GLint, xoffset: GLint, width: GLsizei, format: GLenum, imageSize: GLsizei, data: maybe *const void)
internal var ext_glCompressedTextureSubImage1D: maybe extType_glCompressedTextureSubImage1D
public func glCompressedTextureSubImage1D(texture: GLuint, level: GLint, xoffset: GLint, width: GLsizei, format: GLenum, imageSize: GLsizei, data: maybe *const void)
{
    let exfn_ = unwrap ext_glCompressedTextureSubImage1D
    exfn_(texture, level, xoffset, width, format, imageSize, data)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glCompressedTextureSubImage2D = func(texture: GLuint, level: GLint, xoffset: GLint, yoffset: GLint, width: GLsizei, height: GLsizei, format: GLenum, imageSize: GLsizei, data: maybe *const void)
internal var ext_glCompressedTextureSubImage2D: maybe extType_glCompressedTextureSubImage2D
public func glCompressedTextureSubImage2D(texture: GLuint, level: GLint, xoffset: GLint, yoffset: GLint, width: GLsizei, height: GLsizei, format: GLenum, imageSize: GLsizei, data: maybe *const void)
{
    let exfn_ = unwrap ext_glCompressedTextureSubImage2D
    exfn_(texture, level, xoffset, yoffset, width, height, format, imageSize, data)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glCompressedTextureSubImage3D = func(texture: GLuint, level: GLint, xoffset: GLint, yoffset: GLint, zoffset: GLint, width: GLsizei, height: GLsizei, depth: GLsizei, format: GLenum, imageSize: GLsizei, data: maybe *const void)
internal var ext_glCompressedTextureSubImage3D: maybe extType_glCompressedTextureSubImage3D
public func glCompressedTextureSubImage3D(texture: GLuint, level: GLint, xoffset: GLint, yoffset: GLint, zoffset: GLint, width: GLsizei, height: GLsizei, depth: GLsizei, format: GLenum, imageSize: GLsizei, data: maybe *const void)
{
    let exfn_ = unwrap ext_glCompressedTextureSubImage3D
    exfn_(texture, level, xoffset, yoffset, zoffset, width, height, depth, format, imageSize, data)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glCopyNamedBufferSubData = func(readBuffer: GLuint, writeBuffer: GLuint, readOffset: GLintptr, writeOffset: GLintptr, size: GLsizeiptr)
internal var ext_glCopyNamedBufferSubData: maybe extType_glCopyNamedBufferSubData
public func glCopyNamedBufferSubData(readBuffer: GLuint, writeBuffer: GLuint, readOffset: GLintptr, writeOffset: GLintptr, size: GLsizeiptr)
{
    let exfn_ = unwrap ext_glCopyNamedBufferSubData
    exfn_(readBuffer, writeBuffer, readOffset, writeOffset, size)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glCopyTextureSubImage1D = func(texture: GLuint, level: GLint, xoffset: GLint, x: GLint, y: GLint, width: GLsizei)
internal var ext_glCopyTextureSubImage1D: maybe extType_glCopyTextureSubImage1D
public func glCopyTextureSubImage1D(texture: GLuint, level: GLint, xoffset: GLint, x: GLint, y: GLint, width: GLsizei)
{
    let exfn_ = unwrap ext_glCopyTextureSubImage1D
    exfn_(texture, level, xoffset, x, y, width)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glCopyTextureSubImage2D = func(texture: GLuint, level: GLint, xoffset: GLint, yoffset: GLint, x: GLint, y: GLint, width: GLsizei, height: GLsizei)
internal var ext_glCopyTextureSubImage2D: maybe extType_glCopyTextureSubImage2D
public func glCopyTextureSubImage2D(texture: GLuint, level: GLint, xoffset: GLint, yoffset: GLint, x: GLint, y: GLint, width: GLsizei, height: GLsizei)
{
    let exfn_ = unwrap ext_glCopyTextureSubImage2D
    exfn_(texture, level, xoffset, yoffset, x, y, width, height)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glCopyTextureSubImage3D = func(texture: GLuint, level: GLint, xoffset: GLint, yoffset: GLint, zoffset: GLint, x: GLint, y: GLint, width: GLsizei, height: GLsizei)
internal var ext_glCopyTextureSubImage3D: maybe extType_glCopyTextureSubImage3D
public func glCopyTextureSubImage3D(texture: GLuint, level: GLint, xoffset: GLint, yoffset: GLint, zoffset: GLint, x: GLint, y: GLint, width: GLsizei, height: GLsizei)
{
    let exfn_ = unwrap ext_glCopyTextureSubImage3D
    exfn_(texture, level, xoffset, yoffset, zoffset, x, y, width, height)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glCreateBuffers = func(n: GLsizei, buffers: maybe *GLuint)
internal var ext_glCreateBuffers: maybe extType_glCreateBuffers
public func glCreateBuffers(n: GLsizei, buffers: maybe *GLuint)
{
    let exfn_ = unwrap ext_glCreateBuffers
    exfn_(n, buffers)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glCreateFramebuffers = func(n: GLsizei, framebuffers: maybe *GLuint)
internal var ext_glCreateFramebuffers: maybe extType_glCreateFramebuffers
public func glCreateFramebuffers(n: GLsizei, framebuffers: maybe *GLuint)
{
    let exfn_ = unwrap ext_glCreateFramebuffers
    exfn_(n, framebuffers)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glCreateProgramPipelines = func(n: GLsizei, pipelines: maybe *GLuint)
internal var ext_glCreateProgramPipelines: maybe extType_glCreateProgramPipelines
public func glCreateProgramPipelines(n: GLsizei, pipelines: maybe *GLuint)
{
    let exfn_ = unwrap ext_glCreateProgramPipelines
    exfn_(n, pipelines)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glCreateQueries = func(target: GLenum, n: GLsizei, ids: maybe *GLuint)
internal var ext_glCreateQueries: maybe extType_glCreateQueries
public func glCreateQueries(target: GLenum, n: GLsizei, ids: maybe *GLuint)
{
    let exfn_ = unwrap ext_glCreateQueries
    exfn_(target, n, ids)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glCreateRenderbuffers = func(n: GLsizei, renderbuffers: maybe *GLuint)
internal var ext_glCreateRenderbuffers: maybe extType_glCreateRenderbuffers
public func glCreateRenderbuffers(n: GLsizei, renderbuffers: maybe *GLuint)
{
    let exfn_ = unwrap ext_glCreateRenderbuffers
    exfn_(n, renderbuffers)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glCreateSamplers = func(n: GLsizei, samplers: maybe *GLuint)
internal var ext_glCreateSamplers: maybe extType_glCreateSamplers
public func glCreateSamplers(n: GLsizei, samplers: maybe *GLuint)
{
    let exfn_ = unwrap ext_glCreateSamplers
    exfn_(n, samplers)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glCreateTextures = func(target: GLenum, n: GLsizei, textures: maybe *GLuint)
internal var ext_glCreateTextures: maybe extType_glCreateTextures
public func glCreateTextures(target: GLenum, n: GLsizei, textures: maybe *GLuint)
{
    let exfn_ = unwrap ext_glCreateTextures
    exfn_(target, n, textures)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glCreateTransformFeedbacks = func(n: GLsizei, ids: maybe *GLuint)
internal var ext_glCreateTransformFeedbacks: maybe extType_glCreateTransformFeedbacks
public func glCreateTransformFeedbacks(n: GLsizei, ids: maybe *GLuint)
{
    let exfn_ = unwrap ext_glCreateTransformFeedbacks
    exfn_(n, ids)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glCreateVertexArrays = func(n: GLsizei, arrays: maybe *GLuint)
internal var ext_glCreateVertexArrays: maybe extType_glCreateVertexArrays
public func glCreateVertexArrays(n: GLsizei, arrays: maybe *GLuint)
{
    let exfn_ = unwrap ext_glCreateVertexArrays
    exfn_(n, arrays)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glDisableVertexArrayAttrib = func(vaobj: GLuint, index: GLuint)
internal var ext_glDisableVertexArrayAttrib: maybe extType_glDisableVertexArrayAttrib
public func glDisableVertexArrayAttrib(vaobj: GLuint, index: GLuint)
{
    let exfn_ = unwrap ext_glDisableVertexArrayAttrib
    exfn_(vaobj, index)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glEnableVertexArrayAttrib = func(vaobj: GLuint, index: GLuint)
internal var ext_glEnableVertexArrayAttrib: maybe extType_glEnableVertexArrayAttrib
public func glEnableVertexArrayAttrib(vaobj: GLuint, index: GLuint)
{
    let exfn_ = unwrap ext_glEnableVertexArrayAttrib
    exfn_(vaobj, index)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glFlushMappedNamedBufferRange = func(buffer: GLuint, offset: GLintptr, length: GLsizeiptr)
internal var ext_glFlushMappedNamedBufferRange: maybe extType_glFlushMappedNamedBufferRange
public func glFlushMappedNamedBufferRange(buffer: GLuint, offset: GLintptr, length: GLsizeiptr)
{
    let exfn_ = unwrap ext_glFlushMappedNamedBufferRange
    exfn_(buffer, offset, length)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGenerateTextureMipmap = func(texture: GLuint)
internal var ext_glGenerateTextureMipmap: maybe extType_glGenerateTextureMipmap
public func glGenerateTextureMipmap(texture: GLuint)
{
    let exfn_ = unwrap ext_glGenerateTextureMipmap
    exfn_(texture)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetCompressedTextureImage = func(texture: GLuint, level: GLint, bufSize: GLsizei, pixels: maybe *void)
internal var ext_glGetCompressedTextureImage: maybe extType_glGetCompressedTextureImage
public func glGetCompressedTextureImage(texture: GLuint, level: GLint, bufSize: GLsizei, pixels: maybe *void)
{
    let exfn_ = unwrap ext_glGetCompressedTextureImage
    exfn_(texture, level, bufSize, pixels)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetCompressedTextureSubImage = func(texture: GLuint, level: GLint, xoffset: GLint, yoffset: GLint, zoffset: GLint, width: GLsizei, height: GLsizei, depth: GLsizei, bufSize: GLsizei, pixels: maybe *void)
internal var ext_glGetCompressedTextureSubImage: maybe extType_glGetCompressedTextureSubImage
public func glGetCompressedTextureSubImage(texture: GLuint, level: GLint, xoffset: GLint, yoffset: GLint, zoffset: GLint, width: GLsizei, height: GLsizei, depth: GLsizei, bufSize: GLsizei, pixels: maybe *void)
{
    let exfn_ = unwrap ext_glGetCompressedTextureSubImage
    exfn_(texture, level, xoffset, yoffset, zoffset, width, height, depth, bufSize, pixels)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetGraphicsResetStatus = func()->GLenum
internal var ext_glGetGraphicsResetStatus: maybe extType_glGetGraphicsResetStatus
public func glGetGraphicsResetStatus()->GLenum
{
    let exfn_ = unwrap ext_glGetGraphicsResetStatus
    return exfn_()
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetNamedBufferParameteri64v = func(buffer: GLuint, pname: GLenum, params: maybe *GLint64)
internal var ext_glGetNamedBufferParameteri64v: maybe extType_glGetNamedBufferParameteri64v
public func glGetNamedBufferParameteri64v(buffer: GLuint, pname: GLenum, params: maybe *GLint64)
{
    let exfn_ = unwrap ext_glGetNamedBufferParameteri64v
    exfn_(buffer, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetNamedBufferParameteriv = func(buffer: GLuint, pname: GLenum, params: maybe *GLint)
internal var ext_glGetNamedBufferParameteriv: maybe extType_glGetNamedBufferParameteriv
public func glGetNamedBufferParameteriv(buffer: GLuint, pname: GLenum, params: maybe *GLint)
{
    let exfn_ = unwrap ext_glGetNamedBufferParameteriv
    exfn_(buffer, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetNamedBufferPointerv = func(buffer: GLuint, pname: GLenum, params: maybe *maybe *void)
internal var ext_glGetNamedBufferPointerv: maybe extType_glGetNamedBufferPointerv
public func glGetNamedBufferPointerv(buffer: GLuint, pname: GLenum, params: maybe *maybe *void)
{
    let exfn_ = unwrap ext_glGetNamedBufferPointerv
    exfn_(buffer, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetNamedBufferSubData = func(buffer: GLuint, offset: GLintptr, size: GLsizeiptr, data: maybe *void)
internal var ext_glGetNamedBufferSubData: maybe extType_glGetNamedBufferSubData
public func glGetNamedBufferSubData(buffer: GLuint, offset: GLintptr, size: GLsizeiptr, data: maybe *void)
{
    let exfn_ = unwrap ext_glGetNamedBufferSubData
    exfn_(buffer, offset, size, data)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetNamedFramebufferAttachmentParameteriv = func(framebuffer: GLuint, attachment: GLenum, pname: GLenum, params: maybe *GLint)
internal var ext_glGetNamedFramebufferAttachmentParameteriv: maybe extType_glGetNamedFramebufferAttachmentParameteriv
public func glGetNamedFramebufferAttachmentParameteriv(framebuffer: GLuint, attachment: GLenum, pname: GLenum, params: maybe *GLint)
{
    let exfn_ = unwrap ext_glGetNamedFramebufferAttachmentParameteriv
    exfn_(framebuffer, attachment, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetNamedFramebufferParameteriv = func(framebuffer: GLuint, pname: GLenum, param: maybe *GLint)
internal var ext_glGetNamedFramebufferParameteriv: maybe extType_glGetNamedFramebufferParameteriv
public func glGetNamedFramebufferParameteriv(framebuffer: GLuint, pname: GLenum, param: maybe *GLint)
{
    let exfn_ = unwrap ext_glGetNamedFramebufferParameteriv
    exfn_(framebuffer, pname, param)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetNamedRenderbufferParameteriv = func(renderbuffer: GLuint, pname: GLenum, params: maybe *GLint)
internal var ext_glGetNamedRenderbufferParameteriv: maybe extType_glGetNamedRenderbufferParameteriv
public func glGetNamedRenderbufferParameteriv(renderbuffer: GLuint, pname: GLenum, params: maybe *GLint)
{
    let exfn_ = unwrap ext_glGetNamedRenderbufferParameteriv
    exfn_(renderbuffer, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetQueryBufferObjecti64v = func(id: GLuint, buffer: GLuint, pname: GLenum, offset: GLintptr)
internal var ext_glGetQueryBufferObjecti64v: maybe extType_glGetQueryBufferObjecti64v
public func glGetQueryBufferObjecti64v(id: GLuint, buffer: GLuint, pname: GLenum, offset: GLintptr)
{
    let exfn_ = unwrap ext_glGetQueryBufferObjecti64v
    exfn_(id, buffer, pname, offset)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetQueryBufferObjectiv = func(id: GLuint, buffer: GLuint, pname: GLenum, offset: GLintptr)
internal var ext_glGetQueryBufferObjectiv: maybe extType_glGetQueryBufferObjectiv
public func glGetQueryBufferObjectiv(id: GLuint, buffer: GLuint, pname: GLenum, offset: GLintptr)
{
    let exfn_ = unwrap ext_glGetQueryBufferObjectiv
    exfn_(id, buffer, pname, offset)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetQueryBufferObjectui64v = func(id: GLuint, buffer: GLuint, pname: GLenum, offset: GLintptr)
internal var ext_glGetQueryBufferObjectui64v: maybe extType_glGetQueryBufferObjectui64v
public func glGetQueryBufferObjectui64v(id: GLuint, buffer: GLuint, pname: GLenum, offset: GLintptr)
{
    let exfn_ = unwrap ext_glGetQueryBufferObjectui64v
    exfn_(id, buffer, pname, offset)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetQueryBufferObjectuiv = func(id: GLuint, buffer: GLuint, pname: GLenum, offset: GLintptr)
internal var ext_glGetQueryBufferObjectuiv: maybe extType_glGetQueryBufferObjectuiv
public func glGetQueryBufferObjectuiv(id: GLuint, buffer: GLuint, pname: GLenum, offset: GLintptr)
{
    let exfn_ = unwrap ext_glGetQueryBufferObjectuiv
    exfn_(id, buffer, pname, offset)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetTextureImage = func(texture: GLuint, level: GLint, format: GLenum, type: GLenum, bufSize: GLsizei, pixels: maybe *void)
internal var ext_glGetTextureImage: maybe extType_glGetTextureImage
public func glGetTextureImage(texture: GLuint, level: GLint, format: GLenum, type: GLenum, bufSize: GLsizei, pixels: maybe *void)
{
    let exfn_ = unwrap ext_glGetTextureImage
    exfn_(texture, level, format, type, bufSize, pixels)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetTextureLevelParameterfv = func(texture: GLuint, level: GLint, pname: GLenum, params: maybe *GLfloat)
internal var ext_glGetTextureLevelParameterfv: maybe extType_glGetTextureLevelParameterfv
public func glGetTextureLevelParameterfv(texture: GLuint, level: GLint, pname: GLenum, params: maybe *GLfloat)
{
    let exfn_ = unwrap ext_glGetTextureLevelParameterfv
    exfn_(texture, level, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetTextureLevelParameteriv = func(texture: GLuint, level: GLint, pname: GLenum, params: maybe *GLint)
internal var ext_glGetTextureLevelParameteriv: maybe extType_glGetTextureLevelParameteriv
public func glGetTextureLevelParameteriv(texture: GLuint, level: GLint, pname: GLenum, params: maybe *GLint)
{
    let exfn_ = unwrap ext_glGetTextureLevelParameteriv
    exfn_(texture, level, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetTextureParameterIiv = func(texture: GLuint, pname: GLenum, params: maybe *GLint)
internal var ext_glGetTextureParameterIiv: maybe extType_glGetTextureParameterIiv
public func glGetTextureParameterIiv(texture: GLuint, pname: GLenum, params: maybe *GLint)
{
    let exfn_ = unwrap ext_glGetTextureParameterIiv
    exfn_(texture, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetTextureParameterIuiv = func(texture: GLuint, pname: GLenum, params: maybe *GLuint)
internal var ext_glGetTextureParameterIuiv: maybe extType_glGetTextureParameterIuiv
public func glGetTextureParameterIuiv(texture: GLuint, pname: GLenum, params: maybe *GLuint)
{
    let exfn_ = unwrap ext_glGetTextureParameterIuiv
    exfn_(texture, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetTextureParameterfv = func(texture: GLuint, pname: GLenum, params: maybe *GLfloat)
internal var ext_glGetTextureParameterfv: maybe extType_glGetTextureParameterfv
public func glGetTextureParameterfv(texture: GLuint, pname: GLenum, params: maybe *GLfloat)
{
    let exfn_ = unwrap ext_glGetTextureParameterfv
    exfn_(texture, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetTextureParameteriv = func(texture: GLuint, pname: GLenum, params: maybe *GLint)
internal var ext_glGetTextureParameteriv: maybe extType_glGetTextureParameteriv
public func glGetTextureParameteriv(texture: GLuint, pname: GLenum, params: maybe *GLint)
{
    let exfn_ = unwrap ext_glGetTextureParameteriv
    exfn_(texture, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetTextureSubImage = func(texture: GLuint, level: GLint, xoffset: GLint, yoffset: GLint, zoffset: GLint, width: GLsizei, height: GLsizei, depth: GLsizei, format: GLenum, type: GLenum, bufSize: GLsizei, pixels: maybe *void)
internal var ext_glGetTextureSubImage: maybe extType_glGetTextureSubImage
public func glGetTextureSubImage(texture: GLuint, level: GLint, xoffset: GLint, yoffset: GLint, zoffset: GLint, width: GLsizei, height: GLsizei, depth: GLsizei, format: GLenum, type: GLenum, bufSize: GLsizei, pixels: maybe *void)
{
    let exfn_ = unwrap ext_glGetTextureSubImage
    exfn_(texture, level, xoffset, yoffset, zoffset, width, height, depth, format, type, bufSize, pixels)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetTransformFeedbacki64_v = func(xfb: GLuint, pname: GLenum, index: GLuint, param: maybe *GLint64)
internal var ext_glGetTransformFeedbacki64_v: maybe extType_glGetTransformFeedbacki64_v
public func glGetTransformFeedbacki64_v(xfb: GLuint, pname: GLenum, index: GLuint, param: maybe *GLint64)
{
    let exfn_ = unwrap ext_glGetTransformFeedbacki64_v
    exfn_(xfb, pname, index, param)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetTransformFeedbacki_v = func(xfb: GLuint, pname: GLenum, index: GLuint, param: maybe *GLint)
internal var ext_glGetTransformFeedbacki_v: maybe extType_glGetTransformFeedbacki_v
public func glGetTransformFeedbacki_v(xfb: GLuint, pname: GLenum, index: GLuint, param: maybe *GLint)
{
    let exfn_ = unwrap ext_glGetTransformFeedbacki_v
    exfn_(xfb, pname, index, param)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetTransformFeedbackiv = func(xfb: GLuint, pname: GLenum, param: maybe *GLint)
internal var ext_glGetTransformFeedbackiv: maybe extType_glGetTransformFeedbackiv
public func glGetTransformFeedbackiv(xfb: GLuint, pname: GLenum, param: maybe *GLint)
{
    let exfn_ = unwrap ext_glGetTransformFeedbackiv
    exfn_(xfb, pname, param)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetVertexArrayIndexed64iv = func(vaobj: GLuint, index: GLuint, pname: GLenum, param: maybe *GLint64)
internal var ext_glGetVertexArrayIndexed64iv: maybe extType_glGetVertexArrayIndexed64iv
public func glGetVertexArrayIndexed64iv(vaobj: GLuint, index: GLuint, pname: GLenum, param: maybe *GLint64)
{
    let exfn_ = unwrap ext_glGetVertexArrayIndexed64iv
    exfn_(vaobj, index, pname, param)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetVertexArrayIndexediv = func(vaobj: GLuint, index: GLuint, pname: GLenum, param: maybe *GLint)
internal var ext_glGetVertexArrayIndexediv: maybe extType_glGetVertexArrayIndexediv
public func glGetVertexArrayIndexediv(vaobj: GLuint, index: GLuint, pname: GLenum, param: maybe *GLint)
{
    let exfn_ = unwrap ext_glGetVertexArrayIndexediv
    exfn_(vaobj, index, pname, param)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetVertexArrayiv = func(vaobj: GLuint, pname: GLenum, param: maybe *GLint)
internal var ext_glGetVertexArrayiv: maybe extType_glGetVertexArrayiv
public func glGetVertexArrayiv(vaobj: GLuint, pname: GLenum, param: maybe *GLint)
{
    let exfn_ = unwrap ext_glGetVertexArrayiv
    exfn_(vaobj, pname, param)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetnCompressedTexImage = func(target: GLenum, lod: GLint, bufSize: GLsizei, pixels: maybe *GLvoid)
internal var ext_glGetnCompressedTexImage: maybe extType_glGetnCompressedTexImage
public func glGetnCompressedTexImage(target: GLenum, lod: GLint, bufSize: GLsizei, pixels: maybe *GLvoid)
{
    let exfn_ = unwrap ext_glGetnCompressedTexImage
    exfn_(target, lod, bufSize, pixels)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetnTexImage = func(tex: GLenum, level: GLint, format: GLenum, type: GLenum, bufSize: GLsizei, pixels: maybe *GLvoid)
internal var ext_glGetnTexImage: maybe extType_glGetnTexImage
public func glGetnTexImage(tex: GLenum, level: GLint, format: GLenum, type: GLenum, bufSize: GLsizei, pixels: maybe *GLvoid)
{
    let exfn_ = unwrap ext_glGetnTexImage
    exfn_(tex, level, format, type, bufSize, pixels)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetnUniformdv = func(program: GLuint, location: GLint, bufSize: GLsizei, params: maybe *GLdouble)
internal var ext_glGetnUniformdv: maybe extType_glGetnUniformdv
public func glGetnUniformdv(program: GLuint, location: GLint, bufSize: GLsizei, params: maybe *GLdouble)
{
    let exfn_ = unwrap ext_glGetnUniformdv
    exfn_(program, location, bufSize, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetnUniformfv = func(program: GLuint, location: GLint, bufSize: GLsizei, params: maybe *GLfloat)
internal var ext_glGetnUniformfv: maybe extType_glGetnUniformfv
public func glGetnUniformfv(program: GLuint, location: GLint, bufSize: GLsizei, params: maybe *GLfloat)
{
    let exfn_ = unwrap ext_glGetnUniformfv
    exfn_(program, location, bufSize, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetnUniformiv = func(program: GLuint, location: GLint, bufSize: GLsizei, params: maybe *GLint)
internal var ext_glGetnUniformiv: maybe extType_glGetnUniformiv
public func glGetnUniformiv(program: GLuint, location: GLint, bufSize: GLsizei, params: maybe *GLint)
{
    let exfn_ = unwrap ext_glGetnUniformiv
    exfn_(program, location, bufSize, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetnUniformuiv = func(program: GLuint, location: GLint, bufSize: GLsizei, params: maybe *GLuint)
internal var ext_glGetnUniformuiv: maybe extType_glGetnUniformuiv
public func glGetnUniformuiv(program: GLuint, location: GLint, bufSize: GLsizei, params: maybe *GLuint)
{
    let exfn_ = unwrap ext_glGetnUniformuiv
    exfn_(program, location, bufSize, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glInvalidateNamedFramebufferData = func(framebuffer: GLuint, numAttachments: GLsizei, attachments: maybe *const GLenum)
internal var ext_glInvalidateNamedFramebufferData: maybe extType_glInvalidateNamedFramebufferData
public func glInvalidateNamedFramebufferData(framebuffer: GLuint, numAttachments: GLsizei, attachments: maybe *const GLenum)
{
    let exfn_ = unwrap ext_glInvalidateNamedFramebufferData
    exfn_(framebuffer, numAttachments, attachments)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glInvalidateNamedFramebufferSubData = func(framebuffer: GLuint, numAttachments: GLsizei, attachments: maybe *const GLenum, x: GLint, y: GLint, width: GLsizei, height: GLsizei)
internal var ext_glInvalidateNamedFramebufferSubData: maybe extType_glInvalidateNamedFramebufferSubData
public func glInvalidateNamedFramebufferSubData(framebuffer: GLuint, numAttachments: GLsizei, attachments: maybe *const GLenum, x: GLint, y: GLint, width: GLsizei, height: GLsizei)
{
    let exfn_ = unwrap ext_glInvalidateNamedFramebufferSubData
    exfn_(framebuffer, numAttachments, attachments, x, y, width, height)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMemoryBarrierByRegion = func(barriers: GLbitfield)
internal var ext_glMemoryBarrierByRegion: maybe extType_glMemoryBarrierByRegion
public func glMemoryBarrierByRegion(barriers: GLbitfield)
{
    let exfn_ = unwrap ext_glMemoryBarrierByRegion
    exfn_(barriers)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glNamedBufferData = func(buffer: GLuint, size: GLsizeiptr, data: maybe *const void, usage: GLenum)
internal var ext_glNamedBufferData: maybe extType_glNamedBufferData
public func glNamedBufferData(buffer: GLuint, size: GLsizeiptr, data: maybe *const void, usage: GLenum)
{
    let exfn_ = unwrap ext_glNamedBufferData
    exfn_(buffer, size, data, usage)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glNamedBufferStorage = func(buffer: GLuint, size: GLsizeiptr, data: maybe *const void, flags: GLbitfield)
internal var ext_glNamedBufferStorage: maybe extType_glNamedBufferStorage
public func glNamedBufferStorage(buffer: GLuint, size: GLsizeiptr, data: maybe *const void, flags: GLbitfield)
{
    let exfn_ = unwrap ext_glNamedBufferStorage
    exfn_(buffer, size, data, flags)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glNamedBufferSubData = func(buffer: GLuint, offset: GLintptr, size: GLsizeiptr, data: maybe *const void)
internal var ext_glNamedBufferSubData: maybe extType_glNamedBufferSubData
public func glNamedBufferSubData(buffer: GLuint, offset: GLintptr, size: GLsizeiptr, data: maybe *const void)
{
    let exfn_ = unwrap ext_glNamedBufferSubData
    exfn_(buffer, offset, size, data)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glNamedFramebufferDrawBuffer = func(framebuffer: GLuint, buf: GLenum)
internal var ext_glNamedFramebufferDrawBuffer: maybe extType_glNamedFramebufferDrawBuffer
public func glNamedFramebufferDrawBuffer(framebuffer: GLuint, buf: GLenum)
{
    let exfn_ = unwrap ext_glNamedFramebufferDrawBuffer
    exfn_(framebuffer, buf)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glNamedFramebufferDrawBuffers = func(framebuffer: GLuint, n: GLsizei, bufs: maybe *const GLenum)
internal var ext_glNamedFramebufferDrawBuffers: maybe extType_glNamedFramebufferDrawBuffers
public func glNamedFramebufferDrawBuffers(framebuffer: GLuint, n: GLsizei, bufs: maybe *const GLenum)
{
    let exfn_ = unwrap ext_glNamedFramebufferDrawBuffers
    exfn_(framebuffer, n, bufs)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glNamedFramebufferParameteri = func(framebuffer: GLuint, pname: GLenum, param: GLint)
internal var ext_glNamedFramebufferParameteri: maybe extType_glNamedFramebufferParameteri
public func glNamedFramebufferParameteri(framebuffer: GLuint, pname: GLenum, param: GLint)
{
    let exfn_ = unwrap ext_glNamedFramebufferParameteri
    exfn_(framebuffer, pname, param)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glNamedFramebufferReadBuffer = func(framebuffer: GLuint, src: GLenum)
internal var ext_glNamedFramebufferReadBuffer: maybe extType_glNamedFramebufferReadBuffer
public func glNamedFramebufferReadBuffer(framebuffer: GLuint, src: GLenum)
{
    let exfn_ = unwrap ext_glNamedFramebufferReadBuffer
    exfn_(framebuffer, src)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glNamedFramebufferRenderbuffer = func(framebuffer: GLuint, attachment: GLenum, renderbuffertarget: GLenum, renderbuffer: GLuint)
internal var ext_glNamedFramebufferRenderbuffer: maybe extType_glNamedFramebufferRenderbuffer
public func glNamedFramebufferRenderbuffer(framebuffer: GLuint, attachment: GLenum, renderbuffertarget: GLenum, renderbuffer: GLuint)
{
    let exfn_ = unwrap ext_glNamedFramebufferRenderbuffer
    exfn_(framebuffer, attachment, renderbuffertarget, renderbuffer)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glNamedFramebufferTexture = func(framebuffer: GLuint, attachment: GLenum, texture: GLuint, level: GLint)
internal var ext_glNamedFramebufferTexture: maybe extType_glNamedFramebufferTexture
public func glNamedFramebufferTexture(framebuffer: GLuint, attachment: GLenum, texture: GLuint, level: GLint)
{
    let exfn_ = unwrap ext_glNamedFramebufferTexture
    exfn_(framebuffer, attachment, texture, level)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glNamedFramebufferTextureLayer = func(framebuffer: GLuint, attachment: GLenum, texture: GLuint, level: GLint, layer: GLint)
internal var ext_glNamedFramebufferTextureLayer: maybe extType_glNamedFramebufferTextureLayer
public func glNamedFramebufferTextureLayer(framebuffer: GLuint, attachment: GLenum, texture: GLuint, level: GLint, layer: GLint)
{
    let exfn_ = unwrap ext_glNamedFramebufferTextureLayer
    exfn_(framebuffer, attachment, texture, level, layer)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glNamedRenderbufferStorage = func(renderbuffer: GLuint, internalformat: GLenum, width: GLsizei, height: GLsizei)
internal var ext_glNamedRenderbufferStorage: maybe extType_glNamedRenderbufferStorage
public func glNamedRenderbufferStorage(renderbuffer: GLuint, internalformat: GLenum, width: GLsizei, height: GLsizei)
{
    let exfn_ = unwrap ext_glNamedRenderbufferStorage
    exfn_(renderbuffer, internalformat, width, height)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glNamedRenderbufferStorageMultisample = func(renderbuffer: GLuint, samples: GLsizei, internalformat: GLenum, width: GLsizei, height: GLsizei)
internal var ext_glNamedRenderbufferStorageMultisample: maybe extType_glNamedRenderbufferStorageMultisample
public func glNamedRenderbufferStorageMultisample(renderbuffer: GLuint, samples: GLsizei, internalformat: GLenum, width: GLsizei, height: GLsizei)
{
    let exfn_ = unwrap ext_glNamedRenderbufferStorageMultisample
    exfn_(renderbuffer, samples, internalformat, width, height)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glReadnPixels = func(x: GLint, y: GLint, width: GLsizei, height: GLsizei, format: GLenum, type: GLenum, bufSize: GLsizei, data: maybe *void)
internal var ext_glReadnPixels: maybe extType_glReadnPixels
public func glReadnPixels(x: GLint, y: GLint, width: GLsizei, height: GLsizei, format: GLenum, type: GLenum, bufSize: GLsizei, data: maybe *void)
{
    let exfn_ = unwrap ext_glReadnPixels
    exfn_(x, y, width, height, format, type, bufSize, data)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTextureBarrier = func()
internal var ext_glTextureBarrier: maybe extType_glTextureBarrier
public func glTextureBarrier()
{
    let exfn_ = unwrap ext_glTextureBarrier
    exfn_()
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTextureBuffer = func(texture: GLuint, internalformat: GLenum, buffer: GLuint)
internal var ext_glTextureBuffer: maybe extType_glTextureBuffer
public func glTextureBuffer(texture: GLuint, internalformat: GLenum, buffer: GLuint)
{
    let exfn_ = unwrap ext_glTextureBuffer
    exfn_(texture, internalformat, buffer)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTextureBufferRange = func(texture: GLuint, internalformat: GLenum, buffer: GLuint, offset: GLintptr, size: GLsizeiptr)
internal var ext_glTextureBufferRange: maybe extType_glTextureBufferRange
public func glTextureBufferRange(texture: GLuint, internalformat: GLenum, buffer: GLuint, offset: GLintptr, size: GLsizeiptr)
{
    let exfn_ = unwrap ext_glTextureBufferRange
    exfn_(texture, internalformat, buffer, offset, size)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTextureParameterIiv = func(texture: GLuint, pname: GLenum, params: maybe *const GLint)
internal var ext_glTextureParameterIiv: maybe extType_glTextureParameterIiv
public func glTextureParameterIiv(texture: GLuint, pname: GLenum, params: maybe *const GLint)
{
    let exfn_ = unwrap ext_glTextureParameterIiv
    exfn_(texture, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTextureParameterIuiv = func(texture: GLuint, pname: GLenum, params: maybe *const GLuint)
internal var ext_glTextureParameterIuiv: maybe extType_glTextureParameterIuiv
public func glTextureParameterIuiv(texture: GLuint, pname: GLenum, params: maybe *const GLuint)
{
    let exfn_ = unwrap ext_glTextureParameterIuiv
    exfn_(texture, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTextureParameterf = func(texture: GLuint, pname: GLenum, param: GLfloat)
internal var ext_glTextureParameterf: maybe extType_glTextureParameterf
public func glTextureParameterf(texture: GLuint, pname: GLenum, param: GLfloat)
{
    let exfn_ = unwrap ext_glTextureParameterf
    exfn_(texture, pname, param)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTextureParameterfv = func(texture: GLuint, pname: GLenum, param: maybe *const GLfloat)
internal var ext_glTextureParameterfv: maybe extType_glTextureParameterfv
public func glTextureParameterfv(texture: GLuint, pname: GLenum, param: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glTextureParameterfv
    exfn_(texture, pname, param)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTextureParameteri = func(texture: GLuint, pname: GLenum, param: GLint)
internal var ext_glTextureParameteri: maybe extType_glTextureParameteri
public func glTextureParameteri(texture: GLuint, pname: GLenum, param: GLint)
{
    let exfn_ = unwrap ext_glTextureParameteri
    exfn_(texture, pname, param)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTextureParameteriv = func(texture: GLuint, pname: GLenum, param: maybe *const GLint)
internal var ext_glTextureParameteriv: maybe extType_glTextureParameteriv
public func glTextureParameteriv(texture: GLuint, pname: GLenum, param: maybe *const GLint)
{
    let exfn_ = unwrap ext_glTextureParameteriv
    exfn_(texture, pname, param)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTextureStorage1D = func(texture: GLuint, levels: GLsizei, internalformat: GLenum, width: GLsizei)
internal var ext_glTextureStorage1D: maybe extType_glTextureStorage1D
public func glTextureStorage1D(texture: GLuint, levels: GLsizei, internalformat: GLenum, width: GLsizei)
{
    let exfn_ = unwrap ext_glTextureStorage1D
    exfn_(texture, levels, internalformat, width)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTextureStorage2D = func(texture: GLuint, levels: GLsizei, internalformat: GLenum, width: GLsizei, height: GLsizei)
internal var ext_glTextureStorage2D: maybe extType_glTextureStorage2D
public func glTextureStorage2D(texture: GLuint, levels: GLsizei, internalformat: GLenum, width: GLsizei, height: GLsizei)
{
    let exfn_ = unwrap ext_glTextureStorage2D
    exfn_(texture, levels, internalformat, width, height)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTextureStorage2DMultisample = func(texture: GLuint, samples: GLsizei, internalformat: GLenum, width: GLsizei, height: GLsizei, fixedsamplelocations: GLboolean)
internal var ext_glTextureStorage2DMultisample: maybe extType_glTextureStorage2DMultisample
public func glTextureStorage2DMultisample(texture: GLuint, samples: GLsizei, internalformat: GLenum, width: GLsizei, height: GLsizei, fixedsamplelocations: GLboolean)
{
    let exfn_ = unwrap ext_glTextureStorage2DMultisample
    exfn_(texture, samples, internalformat, width, height, fixedsamplelocations)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTextureStorage3D = func(texture: GLuint, levels: GLsizei, internalformat: GLenum, width: GLsizei, height: GLsizei, depth: GLsizei)
internal var ext_glTextureStorage3D: maybe extType_glTextureStorage3D
public func glTextureStorage3D(texture: GLuint, levels: GLsizei, internalformat: GLenum, width: GLsizei, height: GLsizei, depth: GLsizei)
{
    let exfn_ = unwrap ext_glTextureStorage3D
    exfn_(texture, levels, internalformat, width, height, depth)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTextureStorage3DMultisample = func(texture: GLuint, samples: GLsizei, internalformat: GLenum, width: GLsizei, height: GLsizei, depth: GLsizei, fixedsamplelocations: GLboolean)
internal var ext_glTextureStorage3DMultisample: maybe extType_glTextureStorage3DMultisample
public func glTextureStorage3DMultisample(texture: GLuint, samples: GLsizei, internalformat: GLenum, width: GLsizei, height: GLsizei, depth: GLsizei, fixedsamplelocations: GLboolean)
{
    let exfn_ = unwrap ext_glTextureStorage3DMultisample
    exfn_(texture, samples, internalformat, width, height, depth, fixedsamplelocations)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTextureSubImage1D = func(texture: GLuint, level: GLint, xoffset: GLint, width: GLsizei, format: GLenum, type: GLenum, pixels: maybe *const void)
internal var ext_glTextureSubImage1D: maybe extType_glTextureSubImage1D
public func glTextureSubImage1D(texture: GLuint, level: GLint, xoffset: GLint, width: GLsizei, format: GLenum, type: GLenum, pixels: maybe *const void)
{
    let exfn_ = unwrap ext_glTextureSubImage1D
    exfn_(texture, level, xoffset, width, format, type, pixels)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTextureSubImage2D = func(texture: GLuint, level: GLint, xoffset: GLint, yoffset: GLint, width: GLsizei, height: GLsizei, format: GLenum, type: GLenum, pixels: maybe *const void)
internal var ext_glTextureSubImage2D: maybe extType_glTextureSubImage2D
public func glTextureSubImage2D(texture: GLuint, level: GLint, xoffset: GLint, yoffset: GLint, width: GLsizei, height: GLsizei, format: GLenum, type: GLenum, pixels: maybe *const void)
{
    let exfn_ = unwrap ext_glTextureSubImage2D
    exfn_(texture, level, xoffset, yoffset, width, height, format, type, pixels)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTextureSubImage3D = func(texture: GLuint, level: GLint, xoffset: GLint, yoffset: GLint, zoffset: GLint, width: GLsizei, height: GLsizei, depth: GLsizei, format: GLenum, type: GLenum, pixels: maybe *const void)
internal var ext_glTextureSubImage3D: maybe extType_glTextureSubImage3D
public func glTextureSubImage3D(texture: GLuint, level: GLint, xoffset: GLint, yoffset: GLint, zoffset: GLint, width: GLsizei, height: GLsizei, depth: GLsizei, format: GLenum, type: GLenum, pixels: maybe *const void)
{
    let exfn_ = unwrap ext_glTextureSubImage3D
    exfn_(texture, level, xoffset, yoffset, zoffset, width, height, depth, format, type, pixels)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTransformFeedbackBufferBase = func(xfb: GLuint, index: GLuint, buffer: GLuint)
internal var ext_glTransformFeedbackBufferBase: maybe extType_glTransformFeedbackBufferBase
public func glTransformFeedbackBufferBase(xfb: GLuint, index: GLuint, buffer: GLuint)
{
    let exfn_ = unwrap ext_glTransformFeedbackBufferBase
    exfn_(xfb, index, buffer)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTransformFeedbackBufferRange = func(xfb: GLuint, index: GLuint, buffer: GLuint, offset: GLintptr, size: GLsizeiptr)
internal var ext_glTransformFeedbackBufferRange: maybe extType_glTransformFeedbackBufferRange
public func glTransformFeedbackBufferRange(xfb: GLuint, index: GLuint, buffer: GLuint, offset: GLintptr, size: GLsizeiptr)
{
    let exfn_ = unwrap ext_glTransformFeedbackBufferRange
    exfn_(xfb, index, buffer, offset, size)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUnmapNamedBuffer = func(buffer: GLuint)->maybe *maybe *void
internal var ext_glUnmapNamedBuffer: maybe extType_glUnmapNamedBuffer
public func glUnmapNamedBuffer(buffer: GLuint)->maybe *maybe *void
{
    let exfn_ = unwrap ext_glUnmapNamedBuffer
    return exfn_(buffer)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexArrayAttribBinding = func(vaobj: GLuint, attribindex: GLuint, bindingindex: GLuint)
internal var ext_glVertexArrayAttribBinding: maybe extType_glVertexArrayAttribBinding
public func glVertexArrayAttribBinding(vaobj: GLuint, attribindex: GLuint, bindingindex: GLuint)
{
    let exfn_ = unwrap ext_glVertexArrayAttribBinding
    exfn_(vaobj, attribindex, bindingindex)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexArrayAttribFormat = func(vaobj: GLuint, attribindex: GLuint, size: GLint, type: GLenum, normalized: GLboolean, relativeoffset: GLuint)
internal var ext_glVertexArrayAttribFormat: maybe extType_glVertexArrayAttribFormat
public func glVertexArrayAttribFormat(vaobj: GLuint, attribindex: GLuint, size: GLint, type: GLenum, normalized: GLboolean, relativeoffset: GLuint)
{
    let exfn_ = unwrap ext_glVertexArrayAttribFormat
    exfn_(vaobj, attribindex, size, type, normalized, relativeoffset)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexArrayAttribIFormat = func(vaobj: GLuint, attribindex: GLuint, size: GLint, type: GLenum, relativeoffset: GLuint)
internal var ext_glVertexArrayAttribIFormat: maybe extType_glVertexArrayAttribIFormat
public func glVertexArrayAttribIFormat(vaobj: GLuint, attribindex: GLuint, size: GLint, type: GLenum, relativeoffset: GLuint)
{
    let exfn_ = unwrap ext_glVertexArrayAttribIFormat
    exfn_(vaobj, attribindex, size, type, relativeoffset)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexArrayAttribLFormat = func(vaobj: GLuint, attribindex: GLuint, size: GLint, type: GLenum, relativeoffset: GLuint)
internal var ext_glVertexArrayAttribLFormat: maybe extType_glVertexArrayAttribLFormat
public func glVertexArrayAttribLFormat(vaobj: GLuint, attribindex: GLuint, size: GLint, type: GLenum, relativeoffset: GLuint)
{
    let exfn_ = unwrap ext_glVertexArrayAttribLFormat
    exfn_(vaobj, attribindex, size, type, relativeoffset)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexArrayBindingDivisor = func(vaobj: GLuint, bindingindex: GLuint, divisor: GLuint)
internal var ext_glVertexArrayBindingDivisor: maybe extType_glVertexArrayBindingDivisor
public func glVertexArrayBindingDivisor(vaobj: GLuint, bindingindex: GLuint, divisor: GLuint)
{
    let exfn_ = unwrap ext_glVertexArrayBindingDivisor
    exfn_(vaobj, bindingindex, divisor)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexArrayElementBuffer = func(vaobj: GLuint, buffer: GLuint)
internal var ext_glVertexArrayElementBuffer: maybe extType_glVertexArrayElementBuffer
public func glVertexArrayElementBuffer(vaobj: GLuint, buffer: GLuint)
{
    let exfn_ = unwrap ext_glVertexArrayElementBuffer
    exfn_(vaobj, buffer)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexArrayVertexBuffer = func(vaobj: GLuint, bindingindex: GLuint, buffer: GLuint, offset: GLintptr, stride: GLsizei)
internal var ext_glVertexArrayVertexBuffer: maybe extType_glVertexArrayVertexBuffer
public func glVertexArrayVertexBuffer(vaobj: GLuint, bindingindex: GLuint, buffer: GLuint, offset: GLintptr, stride: GLsizei)
{
    let exfn_ = unwrap ext_glVertexArrayVertexBuffer
    exfn_(vaobj, bindingindex, buffer, offset, stride)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexArrayVertexBuffers = func(vaobj: GLuint, first: GLuint, count: GLsizei, buffers: maybe *const GLuint, offsets: maybe *const GLintptr, strides: maybe *const GLsizei)
internal var ext_glVertexArrayVertexBuffers: maybe extType_glVertexArrayVertexBuffers
public func glVertexArrayVertexBuffers(vaobj: GLuint, first: GLuint, count: GLsizei, buffers: maybe *const GLuint, offsets: maybe *const GLintptr, strides: maybe *const GLsizei)
{
    let exfn_ = unwrap ext_glVertexArrayVertexBuffers
    exfn_(vaobj, first, count, buffers, offsets, strides)
}
// swc-format on
// END GENERATED

const GL_CONTEXT_FLAG_ROBUST_ACCESS_BIT       = 0x00000004
const GL_CONTEXT_LOST                         = 0x0507
const GL_NEGATIVE_ONE_TO_ONE                  = 0x935E
const GL_ZERO_TO_ONE                          = 0x935F
const GL_CLIP_ORIGIN                          = 0x935C
const GL_CLIP_DEPTH_MODE                      = 0x935D
const GL_QUERY_WAIT_INVERTED                  = 0x8E17
const GL_QUERY_NO_WAIT_INVERTED               = 0x8E18
const GL_QUERY_BY_REGION_WAIT_INVERTED        = 0x8E19
const GL_QUERY_BY_REGION_NO_WAIT_INVERTED     = 0x8E1A
const GL_MAX_CULL_DISTANCES                   = 0x82F9
const GL_MAX_COMBINED_CLIP_AND_CULL_DISTANCES = 0x82FA
const GL_TEXTURE_TARGET                       = 0x1006
const GL_QUERY_TARGET                         = 0x82EA
const GL_GUILTY_CONTEXT_RESET                 = 0x8253
const GL_INNOCENT_CONTEXT_RESET               = 0x8254
const GL_UNKNOWN_CONTEXT_RESET                = 0x8255
const GL_RESET_NOTIFICATION_STRATEGY          = 0x8256
const GL_LOSE_CONTEXT_ON_RESET                = 0x8252
const GL_NO_RESET_NOTIFICATION                = 0x8261
const GL_CONTEXT_RELEASE_BEHAVIOR             = 0x82FB
const GL_CONTEXT_RELEASE_BEHAVIOR_FLUSH       = 0x82FC
