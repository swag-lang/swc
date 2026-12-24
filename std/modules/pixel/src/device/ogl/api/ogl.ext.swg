#global public
#global namespace Ogl

using Swag

/* ----------------------- GL_EXT_EGL_image_storage ------------------------ */

alias GLeglImageOES = maybe *void

const GL_EXT_EGL_image_storage = 1

// BEGIN GENERATED ogl.ext.swg 0
// swc-format off

#[Swag.CallingConvention(.C)]
internal alias extType_glEGLImageTargetTexStorageEXT = func(target: GLenum, image: GLeglImageOES, attrib_list: maybe *const GLint)
internal var ext_glEGLImageTargetTexStorageEXT: maybe extType_glEGLImageTargetTexStorageEXT
public func glEGLImageTargetTexStorageEXT(target: GLenum, image: GLeglImageOES, attrib_list: maybe *const GLint)
{
    let exfn_ = unwrap ext_glEGLImageTargetTexStorageEXT
    exfn_(target, image, attrib_list)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glEGLImageTargetTextureStorageEXT = func(texture: GLuint, image: GLeglImageOES, attrib_list: maybe *const GLint)
internal var ext_glEGLImageTargetTextureStorageEXT: maybe extType_glEGLImageTargetTextureStorageEXT
public func glEGLImageTargetTextureStorageEXT(texture: GLuint, image: GLeglImageOES, attrib_list: maybe *const GLint)
{
    let exfn_ = unwrap ext_glEGLImageTargetTextureStorageEXT
    exfn_(texture, image, attrib_list)
}
// swc-format on
// END GENERATED

/* ---------------------------- GL_EXT_EGL_sync ---------------------------- */

const GL_EXT_EGL_sync = 1

/* -------------------------- GL_EXT_debug_label --------------------------- */

const GL_EXT_debug_label             = 1
const GL_PROGRAM_PIPELINE_OBJECT_EXT = 0x8A4F
const GL_PROGRAM_OBJECT_EXT          = 0x8B40
const GL_SHADER_OBJECT_EXT           = 0x8B48
const GL_BUFFER_OBJECT_EXT           = 0x9151
const GL_QUERY_OBJECT_EXT            = 0x9153
const GL_VERTEX_ARRAY_OBJECT_EXT     = 0x9154

// BEGIN GENERATED ogl.ext.swg 1
// swc-format off

#[Swag.CallingConvention(.C)]
internal alias extType_glGetObjectLabelEXT = func(type: GLenum, object: GLuint, bufSize: GLsizei, length: maybe *GLsizei, label: maybe *GLchar)
internal var ext_glGetObjectLabelEXT: maybe extType_glGetObjectLabelEXT
public func glGetObjectLabelEXT(type: GLenum, object: GLuint, bufSize: GLsizei, length: maybe *GLsizei, label: maybe *GLchar)
{
    let exfn_ = unwrap ext_glGetObjectLabelEXT
    exfn_(type, object, bufSize, length, label)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glLabelObjectEXT = func(type: GLenum, object: GLuint, length: GLsizei, label: maybe *const GLchar)
internal var ext_glLabelObjectEXT: maybe extType_glLabelObjectEXT
public func glLabelObjectEXT(type: GLenum, object: GLuint, length: GLsizei, label: maybe *const GLchar)
{
    let exfn_ = unwrap ext_glLabelObjectEXT
    exfn_(type, object, length, label)
}
// swc-format on
// END GENERATED

/* -------------------------- GL_EXT_debug_marker -------------------------- */

const GL_EXT_debug_marker = 1

// BEGIN GENERATED ogl.ext.swg 2
// swc-format off

#[Swag.CallingConvention(.C)]
internal alias extType_glInsertEventMarkerEXT = func(length: GLsizei, marker: maybe *const GLchar)
internal var ext_glInsertEventMarkerEXT: maybe extType_glInsertEventMarkerEXT
public func glInsertEventMarkerEXT(length: GLsizei, marker: maybe *const GLchar)
{
    let exfn_ = unwrap ext_glInsertEventMarkerEXT
    exfn_(length, marker)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glPopGroupMarkerEXT = func()
internal var ext_glPopGroupMarkerEXT: maybe extType_glPopGroupMarkerEXT
public func glPopGroupMarkerEXT()
{
    let exfn_ = unwrap ext_glPopGroupMarkerEXT
    exfn_()
}

#[Swag.CallingConvention(.C)]
internal alias extType_glPushGroupMarkerEXT = func(length: GLsizei, marker: maybe *const GLchar)
internal var ext_glPushGroupMarkerEXT: maybe extType_glPushGroupMarkerEXT
public func glPushGroupMarkerEXT(length: GLsizei, marker: maybe *const GLchar)
{
    let exfn_ = unwrap ext_glPushGroupMarkerEXT
    exfn_(length, marker)
}
// swc-format on
// END GENERATED

/* ---------------------- GL_EXT_direct_state_access ----------------------- */

const GL_EXT_direct_state_access        = 1
const GL_PROGRAM_MATRIX_EXT             = 0x8E2D
const GL_TRANSPOSE_PROGRAM_MATRIX_EXT   = 0x8E2E
const GL_PROGRAM_MATRIX_STACK_DEPTH_EXT = 0x8E2F

// BEGIN GENERATED ogl.ext.swg 3
// swc-format off

#[Swag.CallingConvention(.C)]
internal alias extType_glBindMultiTextureEXT = func(texunit: GLenum, target: GLenum, texture: GLuint)
internal var ext_glBindMultiTextureEXT: maybe extType_glBindMultiTextureEXT
public func glBindMultiTextureEXT(texunit: GLenum, target: GLenum, texture: GLuint)
{
    let exfn_ = unwrap ext_glBindMultiTextureEXT
    exfn_(texunit, target, texture)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glCheckNamedFramebufferStatusEXT = func(framebuffer: GLuint, target: GLenum)->GLenum
internal var ext_glCheckNamedFramebufferStatusEXT: maybe extType_glCheckNamedFramebufferStatusEXT
public func glCheckNamedFramebufferStatusEXT(framebuffer: GLuint, target: GLenum)->GLenum
{
    let exfn_ = unwrap ext_glCheckNamedFramebufferStatusEXT
    return exfn_(framebuffer, target)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glClearNamedBufferDataEXT = func(buffer: GLuint, internalformat: GLenum, format: GLenum, type: GLenum, data: maybe *const void)
internal var ext_glClearNamedBufferDataEXT: maybe extType_glClearNamedBufferDataEXT
public func glClearNamedBufferDataEXT(buffer: GLuint, internalformat: GLenum, format: GLenum, type: GLenum, data: maybe *const void)
{
    let exfn_ = unwrap ext_glClearNamedBufferDataEXT
    exfn_(buffer, internalformat, format, type, data)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glClearNamedBufferSubDataEXT = func(buffer: GLuint, internalformat: GLenum, offset: GLsizeiptr, size: GLsizeiptr, format: GLenum, type: GLenum, data: maybe *const void)
internal var ext_glClearNamedBufferSubDataEXT: maybe extType_glClearNamedBufferSubDataEXT
public func glClearNamedBufferSubDataEXT(buffer: GLuint, internalformat: GLenum, offset: GLsizeiptr, size: GLsizeiptr, format: GLenum, type: GLenum, data: maybe *const void)
{
    let exfn_ = unwrap ext_glClearNamedBufferSubDataEXT
    exfn_(buffer, internalformat, offset, size, format, type, data)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glClientAttribDefaultEXT = func(mask: GLbitfield)
internal var ext_glClientAttribDefaultEXT: maybe extType_glClientAttribDefaultEXT
public func glClientAttribDefaultEXT(mask: GLbitfield)
{
    let exfn_ = unwrap ext_glClientAttribDefaultEXT
    exfn_(mask)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glCompressedMultiTexImage1DEXT = func(texunit: GLenum, target: GLenum, level: GLint, internalformat: GLenum, width: GLsizei, border: GLint, imageSize: GLsizei, bits: maybe *const void)
internal var ext_glCompressedMultiTexImage1DEXT: maybe extType_glCompressedMultiTexImage1DEXT
public func glCompressedMultiTexImage1DEXT(texunit: GLenum, target: GLenum, level: GLint, internalformat: GLenum, width: GLsizei, border: GLint, imageSize: GLsizei, bits: maybe *const void)
{
    let exfn_ = unwrap ext_glCompressedMultiTexImage1DEXT
    exfn_(texunit, target, level, internalformat, width, border, imageSize, bits)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glCompressedMultiTexImage2DEXT = func(texunit: GLenum, target: GLenum, level: GLint, internalformat: GLenum, width: GLsizei, height: GLsizei, border: GLint, imageSize: GLsizei, bits: maybe *const void)
internal var ext_glCompressedMultiTexImage2DEXT: maybe extType_glCompressedMultiTexImage2DEXT
public func glCompressedMultiTexImage2DEXT(texunit: GLenum, target: GLenum, level: GLint, internalformat: GLenum, width: GLsizei, height: GLsizei, border: GLint, imageSize: GLsizei, bits: maybe *const void)
{
    let exfn_ = unwrap ext_glCompressedMultiTexImage2DEXT
    exfn_(texunit, target, level, internalformat, width, height, border, imageSize, bits)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glCompressedMultiTexImage3DEXT = func(texunit: GLenum, target: GLenum, level: GLint, internalformat: GLenum, width: GLsizei, height: GLsizei, depth: GLsizei, border: GLint, imageSize: GLsizei, bits: maybe *const void)
internal var ext_glCompressedMultiTexImage3DEXT: maybe extType_glCompressedMultiTexImage3DEXT
public func glCompressedMultiTexImage3DEXT(texunit: GLenum, target: GLenum, level: GLint, internalformat: GLenum, width: GLsizei, height: GLsizei, depth: GLsizei, border: GLint, imageSize: GLsizei, bits: maybe *const void)
{
    let exfn_ = unwrap ext_glCompressedMultiTexImage3DEXT
    exfn_(texunit, target, level, internalformat, width, height, depth, border, imageSize, bits)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glCompressedMultiTexSubImage1DEXT = func(texunit: GLenum, target: GLenum, level: GLint, xoffset: GLint, width: GLsizei, format: GLenum, imageSize: GLsizei, bits: maybe *const void)
internal var ext_glCompressedMultiTexSubImage1DEXT: maybe extType_glCompressedMultiTexSubImage1DEXT
public func glCompressedMultiTexSubImage1DEXT(texunit: GLenum, target: GLenum, level: GLint, xoffset: GLint, width: GLsizei, format: GLenum, imageSize: GLsizei, bits: maybe *const void)
{
    let exfn_ = unwrap ext_glCompressedMultiTexSubImage1DEXT
    exfn_(texunit, target, level, xoffset, width, format, imageSize, bits)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glCompressedMultiTexSubImage2DEXT = func(texunit: GLenum, target: GLenum, level: GLint, xoffset: GLint, yoffset: GLint, width: GLsizei, height: GLsizei, format: GLenum, imageSize: GLsizei, bits: maybe *const void)
internal var ext_glCompressedMultiTexSubImage2DEXT: maybe extType_glCompressedMultiTexSubImage2DEXT
public func glCompressedMultiTexSubImage2DEXT(texunit: GLenum, target: GLenum, level: GLint, xoffset: GLint, yoffset: GLint, width: GLsizei, height: GLsizei, format: GLenum, imageSize: GLsizei, bits: maybe *const void)
{
    let exfn_ = unwrap ext_glCompressedMultiTexSubImage2DEXT
    exfn_(texunit, target, level, xoffset, yoffset, width, height, format, imageSize, bits)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glCompressedMultiTexSubImage3DEXT = func(texunit: GLenum, target: GLenum, level: GLint, xoffset: GLint, yoffset: GLint, zoffset: GLint, width: GLsizei, height: GLsizei, depth: GLsizei, format: GLenum, imageSize: GLsizei, bits: maybe *const void)
internal var ext_glCompressedMultiTexSubImage3DEXT: maybe extType_glCompressedMultiTexSubImage3DEXT
public func glCompressedMultiTexSubImage3DEXT(texunit: GLenum, target: GLenum, level: GLint, xoffset: GLint, yoffset: GLint, zoffset: GLint, width: GLsizei, height: GLsizei, depth: GLsizei, format: GLenum, imageSize: GLsizei, bits: maybe *const void)
{
    let exfn_ = unwrap ext_glCompressedMultiTexSubImage3DEXT
    exfn_(texunit, target, level, xoffset, yoffset, zoffset, width, height, depth, format, imageSize, bits)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glCompressedTextureImage1DEXT = func(texture: GLuint, target: GLenum, level: GLint, internalformat: GLenum, width: GLsizei, border: GLint, imageSize: GLsizei, bits: maybe *const void)
internal var ext_glCompressedTextureImage1DEXT: maybe extType_glCompressedTextureImage1DEXT
public func glCompressedTextureImage1DEXT(texture: GLuint, target: GLenum, level: GLint, internalformat: GLenum, width: GLsizei, border: GLint, imageSize: GLsizei, bits: maybe *const void)
{
    let exfn_ = unwrap ext_glCompressedTextureImage1DEXT
    exfn_(texture, target, level, internalformat, width, border, imageSize, bits)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glCompressedTextureImage2DEXT = func(texture: GLuint, target: GLenum, level: GLint, internalformat: GLenum, width: GLsizei, height: GLsizei, border: GLint, imageSize: GLsizei, bits: maybe *const void)
internal var ext_glCompressedTextureImage2DEXT: maybe extType_glCompressedTextureImage2DEXT
public func glCompressedTextureImage2DEXT(texture: GLuint, target: GLenum, level: GLint, internalformat: GLenum, width: GLsizei, height: GLsizei, border: GLint, imageSize: GLsizei, bits: maybe *const void)
{
    let exfn_ = unwrap ext_glCompressedTextureImage2DEXT
    exfn_(texture, target, level, internalformat, width, height, border, imageSize, bits)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glCompressedTextureImage3DEXT = func(texture: GLuint, target: GLenum, level: GLint, internalformat: GLenum, width: GLsizei, height: GLsizei, depth: GLsizei, border: GLint, imageSize: GLsizei, bits: maybe *const void)
internal var ext_glCompressedTextureImage3DEXT: maybe extType_glCompressedTextureImage3DEXT
public func glCompressedTextureImage3DEXT(texture: GLuint, target: GLenum, level: GLint, internalformat: GLenum, width: GLsizei, height: GLsizei, depth: GLsizei, border: GLint, imageSize: GLsizei, bits: maybe *const void)
{
    let exfn_ = unwrap ext_glCompressedTextureImage3DEXT
    exfn_(texture, target, level, internalformat, width, height, depth, border, imageSize, bits)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glCompressedTextureSubImage1DEXT = func(texture: GLuint, target: GLenum, level: GLint, xoffset: GLint, width: GLsizei, format: GLenum, imageSize: GLsizei, bits: maybe *const void)
internal var ext_glCompressedTextureSubImage1DEXT: maybe extType_glCompressedTextureSubImage1DEXT
public func glCompressedTextureSubImage1DEXT(texture: GLuint, target: GLenum, level: GLint, xoffset: GLint, width: GLsizei, format: GLenum, imageSize: GLsizei, bits: maybe *const void)
{
    let exfn_ = unwrap ext_glCompressedTextureSubImage1DEXT
    exfn_(texture, target, level, xoffset, width, format, imageSize, bits)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glCompressedTextureSubImage2DEXT = func(texture: GLuint, target: GLenum, level: GLint, xoffset: GLint, yoffset: GLint, width: GLsizei, height: GLsizei, format: GLenum, imageSize: GLsizei, bits: maybe *const void)
internal var ext_glCompressedTextureSubImage2DEXT: maybe extType_glCompressedTextureSubImage2DEXT
public func glCompressedTextureSubImage2DEXT(texture: GLuint, target: GLenum, level: GLint, xoffset: GLint, yoffset: GLint, width: GLsizei, height: GLsizei, format: GLenum, imageSize: GLsizei, bits: maybe *const void)
{
    let exfn_ = unwrap ext_glCompressedTextureSubImage2DEXT
    exfn_(texture, target, level, xoffset, yoffset, width, height, format, imageSize, bits)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glCompressedTextureSubImage3DEXT = func(texture: GLuint, target: GLenum, level: GLint, xoffset: GLint, yoffset: GLint, zoffset: GLint, width: GLsizei, height: GLsizei, depth: GLsizei, format: GLenum, imageSize: GLsizei, bits: maybe *const void)
internal var ext_glCompressedTextureSubImage3DEXT: maybe extType_glCompressedTextureSubImage3DEXT
public func glCompressedTextureSubImage3DEXT(texture: GLuint, target: GLenum, level: GLint, xoffset: GLint, yoffset: GLint, zoffset: GLint, width: GLsizei, height: GLsizei, depth: GLsizei, format: GLenum, imageSize: GLsizei, bits: maybe *const void)
{
    let exfn_ = unwrap ext_glCompressedTextureSubImage3DEXT
    exfn_(texture, target, level, xoffset, yoffset, zoffset, width, height, depth, format, imageSize, bits)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glCopyMultiTexImage1DEXT = func(texunit: GLenum, target: GLenum, level: GLint, internalformat: GLenum, x: GLint, y: GLint, width: GLsizei, border: GLint)
internal var ext_glCopyMultiTexImage1DEXT: maybe extType_glCopyMultiTexImage1DEXT
public func glCopyMultiTexImage1DEXT(texunit: GLenum, target: GLenum, level: GLint, internalformat: GLenum, x: GLint, y: GLint, width: GLsizei, border: GLint)
{
    let exfn_ = unwrap ext_glCopyMultiTexImage1DEXT
    exfn_(texunit, target, level, internalformat, x, y, width, border)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glCopyMultiTexImage2DEXT = func(texunit: GLenum, target: GLenum, level: GLint, internalformat: GLenum, x: GLint, y: GLint, width: GLsizei, height: GLsizei, border: GLint)
internal var ext_glCopyMultiTexImage2DEXT: maybe extType_glCopyMultiTexImage2DEXT
public func glCopyMultiTexImage2DEXT(texunit: GLenum, target: GLenum, level: GLint, internalformat: GLenum, x: GLint, y: GLint, width: GLsizei, height: GLsizei, border: GLint)
{
    let exfn_ = unwrap ext_glCopyMultiTexImage2DEXT
    exfn_(texunit, target, level, internalformat, x, y, width, height, border)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glCopyMultiTexSubImage1DEXT = func(texunit: GLenum, target: GLenum, level: GLint, xoffset: GLint, x: GLint, y: GLint, width: GLsizei)
internal var ext_glCopyMultiTexSubImage1DEXT: maybe extType_glCopyMultiTexSubImage1DEXT
public func glCopyMultiTexSubImage1DEXT(texunit: GLenum, target: GLenum, level: GLint, xoffset: GLint, x: GLint, y: GLint, width: GLsizei)
{
    let exfn_ = unwrap ext_glCopyMultiTexSubImage1DEXT
    exfn_(texunit, target, level, xoffset, x, y, width)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glCopyMultiTexSubImage2DEXT = func(texunit: GLenum, target: GLenum, level: GLint, xoffset: GLint, yoffset: GLint, x: GLint, y: GLint, width: GLsizei, height: GLsizei)
internal var ext_glCopyMultiTexSubImage2DEXT: maybe extType_glCopyMultiTexSubImage2DEXT
public func glCopyMultiTexSubImage2DEXT(texunit: GLenum, target: GLenum, level: GLint, xoffset: GLint, yoffset: GLint, x: GLint, y: GLint, width: GLsizei, height: GLsizei)
{
    let exfn_ = unwrap ext_glCopyMultiTexSubImage2DEXT
    exfn_(texunit, target, level, xoffset, yoffset, x, y, width, height)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glCopyMultiTexSubImage3DEXT = func(texunit: GLenum, target: GLenum, level: GLint, xoffset: GLint, yoffset: GLint, zoffset: GLint, x: GLint, y: GLint, width: GLsizei, height: GLsizei)
internal var ext_glCopyMultiTexSubImage3DEXT: maybe extType_glCopyMultiTexSubImage3DEXT
public func glCopyMultiTexSubImage3DEXT(texunit: GLenum, target: GLenum, level: GLint, xoffset: GLint, yoffset: GLint, zoffset: GLint, x: GLint, y: GLint, width: GLsizei, height: GLsizei)
{
    let exfn_ = unwrap ext_glCopyMultiTexSubImage3DEXT
    exfn_(texunit, target, level, xoffset, yoffset, zoffset, x, y, width, height)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glCopyTextureImage1DEXT = func(texture: GLuint, target: GLenum, level: GLint, internalformat: GLenum, x: GLint, y: GLint, width: GLsizei, border: GLint)
internal var ext_glCopyTextureImage1DEXT: maybe extType_glCopyTextureImage1DEXT
public func glCopyTextureImage1DEXT(texture: GLuint, target: GLenum, level: GLint, internalformat: GLenum, x: GLint, y: GLint, width: GLsizei, border: GLint)
{
    let exfn_ = unwrap ext_glCopyTextureImage1DEXT
    exfn_(texture, target, level, internalformat, x, y, width, border)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glCopyTextureImage2DEXT = func(texture: GLuint, target: GLenum, level: GLint, internalformat: GLenum, x: GLint, y: GLint, width: GLsizei, height: GLsizei, border: GLint)
internal var ext_glCopyTextureImage2DEXT: maybe extType_glCopyTextureImage2DEXT
public func glCopyTextureImage2DEXT(texture: GLuint, target: GLenum, level: GLint, internalformat: GLenum, x: GLint, y: GLint, width: GLsizei, height: GLsizei, border: GLint)
{
    let exfn_ = unwrap ext_glCopyTextureImage2DEXT
    exfn_(texture, target, level, internalformat, x, y, width, height, border)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glCopyTextureSubImage1DEXT = func(texture: GLuint, target: GLenum, level: GLint, xoffset: GLint, x: GLint, y: GLint, width: GLsizei)
internal var ext_glCopyTextureSubImage1DEXT: maybe extType_glCopyTextureSubImage1DEXT
public func glCopyTextureSubImage1DEXT(texture: GLuint, target: GLenum, level: GLint, xoffset: GLint, x: GLint, y: GLint, width: GLsizei)
{
    let exfn_ = unwrap ext_glCopyTextureSubImage1DEXT
    exfn_(texture, target, level, xoffset, x, y, width)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glCopyTextureSubImage2DEXT = func(texture: GLuint, target: GLenum, level: GLint, xoffset: GLint, yoffset: GLint, x: GLint, y: GLint, width: GLsizei, height: GLsizei)
internal var ext_glCopyTextureSubImage2DEXT: maybe extType_glCopyTextureSubImage2DEXT
public func glCopyTextureSubImage2DEXT(texture: GLuint, target: GLenum, level: GLint, xoffset: GLint, yoffset: GLint, x: GLint, y: GLint, width: GLsizei, height: GLsizei)
{
    let exfn_ = unwrap ext_glCopyTextureSubImage2DEXT
    exfn_(texture, target, level, xoffset, yoffset, x, y, width, height)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glCopyTextureSubImage3DEXT = func(texture: GLuint, target: GLenum, level: GLint, xoffset: GLint, yoffset: GLint, zoffset: GLint, x: GLint, y: GLint, width: GLsizei, height: GLsizei)
internal var ext_glCopyTextureSubImage3DEXT: maybe extType_glCopyTextureSubImage3DEXT
public func glCopyTextureSubImage3DEXT(texture: GLuint, target: GLenum, level: GLint, xoffset: GLint, yoffset: GLint, zoffset: GLint, x: GLint, y: GLint, width: GLsizei, height: GLsizei)
{
    let exfn_ = unwrap ext_glCopyTextureSubImage3DEXT
    exfn_(texture, target, level, xoffset, yoffset, zoffset, x, y, width, height)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glDisableClientStateIndexedEXT = func(array: GLenum, index: GLuint)
internal var ext_glDisableClientStateIndexedEXT: maybe extType_glDisableClientStateIndexedEXT
public func glDisableClientStateIndexedEXT(array: GLenum, index: GLuint)
{
    let exfn_ = unwrap ext_glDisableClientStateIndexedEXT
    exfn_(array, index)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glDisableClientStateiEXT = func(array: GLenum, index: GLuint)
internal var ext_glDisableClientStateiEXT: maybe extType_glDisableClientStateiEXT
public func glDisableClientStateiEXT(array: GLenum, index: GLuint)
{
    let exfn_ = unwrap ext_glDisableClientStateiEXT
    exfn_(array, index)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glDisableIndexedEXT = func(target: GLenum, index: GLuint)
internal var ext_glDisableIndexedEXT: maybe extType_glDisableIndexedEXT
public func glDisableIndexedEXT(target: GLenum, index: GLuint)
{
    let exfn_ = unwrap ext_glDisableIndexedEXT
    exfn_(target, index)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glDisableVertexArrayAttribEXT = func(vaobj: GLuint, index: GLuint)
internal var ext_glDisableVertexArrayAttribEXT: maybe extType_glDisableVertexArrayAttribEXT
public func glDisableVertexArrayAttribEXT(vaobj: GLuint, index: GLuint)
{
    let exfn_ = unwrap ext_glDisableVertexArrayAttribEXT
    exfn_(vaobj, index)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glDisableVertexArrayEXT = func(vaobj: GLuint, array: GLenum)
internal var ext_glDisableVertexArrayEXT: maybe extType_glDisableVertexArrayEXT
public func glDisableVertexArrayEXT(vaobj: GLuint, array: GLenum)
{
    let exfn_ = unwrap ext_glDisableVertexArrayEXT
    exfn_(vaobj, array)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glEnableClientStateIndexedEXT = func(array: GLenum, index: GLuint)
internal var ext_glEnableClientStateIndexedEXT: maybe extType_glEnableClientStateIndexedEXT
public func glEnableClientStateIndexedEXT(array: GLenum, index: GLuint)
{
    let exfn_ = unwrap ext_glEnableClientStateIndexedEXT
    exfn_(array, index)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glEnableClientStateiEXT = func(array: GLenum, index: GLuint)
internal var ext_glEnableClientStateiEXT: maybe extType_glEnableClientStateiEXT
public func glEnableClientStateiEXT(array: GLenum, index: GLuint)
{
    let exfn_ = unwrap ext_glEnableClientStateiEXT
    exfn_(array, index)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glEnableIndexedEXT = func(target: GLenum, index: GLuint)
internal var ext_glEnableIndexedEXT: maybe extType_glEnableIndexedEXT
public func glEnableIndexedEXT(target: GLenum, index: GLuint)
{
    let exfn_ = unwrap ext_glEnableIndexedEXT
    exfn_(target, index)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glEnableVertexArrayAttribEXT = func(vaobj: GLuint, index: GLuint)
internal var ext_glEnableVertexArrayAttribEXT: maybe extType_glEnableVertexArrayAttribEXT
public func glEnableVertexArrayAttribEXT(vaobj: GLuint, index: GLuint)
{
    let exfn_ = unwrap ext_glEnableVertexArrayAttribEXT
    exfn_(vaobj, index)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glEnableVertexArrayEXT = func(vaobj: GLuint, array: GLenum)
internal var ext_glEnableVertexArrayEXT: maybe extType_glEnableVertexArrayEXT
public func glEnableVertexArrayEXT(vaobj: GLuint, array: GLenum)
{
    let exfn_ = unwrap ext_glEnableVertexArrayEXT
    exfn_(vaobj, array)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glFlushMappedNamedBufferRangeEXT = func(buffer: GLuint, offset: GLintptr, length: GLsizeiptr)->maybe *void
internal var ext_glFlushMappedNamedBufferRangeEXT: maybe extType_glFlushMappedNamedBufferRangeEXT
public func glFlushMappedNamedBufferRangeEXT(buffer: GLuint, offset: GLintptr, length: GLsizeiptr)->maybe *void
{
    let exfn_ = unwrap ext_glFlushMappedNamedBufferRangeEXT
    return exfn_(buffer, offset, length)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glFramebufferDrawBufferEXT = func(framebuffer: GLuint, mode: GLenum)
internal var ext_glFramebufferDrawBufferEXT: maybe extType_glFramebufferDrawBufferEXT
public func glFramebufferDrawBufferEXT(framebuffer: GLuint, mode: GLenum)
{
    let exfn_ = unwrap ext_glFramebufferDrawBufferEXT
    exfn_(framebuffer, mode)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glFramebufferDrawBuffersEXT = func(framebuffer: GLuint, n: GLsizei, bufs: maybe *const GLenum)
internal var ext_glFramebufferDrawBuffersEXT: maybe extType_glFramebufferDrawBuffersEXT
public func glFramebufferDrawBuffersEXT(framebuffer: GLuint, n: GLsizei, bufs: maybe *const GLenum)
{
    let exfn_ = unwrap ext_glFramebufferDrawBuffersEXT
    exfn_(framebuffer, n, bufs)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glFramebufferReadBufferEXT = func(framebuffer: GLuint, mode: GLenum)
internal var ext_glFramebufferReadBufferEXT: maybe extType_glFramebufferReadBufferEXT
public func glFramebufferReadBufferEXT(framebuffer: GLuint, mode: GLenum)
{
    let exfn_ = unwrap ext_glFramebufferReadBufferEXT
    exfn_(framebuffer, mode)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGenerateMultiTexMipmapEXT = func(texunit: GLenum, target: GLenum)
internal var ext_glGenerateMultiTexMipmapEXT: maybe extType_glGenerateMultiTexMipmapEXT
public func glGenerateMultiTexMipmapEXT(texunit: GLenum, target: GLenum)
{
    let exfn_ = unwrap ext_glGenerateMultiTexMipmapEXT
    exfn_(texunit, target)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGenerateTextureMipmapEXT = func(texture: GLuint, target: GLenum)
internal var ext_glGenerateTextureMipmapEXT: maybe extType_glGenerateTextureMipmapEXT
public func glGenerateTextureMipmapEXT(texture: GLuint, target: GLenum)
{
    let exfn_ = unwrap ext_glGenerateTextureMipmapEXT
    exfn_(texture, target)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetBooleanIndexedvEXT = func(target: GLenum, index: GLuint, data: maybe *GLboolean)
internal var ext_glGetBooleanIndexedvEXT: maybe extType_glGetBooleanIndexedvEXT
public func glGetBooleanIndexedvEXT(target: GLenum, index: GLuint, data: maybe *GLboolean)
{
    let exfn_ = unwrap ext_glGetBooleanIndexedvEXT
    exfn_(target, index, data)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetCompressedMultiTexImageEXT = func(texunit: GLenum, target: GLenum, lod: GLint, img: maybe *void)
internal var ext_glGetCompressedMultiTexImageEXT: maybe extType_glGetCompressedMultiTexImageEXT
public func glGetCompressedMultiTexImageEXT(texunit: GLenum, target: GLenum, lod: GLint, img: maybe *void)
{
    let exfn_ = unwrap ext_glGetCompressedMultiTexImageEXT
    exfn_(texunit, target, lod, img)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetCompressedTextureImageEXT = func(texture: GLuint, target: GLenum, lod: GLint, img: maybe *void)
internal var ext_glGetCompressedTextureImageEXT: maybe extType_glGetCompressedTextureImageEXT
public func glGetCompressedTextureImageEXT(texture: GLuint, target: GLenum, lod: GLint, img: maybe *void)
{
    let exfn_ = unwrap ext_glGetCompressedTextureImageEXT
    exfn_(texture, target, lod, img)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetDoubleIndexedvEXT = func(target: GLenum, index: GLuint, data: maybe *GLdouble)
internal var ext_glGetDoubleIndexedvEXT: maybe extType_glGetDoubleIndexedvEXT
public func glGetDoubleIndexedvEXT(target: GLenum, index: GLuint, data: maybe *GLdouble)
{
    let exfn_ = unwrap ext_glGetDoubleIndexedvEXT
    exfn_(target, index, data)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetDoublei_vEXT = func(pname: GLenum, index: GLuint, params: maybe *GLdouble)
internal var ext_glGetDoublei_vEXT: maybe extType_glGetDoublei_vEXT
public func glGetDoublei_vEXT(pname: GLenum, index: GLuint, params: maybe *GLdouble)
{
    let exfn_ = unwrap ext_glGetDoublei_vEXT
    exfn_(pname, index, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetFloatIndexedvEXT = func(target: GLenum, index: GLuint, data: maybe *GLfloat)
internal var ext_glGetFloatIndexedvEXT: maybe extType_glGetFloatIndexedvEXT
public func glGetFloatIndexedvEXT(target: GLenum, index: GLuint, data: maybe *GLfloat)
{
    let exfn_ = unwrap ext_glGetFloatIndexedvEXT
    exfn_(target, index, data)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetFloati_vEXT = func(pname: GLenum, index: GLuint, params: maybe *GLfloat)
internal var ext_glGetFloati_vEXT: maybe extType_glGetFloati_vEXT
public func glGetFloati_vEXT(pname: GLenum, index: GLuint, params: maybe *GLfloat)
{
    let exfn_ = unwrap ext_glGetFloati_vEXT
    exfn_(pname, index, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetFramebufferParameterivEXT = func(framebuffer: GLuint, pname: GLenum, params: maybe *GLint)
internal var ext_glGetFramebufferParameterivEXT: maybe extType_glGetFramebufferParameterivEXT
public func glGetFramebufferParameterivEXT(framebuffer: GLuint, pname: GLenum, params: maybe *GLint)
{
    let exfn_ = unwrap ext_glGetFramebufferParameterivEXT
    exfn_(framebuffer, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetIntegerIndexedvEXT = func(target: GLenum, index: GLuint, data: maybe *GLint)
internal var ext_glGetIntegerIndexedvEXT: maybe extType_glGetIntegerIndexedvEXT
public func glGetIntegerIndexedvEXT(target: GLenum, index: GLuint, data: maybe *GLint)
{
    let exfn_ = unwrap ext_glGetIntegerIndexedvEXT
    exfn_(target, index, data)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetMultiTexEnvfvEXT = func(texunit: GLenum, target: GLenum, pname: GLenum, params: maybe *GLfloat)
internal var ext_glGetMultiTexEnvfvEXT: maybe extType_glGetMultiTexEnvfvEXT
public func glGetMultiTexEnvfvEXT(texunit: GLenum, target: GLenum, pname: GLenum, params: maybe *GLfloat)
{
    let exfn_ = unwrap ext_glGetMultiTexEnvfvEXT
    exfn_(texunit, target, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetMultiTexEnvivEXT = func(texunit: GLenum, target: GLenum, pname: GLenum, params: maybe *GLint)
internal var ext_glGetMultiTexEnvivEXT: maybe extType_glGetMultiTexEnvivEXT
public func glGetMultiTexEnvivEXT(texunit: GLenum, target: GLenum, pname: GLenum, params: maybe *GLint)
{
    let exfn_ = unwrap ext_glGetMultiTexEnvivEXT
    exfn_(texunit, target, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetMultiTexGendvEXT = func(texunit: GLenum, coord: GLenum, pname: GLenum, params: maybe *GLdouble)
internal var ext_glGetMultiTexGendvEXT: maybe extType_glGetMultiTexGendvEXT
public func glGetMultiTexGendvEXT(texunit: GLenum, coord: GLenum, pname: GLenum, params: maybe *GLdouble)
{
    let exfn_ = unwrap ext_glGetMultiTexGendvEXT
    exfn_(texunit, coord, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetMultiTexGenfvEXT = func(texunit: GLenum, coord: GLenum, pname: GLenum, params: maybe *GLfloat)
internal var ext_glGetMultiTexGenfvEXT: maybe extType_glGetMultiTexGenfvEXT
public func glGetMultiTexGenfvEXT(texunit: GLenum, coord: GLenum, pname: GLenum, params: maybe *GLfloat)
{
    let exfn_ = unwrap ext_glGetMultiTexGenfvEXT
    exfn_(texunit, coord, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetMultiTexGenivEXT = func(texunit: GLenum, coord: GLenum, pname: GLenum, params: maybe *GLint)
internal var ext_glGetMultiTexGenivEXT: maybe extType_glGetMultiTexGenivEXT
public func glGetMultiTexGenivEXT(texunit: GLenum, coord: GLenum, pname: GLenum, params: maybe *GLint)
{
    let exfn_ = unwrap ext_glGetMultiTexGenivEXT
    exfn_(texunit, coord, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetMultiTexImageEXT = func(texunit: GLenum, target: GLenum, level: GLint, format: GLenum, type: GLenum, pixels: maybe *void)
internal var ext_glGetMultiTexImageEXT: maybe extType_glGetMultiTexImageEXT
public func glGetMultiTexImageEXT(texunit: GLenum, target: GLenum, level: GLint, format: GLenum, type: GLenum, pixels: maybe *void)
{
    let exfn_ = unwrap ext_glGetMultiTexImageEXT
    exfn_(texunit, target, level, format, type, pixels)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetMultiTexLevelParameterfvEXT = func(texunit: GLenum, target: GLenum, level: GLint, pname: GLenum, params: maybe *GLfloat)
internal var ext_glGetMultiTexLevelParameterfvEXT: maybe extType_glGetMultiTexLevelParameterfvEXT
public func glGetMultiTexLevelParameterfvEXT(texunit: GLenum, target: GLenum, level: GLint, pname: GLenum, params: maybe *GLfloat)
{
    let exfn_ = unwrap ext_glGetMultiTexLevelParameterfvEXT
    exfn_(texunit, target, level, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetMultiTexLevelParameterivEXT = func(texunit: GLenum, target: GLenum, level: GLint, pname: GLenum, params: maybe *GLint)
internal var ext_glGetMultiTexLevelParameterivEXT: maybe extType_glGetMultiTexLevelParameterivEXT
public func glGetMultiTexLevelParameterivEXT(texunit: GLenum, target: GLenum, level: GLint, pname: GLenum, params: maybe *GLint)
{
    let exfn_ = unwrap ext_glGetMultiTexLevelParameterivEXT
    exfn_(texunit, target, level, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetMultiTexParameterIivEXT = func(texunit: GLenum, target: GLenum, pname: GLenum, params: maybe *GLint)
internal var ext_glGetMultiTexParameterIivEXT: maybe extType_glGetMultiTexParameterIivEXT
public func glGetMultiTexParameterIivEXT(texunit: GLenum, target: GLenum, pname: GLenum, params: maybe *GLint)
{
    let exfn_ = unwrap ext_glGetMultiTexParameterIivEXT
    exfn_(texunit, target, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetMultiTexParameterIuivEXT = func(texunit: GLenum, target: GLenum, pname: GLenum, params: maybe *GLuint)
internal var ext_glGetMultiTexParameterIuivEXT: maybe extType_glGetMultiTexParameterIuivEXT
public func glGetMultiTexParameterIuivEXT(texunit: GLenum, target: GLenum, pname: GLenum, params: maybe *GLuint)
{
    let exfn_ = unwrap ext_glGetMultiTexParameterIuivEXT
    exfn_(texunit, target, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetMultiTexParameterfvEXT = func(texunit: GLenum, target: GLenum, pname: GLenum, params: maybe *GLfloat)
internal var ext_glGetMultiTexParameterfvEXT: maybe extType_glGetMultiTexParameterfvEXT
public func glGetMultiTexParameterfvEXT(texunit: GLenum, target: GLenum, pname: GLenum, params: maybe *GLfloat)
{
    let exfn_ = unwrap ext_glGetMultiTexParameterfvEXT
    exfn_(texunit, target, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetMultiTexParameterivEXT = func(texunit: GLenum, target: GLenum, pname: GLenum, params: maybe *GLint)
internal var ext_glGetMultiTexParameterivEXT: maybe extType_glGetMultiTexParameterivEXT
public func glGetMultiTexParameterivEXT(texunit: GLenum, target: GLenum, pname: GLenum, params: maybe *GLint)
{
    let exfn_ = unwrap ext_glGetMultiTexParameterivEXT
    exfn_(texunit, target, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetNamedBufferParameterivEXT = func(buffer: GLuint, pname: GLenum, params: maybe *GLint)
internal var ext_glGetNamedBufferParameterivEXT: maybe extType_glGetNamedBufferParameterivEXT
public func glGetNamedBufferParameterivEXT(buffer: GLuint, pname: GLenum, params: maybe *GLint)
{
    let exfn_ = unwrap ext_glGetNamedBufferParameterivEXT
    exfn_(buffer, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetNamedBufferPointervEXT = func(buffer: GLuint, pname: GLenum, params: maybe *maybe *void)
internal var ext_glGetNamedBufferPointervEXT: maybe extType_glGetNamedBufferPointervEXT
public func glGetNamedBufferPointervEXT(buffer: GLuint, pname: GLenum, params: maybe *maybe *void)
{
    let exfn_ = unwrap ext_glGetNamedBufferPointervEXT
    exfn_(buffer, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetNamedBufferSubDataEXT = func(buffer: GLuint, offset: GLintptr, size: GLsizeiptr, data: maybe *void)
internal var ext_glGetNamedBufferSubDataEXT: maybe extType_glGetNamedBufferSubDataEXT
public func glGetNamedBufferSubDataEXT(buffer: GLuint, offset: GLintptr, size: GLsizeiptr, data: maybe *void)
{
    let exfn_ = unwrap ext_glGetNamedBufferSubDataEXT
    exfn_(buffer, offset, size, data)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetNamedFramebufferAttachmentParameterivEXT = func(framebuffer: GLuint, attachment: GLenum, pname: GLenum, params: maybe *GLint)
internal var ext_glGetNamedFramebufferAttachmentParameterivEXT: maybe extType_glGetNamedFramebufferAttachmentParameterivEXT
public func glGetNamedFramebufferAttachmentParameterivEXT(framebuffer: GLuint, attachment: GLenum, pname: GLenum, params: maybe *GLint)
{
    let exfn_ = unwrap ext_glGetNamedFramebufferAttachmentParameterivEXT
    exfn_(framebuffer, attachment, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetNamedProgramLocalParameterIivEXT = func(program: GLuint, target: GLenum, index: GLuint, params: maybe *GLint)
internal var ext_glGetNamedProgramLocalParameterIivEXT: maybe extType_glGetNamedProgramLocalParameterIivEXT
public func glGetNamedProgramLocalParameterIivEXT(program: GLuint, target: GLenum, index: GLuint, params: maybe *GLint)
{
    let exfn_ = unwrap ext_glGetNamedProgramLocalParameterIivEXT
    exfn_(program, target, index, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetNamedProgramLocalParameterIuivEXT = func(program: GLuint, target: GLenum, index: GLuint, params: maybe *GLuint)
internal var ext_glGetNamedProgramLocalParameterIuivEXT: maybe extType_glGetNamedProgramLocalParameterIuivEXT
public func glGetNamedProgramLocalParameterIuivEXT(program: GLuint, target: GLenum, index: GLuint, params: maybe *GLuint)
{
    let exfn_ = unwrap ext_glGetNamedProgramLocalParameterIuivEXT
    exfn_(program, target, index, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetNamedProgramLocalParameterdvEXT = func(program: GLuint, target: GLenum, index: GLuint, params: maybe *GLdouble)
internal var ext_glGetNamedProgramLocalParameterdvEXT: maybe extType_glGetNamedProgramLocalParameterdvEXT
public func glGetNamedProgramLocalParameterdvEXT(program: GLuint, target: GLenum, index: GLuint, params: maybe *GLdouble)
{
    let exfn_ = unwrap ext_glGetNamedProgramLocalParameterdvEXT
    exfn_(program, target, index, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetNamedProgramLocalParameterfvEXT = func(program: GLuint, target: GLenum, index: GLuint, params: maybe *GLfloat)
internal var ext_glGetNamedProgramLocalParameterfvEXT: maybe extType_glGetNamedProgramLocalParameterfvEXT
public func glGetNamedProgramLocalParameterfvEXT(program: GLuint, target: GLenum, index: GLuint, params: maybe *GLfloat)
{
    let exfn_ = unwrap ext_glGetNamedProgramLocalParameterfvEXT
    exfn_(program, target, index, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetNamedProgramStringEXT = func(program: GLuint, target: GLenum, pname: GLenum, stringValue: maybe *void)
internal var ext_glGetNamedProgramStringEXT: maybe extType_glGetNamedProgramStringEXT
public func glGetNamedProgramStringEXT(program: GLuint, target: GLenum, pname: GLenum, stringValue: maybe *void)
{
    let exfn_ = unwrap ext_glGetNamedProgramStringEXT
    exfn_(program, target, pname, stringValue)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetNamedProgramivEXT = func(program: GLuint, target: GLenum, pname: GLenum, params: maybe *GLint)
internal var ext_glGetNamedProgramivEXT: maybe extType_glGetNamedProgramivEXT
public func glGetNamedProgramivEXT(program: GLuint, target: GLenum, pname: GLenum, params: maybe *GLint)
{
    let exfn_ = unwrap ext_glGetNamedProgramivEXT
    exfn_(program, target, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetNamedRenderbufferParameterivEXT = func(renderbuffer: GLuint, pname: GLenum, params: maybe *GLint)
internal var ext_glGetNamedRenderbufferParameterivEXT: maybe extType_glGetNamedRenderbufferParameterivEXT
public func glGetNamedRenderbufferParameterivEXT(renderbuffer: GLuint, pname: GLenum, params: maybe *GLint)
{
    let exfn_ = unwrap ext_glGetNamedRenderbufferParameterivEXT
    exfn_(renderbuffer, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetPointerIndexedvEXT = func(target: GLenum, index: GLuint, data: maybe *maybe *void)
internal var ext_glGetPointerIndexedvEXT: maybe extType_glGetPointerIndexedvEXT
public func glGetPointerIndexedvEXT(target: GLenum, index: GLuint, data: maybe *maybe *void)
{
    let exfn_ = unwrap ext_glGetPointerIndexedvEXT
    exfn_(target, index, data)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetPointeri_vEXT = func(pname: GLenum, index: GLuint, params: maybe *maybe *void)
internal var ext_glGetPointeri_vEXT: maybe extType_glGetPointeri_vEXT
public func glGetPointeri_vEXT(pname: GLenum, index: GLuint, params: maybe *maybe *void)
{
    let exfn_ = unwrap ext_glGetPointeri_vEXT
    exfn_(pname, index, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetTextureImageEXT = func(texture: GLuint, target: GLenum, level: GLint, format: GLenum, type: GLenum, pixels: maybe *void)
internal var ext_glGetTextureImageEXT: maybe extType_glGetTextureImageEXT
public func glGetTextureImageEXT(texture: GLuint, target: GLenum, level: GLint, format: GLenum, type: GLenum, pixels: maybe *void)
{
    let exfn_ = unwrap ext_glGetTextureImageEXT
    exfn_(texture, target, level, format, type, pixels)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetTextureLevelParameterfvEXT = func(texture: GLuint, target: GLenum, level: GLint, pname: GLenum, params: maybe *GLfloat)
internal var ext_glGetTextureLevelParameterfvEXT: maybe extType_glGetTextureLevelParameterfvEXT
public func glGetTextureLevelParameterfvEXT(texture: GLuint, target: GLenum, level: GLint, pname: GLenum, params: maybe *GLfloat)
{
    let exfn_ = unwrap ext_glGetTextureLevelParameterfvEXT
    exfn_(texture, target, level, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetTextureLevelParameterivEXT = func(texture: GLuint, target: GLenum, level: GLint, pname: GLenum, params: maybe *GLint)
internal var ext_glGetTextureLevelParameterivEXT: maybe extType_glGetTextureLevelParameterivEXT
public func glGetTextureLevelParameterivEXT(texture: GLuint, target: GLenum, level: GLint, pname: GLenum, params: maybe *GLint)
{
    let exfn_ = unwrap ext_glGetTextureLevelParameterivEXT
    exfn_(texture, target, level, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetTextureParameterIivEXT = func(texture: GLuint, target: GLenum, pname: GLenum, params: maybe *GLint)
internal var ext_glGetTextureParameterIivEXT: maybe extType_glGetTextureParameterIivEXT
public func glGetTextureParameterIivEXT(texture: GLuint, target: GLenum, pname: GLenum, params: maybe *GLint)
{
    let exfn_ = unwrap ext_glGetTextureParameterIivEXT
    exfn_(texture, target, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetTextureParameterIuivEXT = func(texture: GLuint, target: GLenum, pname: GLenum, params: maybe *GLuint)
internal var ext_glGetTextureParameterIuivEXT: maybe extType_glGetTextureParameterIuivEXT
public func glGetTextureParameterIuivEXT(texture: GLuint, target: GLenum, pname: GLenum, params: maybe *GLuint)
{
    let exfn_ = unwrap ext_glGetTextureParameterIuivEXT
    exfn_(texture, target, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetTextureParameterfvEXT = func(texture: GLuint, target: GLenum, pname: GLenum, params: maybe *GLfloat)
internal var ext_glGetTextureParameterfvEXT: maybe extType_glGetTextureParameterfvEXT
public func glGetTextureParameterfvEXT(texture: GLuint, target: GLenum, pname: GLenum, params: maybe *GLfloat)
{
    let exfn_ = unwrap ext_glGetTextureParameterfvEXT
    exfn_(texture, target, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetTextureParameterivEXT = func(texture: GLuint, target: GLenum, pname: GLenum, params: maybe *GLint)
internal var ext_glGetTextureParameterivEXT: maybe extType_glGetTextureParameterivEXT
public func glGetTextureParameterivEXT(texture: GLuint, target: GLenum, pname: GLenum, params: maybe *GLint)
{
    let exfn_ = unwrap ext_glGetTextureParameterivEXT
    exfn_(texture, target, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetVertexArrayIntegeri_vEXT = func(vaobj: GLuint, index: GLuint, pname: GLenum, param: maybe *GLint)
internal var ext_glGetVertexArrayIntegeri_vEXT: maybe extType_glGetVertexArrayIntegeri_vEXT
public func glGetVertexArrayIntegeri_vEXT(vaobj: GLuint, index: GLuint, pname: GLenum, param: maybe *GLint)
{
    let exfn_ = unwrap ext_glGetVertexArrayIntegeri_vEXT
    exfn_(vaobj, index, pname, param)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetVertexArrayIntegervEXT = func(vaobj: GLuint, pname: GLenum, param: maybe *GLint)
internal var ext_glGetVertexArrayIntegervEXT: maybe extType_glGetVertexArrayIntegervEXT
public func glGetVertexArrayIntegervEXT(vaobj: GLuint, pname: GLenum, param: maybe *GLint)
{
    let exfn_ = unwrap ext_glGetVertexArrayIntegervEXT
    exfn_(vaobj, pname, param)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetVertexArrayPointeri_vEXT = func(vaobj: GLuint, index: GLuint, pname: GLenum, param: maybe *maybe *void)
internal var ext_glGetVertexArrayPointeri_vEXT: maybe extType_glGetVertexArrayPointeri_vEXT
public func glGetVertexArrayPointeri_vEXT(vaobj: GLuint, index: GLuint, pname: GLenum, param: maybe *maybe *void)
{
    let exfn_ = unwrap ext_glGetVertexArrayPointeri_vEXT
    exfn_(vaobj, index, pname, param)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetVertexArrayPointervEXT = func(vaobj: GLuint, pname: GLenum, param: maybe *maybe *void)
internal var ext_glGetVertexArrayPointervEXT: maybe extType_glGetVertexArrayPointervEXT
public func glGetVertexArrayPointervEXT(vaobj: GLuint, pname: GLenum, param: maybe *maybe *void)
{
    let exfn_ = unwrap ext_glGetVertexArrayPointervEXT
    exfn_(vaobj, pname, param)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glIsEnabledIndexedEXT = func(target: GLenum, index: GLuint)->GLboolean
internal var ext_glIsEnabledIndexedEXT: maybe extType_glIsEnabledIndexedEXT
public func glIsEnabledIndexedEXT(target: GLenum, index: GLuint)->GLboolean
{
    let exfn_ = unwrap ext_glIsEnabledIndexedEXT
    return exfn_(target, index)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMatrixFrustumEXT = func(mode: GLenum, left: GLdouble, right: GLdouble, bottom: GLdouble, top: GLdouble, zNear: GLdouble, zFar: GLdouble)
internal var ext_glMatrixFrustumEXT: maybe extType_glMatrixFrustumEXT
public func glMatrixFrustumEXT(mode: GLenum, left: GLdouble, right: GLdouble, bottom: GLdouble, top: GLdouble, zNear: GLdouble, zFar: GLdouble)
{
    let exfn_ = unwrap ext_glMatrixFrustumEXT
    exfn_(mode, left, right, bottom, top, zNear, zFar)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMatrixLoadIdentityEXT = func(mode: GLenum)
internal var ext_glMatrixLoadIdentityEXT: maybe extType_glMatrixLoadIdentityEXT
public func glMatrixLoadIdentityEXT(mode: GLenum)
{
    let exfn_ = unwrap ext_glMatrixLoadIdentityEXT
    exfn_(mode)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMatrixLoadTransposedEXT = func(mode: GLenum, m: maybe *const GLdouble)
internal var ext_glMatrixLoadTransposedEXT: maybe extType_glMatrixLoadTransposedEXT
public func glMatrixLoadTransposedEXT(mode: GLenum, m: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glMatrixLoadTransposedEXT
    exfn_(mode, m)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMatrixLoadTransposefEXT = func(mode: GLenum, m: maybe *const GLfloat)
internal var ext_glMatrixLoadTransposefEXT: maybe extType_glMatrixLoadTransposefEXT
public func glMatrixLoadTransposefEXT(mode: GLenum, m: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glMatrixLoadTransposefEXT
    exfn_(mode, m)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMatrixLoaddEXT = func(mode: GLenum, m: maybe *const GLdouble)
internal var ext_glMatrixLoaddEXT: maybe extType_glMatrixLoaddEXT
public func glMatrixLoaddEXT(mode: GLenum, m: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glMatrixLoaddEXT
    exfn_(mode, m)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMatrixLoadfEXT = func(mode: GLenum, m: maybe *const GLfloat)
internal var ext_glMatrixLoadfEXT: maybe extType_glMatrixLoadfEXT
public func glMatrixLoadfEXT(mode: GLenum, m: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glMatrixLoadfEXT
    exfn_(mode, m)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMatrixMultTransposedEXT = func(mode: GLenum, m: maybe *const GLdouble)
internal var ext_glMatrixMultTransposedEXT: maybe extType_glMatrixMultTransposedEXT
public func glMatrixMultTransposedEXT(mode: GLenum, m: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glMatrixMultTransposedEXT
    exfn_(mode, m)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMatrixMultTransposefEXT = func(mode: GLenum, m: maybe *const GLfloat)
internal var ext_glMatrixMultTransposefEXT: maybe extType_glMatrixMultTransposefEXT
public func glMatrixMultTransposefEXT(mode: GLenum, m: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glMatrixMultTransposefEXT
    exfn_(mode, m)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMatrixMultdEXT = func(mode: GLenum, m: maybe *const GLdouble)
internal var ext_glMatrixMultdEXT: maybe extType_glMatrixMultdEXT
public func glMatrixMultdEXT(mode: GLenum, m: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glMatrixMultdEXT
    exfn_(mode, m)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMatrixMultfEXT = func(mode: GLenum, m: maybe *const GLfloat)
internal var ext_glMatrixMultfEXT: maybe extType_glMatrixMultfEXT
public func glMatrixMultfEXT(mode: GLenum, m: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glMatrixMultfEXT
    exfn_(mode, m)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMatrixOrthoEXT = func(mode: GLenum, left: GLdouble, right: GLdouble, bottom: GLdouble, top: GLdouble, zNear: GLdouble, zFar: GLdouble)
internal var ext_glMatrixOrthoEXT: maybe extType_glMatrixOrthoEXT
public func glMatrixOrthoEXT(mode: GLenum, left: GLdouble, right: GLdouble, bottom: GLdouble, top: GLdouble, zNear: GLdouble, zFar: GLdouble)
{
    let exfn_ = unwrap ext_glMatrixOrthoEXT
    exfn_(mode, left, right, bottom, top, zNear, zFar)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMatrixPopEXT = func(mode: GLenum)
internal var ext_glMatrixPopEXT: maybe extType_glMatrixPopEXT
public func glMatrixPopEXT(mode: GLenum)
{
    let exfn_ = unwrap ext_glMatrixPopEXT
    exfn_(mode)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMatrixPushEXT = func(mode: GLenum)
internal var ext_glMatrixPushEXT: maybe extType_glMatrixPushEXT
public func glMatrixPushEXT(mode: GLenum)
{
    let exfn_ = unwrap ext_glMatrixPushEXT
    exfn_(mode)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMatrixRotatedEXT = func(mode: GLenum, angle: GLdouble, x: GLdouble, y: GLdouble, z: GLdouble)
internal var ext_glMatrixRotatedEXT: maybe extType_glMatrixRotatedEXT
public func glMatrixRotatedEXT(mode: GLenum, angle: GLdouble, x: GLdouble, y: GLdouble, z: GLdouble)
{
    let exfn_ = unwrap ext_glMatrixRotatedEXT
    exfn_(mode, angle, x, y, z)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMatrixRotatefEXT = func(mode: GLenum, angle: GLfloat, x: GLfloat, y: GLfloat, z: GLfloat)
internal var ext_glMatrixRotatefEXT: maybe extType_glMatrixRotatefEXT
public func glMatrixRotatefEXT(mode: GLenum, angle: GLfloat, x: GLfloat, y: GLfloat, z: GLfloat)
{
    let exfn_ = unwrap ext_glMatrixRotatefEXT
    exfn_(mode, angle, x, y, z)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMatrixScaledEXT = func(mode: GLenum, x: GLdouble, y: GLdouble, z: GLdouble)
internal var ext_glMatrixScaledEXT: maybe extType_glMatrixScaledEXT
public func glMatrixScaledEXT(mode: GLenum, x: GLdouble, y: GLdouble, z: GLdouble)
{
    let exfn_ = unwrap ext_glMatrixScaledEXT
    exfn_(mode, x, y, z)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMatrixScalefEXT = func(mode: GLenum, x: GLfloat, y: GLfloat, z: GLfloat)
internal var ext_glMatrixScalefEXT: maybe extType_glMatrixScalefEXT
public func glMatrixScalefEXT(mode: GLenum, x: GLfloat, y: GLfloat, z: GLfloat)
{
    let exfn_ = unwrap ext_glMatrixScalefEXT
    exfn_(mode, x, y, z)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMatrixTranslatedEXT = func(mode: GLenum, x: GLdouble, y: GLdouble, z: GLdouble)
internal var ext_glMatrixTranslatedEXT: maybe extType_glMatrixTranslatedEXT
public func glMatrixTranslatedEXT(mode: GLenum, x: GLdouble, y: GLdouble, z: GLdouble)
{
    let exfn_ = unwrap ext_glMatrixTranslatedEXT
    exfn_(mode, x, y, z)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMatrixTranslatefEXT = func(mode: GLenum, x: GLfloat, y: GLfloat, z: GLfloat)
internal var ext_glMatrixTranslatefEXT: maybe extType_glMatrixTranslatefEXT
public func glMatrixTranslatefEXT(mode: GLenum, x: GLfloat, y: GLfloat, z: GLfloat)
{
    let exfn_ = unwrap ext_glMatrixTranslatefEXT
    exfn_(mode, x, y, z)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMultiTexBufferEXT = func(texunit: GLenum, target: GLenum, internalformat: GLenum, buffer: GLuint)
internal var ext_glMultiTexBufferEXT: maybe extType_glMultiTexBufferEXT
public func glMultiTexBufferEXT(texunit: GLenum, target: GLenum, internalformat: GLenum, buffer: GLuint)
{
    let exfn_ = unwrap ext_glMultiTexBufferEXT
    exfn_(texunit, target, internalformat, buffer)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMultiTexCoordPointerEXT = func(texunit: GLenum, size: GLint, type: GLenum, stride: GLsizei, pointer: maybe *const void)
internal var ext_glMultiTexCoordPointerEXT: maybe extType_glMultiTexCoordPointerEXT
public func glMultiTexCoordPointerEXT(texunit: GLenum, size: GLint, type: GLenum, stride: GLsizei, pointer: maybe *const void)
{
    let exfn_ = unwrap ext_glMultiTexCoordPointerEXT
    exfn_(texunit, size, type, stride, pointer)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMultiTexEnvfEXT = func(texunit: GLenum, target: GLenum, pname: GLenum, param: GLfloat)
internal var ext_glMultiTexEnvfEXT: maybe extType_glMultiTexEnvfEXT
public func glMultiTexEnvfEXT(texunit: GLenum, target: GLenum, pname: GLenum, param: GLfloat)
{
    let exfn_ = unwrap ext_glMultiTexEnvfEXT
    exfn_(texunit, target, pname, param)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMultiTexEnvfvEXT = func(texunit: GLenum, target: GLenum, pname: GLenum, params: maybe *const GLfloat)
internal var ext_glMultiTexEnvfvEXT: maybe extType_glMultiTexEnvfvEXT
public func glMultiTexEnvfvEXT(texunit: GLenum, target: GLenum, pname: GLenum, params: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glMultiTexEnvfvEXT
    exfn_(texunit, target, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMultiTexEnviEXT = func(texunit: GLenum, target: GLenum, pname: GLenum, param: GLint)
internal var ext_glMultiTexEnviEXT: maybe extType_glMultiTexEnviEXT
public func glMultiTexEnviEXT(texunit: GLenum, target: GLenum, pname: GLenum, param: GLint)
{
    let exfn_ = unwrap ext_glMultiTexEnviEXT
    exfn_(texunit, target, pname, param)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMultiTexEnvivEXT = func(texunit: GLenum, target: GLenum, pname: GLenum, params: maybe *const GLint)
internal var ext_glMultiTexEnvivEXT: maybe extType_glMultiTexEnvivEXT
public func glMultiTexEnvivEXT(texunit: GLenum, target: GLenum, pname: GLenum, params: maybe *const GLint)
{
    let exfn_ = unwrap ext_glMultiTexEnvivEXT
    exfn_(texunit, target, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMultiTexGendEXT = func(texunit: GLenum, coord: GLenum, pname: GLenum, param: GLdouble)
internal var ext_glMultiTexGendEXT: maybe extType_glMultiTexGendEXT
public func glMultiTexGendEXT(texunit: GLenum, coord: GLenum, pname: GLenum, param: GLdouble)
{
    let exfn_ = unwrap ext_glMultiTexGendEXT
    exfn_(texunit, coord, pname, param)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMultiTexGendvEXT = func(texunit: GLenum, coord: GLenum, pname: GLenum, params: maybe *const GLdouble)
internal var ext_glMultiTexGendvEXT: maybe extType_glMultiTexGendvEXT
public func glMultiTexGendvEXT(texunit: GLenum, coord: GLenum, pname: GLenum, params: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glMultiTexGendvEXT
    exfn_(texunit, coord, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMultiTexGenfEXT = func(texunit: GLenum, coord: GLenum, pname: GLenum, param: GLfloat)
internal var ext_glMultiTexGenfEXT: maybe extType_glMultiTexGenfEXT
public func glMultiTexGenfEXT(texunit: GLenum, coord: GLenum, pname: GLenum, param: GLfloat)
{
    let exfn_ = unwrap ext_glMultiTexGenfEXT
    exfn_(texunit, coord, pname, param)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMultiTexGenfvEXT = func(texunit: GLenum, coord: GLenum, pname: GLenum, params: maybe *const GLfloat)
internal var ext_glMultiTexGenfvEXT: maybe extType_glMultiTexGenfvEXT
public func glMultiTexGenfvEXT(texunit: GLenum, coord: GLenum, pname: GLenum, params: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glMultiTexGenfvEXT
    exfn_(texunit, coord, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMultiTexGeniEXT = func(texunit: GLenum, coord: GLenum, pname: GLenum, param: GLint)
internal var ext_glMultiTexGeniEXT: maybe extType_glMultiTexGeniEXT
public func glMultiTexGeniEXT(texunit: GLenum, coord: GLenum, pname: GLenum, param: GLint)
{
    let exfn_ = unwrap ext_glMultiTexGeniEXT
    exfn_(texunit, coord, pname, param)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMultiTexGenivEXT = func(texunit: GLenum, coord: GLenum, pname: GLenum, params: maybe *const GLint)
internal var ext_glMultiTexGenivEXT: maybe extType_glMultiTexGenivEXT
public func glMultiTexGenivEXT(texunit: GLenum, coord: GLenum, pname: GLenum, params: maybe *const GLint)
{
    let exfn_ = unwrap ext_glMultiTexGenivEXT
    exfn_(texunit, coord, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMultiTexImage1DEXT = func(texunit: GLenum, target: GLenum, level: GLint, internalformat: GLint, width: GLsizei, border: GLint, format: GLenum, type: GLenum, pixels: maybe *const void)
internal var ext_glMultiTexImage1DEXT: maybe extType_glMultiTexImage1DEXT
public func glMultiTexImage1DEXT(texunit: GLenum, target: GLenum, level: GLint, internalformat: GLint, width: GLsizei, border: GLint, format: GLenum, type: GLenum, pixels: maybe *const void)
{
    let exfn_ = unwrap ext_glMultiTexImage1DEXT
    exfn_(texunit, target, level, internalformat, width, border, format, type, pixels)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMultiTexImage2DEXT = func(texunit: GLenum, target: GLenum, level: GLint, internalformat: GLint, width: GLsizei, height: GLsizei, border: GLint, format: GLenum, type: GLenum, pixels: maybe *const void)
internal var ext_glMultiTexImage2DEXT: maybe extType_glMultiTexImage2DEXT
public func glMultiTexImage2DEXT(texunit: GLenum, target: GLenum, level: GLint, internalformat: GLint, width: GLsizei, height: GLsizei, border: GLint, format: GLenum, type: GLenum, pixels: maybe *const void)
{
    let exfn_ = unwrap ext_glMultiTexImage2DEXT
    exfn_(texunit, target, level, internalformat, width, height, border, format, type, pixels)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMultiTexImage3DEXT = func(texunit: GLenum, target: GLenum, level: GLint, internalformat: GLint, width: GLsizei, height: GLsizei, depth: GLsizei, border: GLint, format: GLenum, type: GLenum, pixels: maybe *const void)
internal var ext_glMultiTexImage3DEXT: maybe extType_glMultiTexImage3DEXT
public func glMultiTexImage3DEXT(texunit: GLenum, target: GLenum, level: GLint, internalformat: GLint, width: GLsizei, height: GLsizei, depth: GLsizei, border: GLint, format: GLenum, type: GLenum, pixels: maybe *const void)
{
    let exfn_ = unwrap ext_glMultiTexImage3DEXT
    exfn_(texunit, target, level, internalformat, width, height, depth, border, format, type, pixels)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMultiTexParameterIivEXT = func(texunit: GLenum, target: GLenum, pname: GLenum, params: maybe *const GLint)
internal var ext_glMultiTexParameterIivEXT: maybe extType_glMultiTexParameterIivEXT
public func glMultiTexParameterIivEXT(texunit: GLenum, target: GLenum, pname: GLenum, params: maybe *const GLint)
{
    let exfn_ = unwrap ext_glMultiTexParameterIivEXT
    exfn_(texunit, target, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMultiTexParameterIuivEXT = func(texunit: GLenum, target: GLenum, pname: GLenum, params: maybe *const GLuint)
internal var ext_glMultiTexParameterIuivEXT: maybe extType_glMultiTexParameterIuivEXT
public func glMultiTexParameterIuivEXT(texunit: GLenum, target: GLenum, pname: GLenum, params: maybe *const GLuint)
{
    let exfn_ = unwrap ext_glMultiTexParameterIuivEXT
    exfn_(texunit, target, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMultiTexParameterfEXT = func(texunit: GLenum, target: GLenum, pname: GLenum, param: GLfloat)
internal var ext_glMultiTexParameterfEXT: maybe extType_glMultiTexParameterfEXT
public func glMultiTexParameterfEXT(texunit: GLenum, target: GLenum, pname: GLenum, param: GLfloat)
{
    let exfn_ = unwrap ext_glMultiTexParameterfEXT
    exfn_(texunit, target, pname, param)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMultiTexParameterfvEXT = func(texunit: GLenum, target: GLenum, pname: GLenum, params: maybe *const GLfloat)
internal var ext_glMultiTexParameterfvEXT: maybe extType_glMultiTexParameterfvEXT
public func glMultiTexParameterfvEXT(texunit: GLenum, target: GLenum, pname: GLenum, params: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glMultiTexParameterfvEXT
    exfn_(texunit, target, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMultiTexParameteriEXT = func(texunit: GLenum, target: GLenum, pname: GLenum, param: GLint)
internal var ext_glMultiTexParameteriEXT: maybe extType_glMultiTexParameteriEXT
public func glMultiTexParameteriEXT(texunit: GLenum, target: GLenum, pname: GLenum, param: GLint)
{
    let exfn_ = unwrap ext_glMultiTexParameteriEXT
    exfn_(texunit, target, pname, param)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMultiTexParameterivEXT = func(texunit: GLenum, target: GLenum, pname: GLenum, params: maybe *const GLint)
internal var ext_glMultiTexParameterivEXT: maybe extType_glMultiTexParameterivEXT
public func glMultiTexParameterivEXT(texunit: GLenum, target: GLenum, pname: GLenum, params: maybe *const GLint)
{
    let exfn_ = unwrap ext_glMultiTexParameterivEXT
    exfn_(texunit, target, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMultiTexRenderbufferEXT = func(texunit: GLenum, target: GLenum, renderbuffer: GLuint)
internal var ext_glMultiTexRenderbufferEXT: maybe extType_glMultiTexRenderbufferEXT
public func glMultiTexRenderbufferEXT(texunit: GLenum, target: GLenum, renderbuffer: GLuint)
{
    let exfn_ = unwrap ext_glMultiTexRenderbufferEXT
    exfn_(texunit, target, renderbuffer)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMultiTexSubImage1DEXT = func(texunit: GLenum, target: GLenum, level: GLint, xoffset: GLint, width: GLsizei, format: GLenum, type: GLenum, pixels: maybe *const void)
internal var ext_glMultiTexSubImage1DEXT: maybe extType_glMultiTexSubImage1DEXT
public func glMultiTexSubImage1DEXT(texunit: GLenum, target: GLenum, level: GLint, xoffset: GLint, width: GLsizei, format: GLenum, type: GLenum, pixels: maybe *const void)
{
    let exfn_ = unwrap ext_glMultiTexSubImage1DEXT
    exfn_(texunit, target, level, xoffset, width, format, type, pixels)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMultiTexSubImage2DEXT = func(texunit: GLenum, target: GLenum, level: GLint, xoffset: GLint, yoffset: GLint, width: GLsizei, height: GLsizei, format: GLenum, type: GLenum, pixels: maybe *const void)
internal var ext_glMultiTexSubImage2DEXT: maybe extType_glMultiTexSubImage2DEXT
public func glMultiTexSubImage2DEXT(texunit: GLenum, target: GLenum, level: GLint, xoffset: GLint, yoffset: GLint, width: GLsizei, height: GLsizei, format: GLenum, type: GLenum, pixels: maybe *const void)
{
    let exfn_ = unwrap ext_glMultiTexSubImage2DEXT
    exfn_(texunit, target, level, xoffset, yoffset, width, height, format, type, pixels)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMultiTexSubImage3DEXT = func(texunit: GLenum, target: GLenum, level: GLint, xoffset: GLint, yoffset: GLint, zoffset: GLint, width: GLsizei, height: GLsizei, depth: GLsizei, format: GLenum, type: GLenum, pixels: maybe *const void)
internal var ext_glMultiTexSubImage3DEXT: maybe extType_glMultiTexSubImage3DEXT
public func glMultiTexSubImage3DEXT(texunit: GLenum, target: GLenum, level: GLint, xoffset: GLint, yoffset: GLint, zoffset: GLint, width: GLsizei, height: GLsizei, depth: GLsizei, format: GLenum, type: GLenum, pixels: maybe *const void)
{
    let exfn_ = unwrap ext_glMultiTexSubImage3DEXT
    exfn_(texunit, target, level, xoffset, yoffset, zoffset, width, height, depth, format, type, pixels)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glNamedBufferDataEXT = func(buffer: GLuint, size: GLsizeiptr, data: maybe *const void, usage: GLenum)
internal var ext_glNamedBufferDataEXT: maybe extType_glNamedBufferDataEXT
public func glNamedBufferDataEXT(buffer: GLuint, size: GLsizeiptr, data: maybe *const void, usage: GLenum)
{
    let exfn_ = unwrap ext_glNamedBufferDataEXT
    exfn_(buffer, size, data, usage)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glNamedBufferStorageEXT = func(buffer: GLuint, size: GLsizeiptr, data: maybe *const void, flags: GLbitfield)
internal var ext_glNamedBufferStorageEXT: maybe extType_glNamedBufferStorageEXT
public func glNamedBufferStorageEXT(buffer: GLuint, size: GLsizeiptr, data: maybe *const void, flags: GLbitfield)
{
    let exfn_ = unwrap ext_glNamedBufferStorageEXT
    exfn_(buffer, size, data, flags)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glNamedBufferSubDataEXT = func(buffer: GLuint, offset: GLintptr, size: GLsizeiptr, data: maybe *const void)
internal var ext_glNamedBufferSubDataEXT: maybe extType_glNamedBufferSubDataEXT
public func glNamedBufferSubDataEXT(buffer: GLuint, offset: GLintptr, size: GLsizeiptr, data: maybe *const void)
{
    let exfn_ = unwrap ext_glNamedBufferSubDataEXT
    exfn_(buffer, offset, size, data)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glNamedCopyBufferSubDataEXT = func(readBuffer: GLuint, writeBuffer: GLuint, readOffset: GLintptr, writeOffset: GLintptr, size: GLsizeiptr)
internal var ext_glNamedCopyBufferSubDataEXT: maybe extType_glNamedCopyBufferSubDataEXT
public func glNamedCopyBufferSubDataEXT(readBuffer: GLuint, writeBuffer: GLuint, readOffset: GLintptr, writeOffset: GLintptr, size: GLsizeiptr)
{
    let exfn_ = unwrap ext_glNamedCopyBufferSubDataEXT
    exfn_(readBuffer, writeBuffer, readOffset, writeOffset, size)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glNamedFramebufferRenderbufferEXT = func(framebuffer: GLuint, attachment: GLenum, renderbuffertarget: GLenum, renderbuffer: GLuint)
internal var ext_glNamedFramebufferRenderbufferEXT: maybe extType_glNamedFramebufferRenderbufferEXT
public func glNamedFramebufferRenderbufferEXT(framebuffer: GLuint, attachment: GLenum, renderbuffertarget: GLenum, renderbuffer: GLuint)
{
    let exfn_ = unwrap ext_glNamedFramebufferRenderbufferEXT
    exfn_(framebuffer, attachment, renderbuffertarget, renderbuffer)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glNamedFramebufferTexture1DEXT = func(framebuffer: GLuint, attachment: GLenum, textarget: GLenum, texture: GLuint, level: GLint)
internal var ext_glNamedFramebufferTexture1DEXT: maybe extType_glNamedFramebufferTexture1DEXT
public func glNamedFramebufferTexture1DEXT(framebuffer: GLuint, attachment: GLenum, textarget: GLenum, texture: GLuint, level: GLint)
{
    let exfn_ = unwrap ext_glNamedFramebufferTexture1DEXT
    exfn_(framebuffer, attachment, textarget, texture, level)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glNamedFramebufferTexture2DEXT = func(framebuffer: GLuint, attachment: GLenum, textarget: GLenum, texture: GLuint, level: GLint)
internal var ext_glNamedFramebufferTexture2DEXT: maybe extType_glNamedFramebufferTexture2DEXT
public func glNamedFramebufferTexture2DEXT(framebuffer: GLuint, attachment: GLenum, textarget: GLenum, texture: GLuint, level: GLint)
{
    let exfn_ = unwrap ext_glNamedFramebufferTexture2DEXT
    exfn_(framebuffer, attachment, textarget, texture, level)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glNamedFramebufferTexture3DEXT = func(framebuffer: GLuint, attachment: GLenum, textarget: GLenum, texture: GLuint, level: GLint, zoffset: GLint)
internal var ext_glNamedFramebufferTexture3DEXT: maybe extType_glNamedFramebufferTexture3DEXT
public func glNamedFramebufferTexture3DEXT(framebuffer: GLuint, attachment: GLenum, textarget: GLenum, texture: GLuint, level: GLint, zoffset: GLint)
{
    let exfn_ = unwrap ext_glNamedFramebufferTexture3DEXT
    exfn_(framebuffer, attachment, textarget, texture, level, zoffset)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glNamedFramebufferTextureEXT = func(framebuffer: GLuint, attachment: GLenum, texture: GLuint, level: GLint)
internal var ext_glNamedFramebufferTextureEXT: maybe extType_glNamedFramebufferTextureEXT
public func glNamedFramebufferTextureEXT(framebuffer: GLuint, attachment: GLenum, texture: GLuint, level: GLint)
{
    let exfn_ = unwrap ext_glNamedFramebufferTextureEXT
    exfn_(framebuffer, attachment, texture, level)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glNamedFramebufferTextureFaceEXT = func(framebuffer: GLuint, attachment: GLenum, texture: GLuint, level: GLint, face: GLenum)
internal var ext_glNamedFramebufferTextureFaceEXT: maybe extType_glNamedFramebufferTextureFaceEXT
public func glNamedFramebufferTextureFaceEXT(framebuffer: GLuint, attachment: GLenum, texture: GLuint, level: GLint, face: GLenum)
{
    let exfn_ = unwrap ext_glNamedFramebufferTextureFaceEXT
    exfn_(framebuffer, attachment, texture, level, face)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glNamedFramebufferTextureLayerEXT = func(framebuffer: GLuint, attachment: GLenum, texture: GLuint, level: GLint, layer: GLint)
internal var ext_glNamedFramebufferTextureLayerEXT: maybe extType_glNamedFramebufferTextureLayerEXT
public func glNamedFramebufferTextureLayerEXT(framebuffer: GLuint, attachment: GLenum, texture: GLuint, level: GLint, layer: GLint)
{
    let exfn_ = unwrap ext_glNamedFramebufferTextureLayerEXT
    exfn_(framebuffer, attachment, texture, level, layer)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glNamedProgramLocalParameter4dEXT = func(program: GLuint, target: GLenum, index: GLuint, x: GLdouble, y: GLdouble, z: GLdouble, w: GLdouble)
internal var ext_glNamedProgramLocalParameter4dEXT: maybe extType_glNamedProgramLocalParameter4dEXT
public func glNamedProgramLocalParameter4dEXT(program: GLuint, target: GLenum, index: GLuint, x: GLdouble, y: GLdouble, z: GLdouble, w: GLdouble)
{
    let exfn_ = unwrap ext_glNamedProgramLocalParameter4dEXT
    exfn_(program, target, index, x, y, z, w)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glNamedProgramLocalParameter4dvEXT = func(program: GLuint, target: GLenum, index: GLuint, params: maybe *const GLdouble)
internal var ext_glNamedProgramLocalParameter4dvEXT: maybe extType_glNamedProgramLocalParameter4dvEXT
public func glNamedProgramLocalParameter4dvEXT(program: GLuint, target: GLenum, index: GLuint, params: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glNamedProgramLocalParameter4dvEXT
    exfn_(program, target, index, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glNamedProgramLocalParameter4fEXT = func(program: GLuint, target: GLenum, index: GLuint, x: GLfloat, y: GLfloat, z: GLfloat, w: GLfloat)
internal var ext_glNamedProgramLocalParameter4fEXT: maybe extType_glNamedProgramLocalParameter4fEXT
public func glNamedProgramLocalParameter4fEXT(program: GLuint, target: GLenum, index: GLuint, x: GLfloat, y: GLfloat, z: GLfloat, w: GLfloat)
{
    let exfn_ = unwrap ext_glNamedProgramLocalParameter4fEXT
    exfn_(program, target, index, x, y, z, w)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glNamedProgramLocalParameter4fvEXT = func(program: GLuint, target: GLenum, index: GLuint, params: maybe *const GLfloat)
internal var ext_glNamedProgramLocalParameter4fvEXT: maybe extType_glNamedProgramLocalParameter4fvEXT
public func glNamedProgramLocalParameter4fvEXT(program: GLuint, target: GLenum, index: GLuint, params: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glNamedProgramLocalParameter4fvEXT
    exfn_(program, target, index, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glNamedProgramLocalParameterI4iEXT = func(program: GLuint, target: GLenum, index: GLuint, x: GLint, y: GLint, z: GLint, w: GLint)
internal var ext_glNamedProgramLocalParameterI4iEXT: maybe extType_glNamedProgramLocalParameterI4iEXT
public func glNamedProgramLocalParameterI4iEXT(program: GLuint, target: GLenum, index: GLuint, x: GLint, y: GLint, z: GLint, w: GLint)
{
    let exfn_ = unwrap ext_glNamedProgramLocalParameterI4iEXT
    exfn_(program, target, index, x, y, z, w)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glNamedProgramLocalParameterI4ivEXT = func(program: GLuint, target: GLenum, index: GLuint, params: maybe *const GLint)
internal var ext_glNamedProgramLocalParameterI4ivEXT: maybe extType_glNamedProgramLocalParameterI4ivEXT
public func glNamedProgramLocalParameterI4ivEXT(program: GLuint, target: GLenum, index: GLuint, params: maybe *const GLint)
{
    let exfn_ = unwrap ext_glNamedProgramLocalParameterI4ivEXT
    exfn_(program, target, index, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glNamedProgramLocalParameterI4uiEXT = func(program: GLuint, target: GLenum, index: GLuint, x: GLuint, y: GLuint, z: GLuint, w: GLuint)
internal var ext_glNamedProgramLocalParameterI4uiEXT: maybe extType_glNamedProgramLocalParameterI4uiEXT
public func glNamedProgramLocalParameterI4uiEXT(program: GLuint, target: GLenum, index: GLuint, x: GLuint, y: GLuint, z: GLuint, w: GLuint)
{
    let exfn_ = unwrap ext_glNamedProgramLocalParameterI4uiEXT
    exfn_(program, target, index, x, y, z, w)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glNamedProgramLocalParameterI4uivEXT = func(program: GLuint, target: GLenum, index: GLuint, params: maybe *const GLuint)
internal var ext_glNamedProgramLocalParameterI4uivEXT: maybe extType_glNamedProgramLocalParameterI4uivEXT
public func glNamedProgramLocalParameterI4uivEXT(program: GLuint, target: GLenum, index: GLuint, params: maybe *const GLuint)
{
    let exfn_ = unwrap ext_glNamedProgramLocalParameterI4uivEXT
    exfn_(program, target, index, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glNamedProgramLocalParameters4fvEXT = func(program: GLuint, target: GLenum, index: GLuint, count: GLsizei, params: maybe *const GLfloat)
internal var ext_glNamedProgramLocalParameters4fvEXT: maybe extType_glNamedProgramLocalParameters4fvEXT
public func glNamedProgramLocalParameters4fvEXT(program: GLuint, target: GLenum, index: GLuint, count: GLsizei, params: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glNamedProgramLocalParameters4fvEXT
    exfn_(program, target, index, count, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glNamedProgramLocalParametersI4ivEXT = func(program: GLuint, target: GLenum, index: GLuint, count: GLsizei, params: maybe *const GLint)
internal var ext_glNamedProgramLocalParametersI4ivEXT: maybe extType_glNamedProgramLocalParametersI4ivEXT
public func glNamedProgramLocalParametersI4ivEXT(program: GLuint, target: GLenum, index: GLuint, count: GLsizei, params: maybe *const GLint)
{
    let exfn_ = unwrap ext_glNamedProgramLocalParametersI4ivEXT
    exfn_(program, target, index, count, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glNamedProgramLocalParametersI4uivEXT = func(program: GLuint, target: GLenum, index: GLuint, count: GLsizei, params: maybe *const GLuint)
internal var ext_glNamedProgramLocalParametersI4uivEXT: maybe extType_glNamedProgramLocalParametersI4uivEXT
public func glNamedProgramLocalParametersI4uivEXT(program: GLuint, target: GLenum, index: GLuint, count: GLsizei, params: maybe *const GLuint)
{
    let exfn_ = unwrap ext_glNamedProgramLocalParametersI4uivEXT
    exfn_(program, target, index, count, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glNamedProgramStringEXT = func(program: GLuint, target: GLenum, format: GLenum, len: GLsizei, stringValue: maybe *const void)
internal var ext_glNamedProgramStringEXT: maybe extType_glNamedProgramStringEXT
public func glNamedProgramStringEXT(program: GLuint, target: GLenum, format: GLenum, len: GLsizei, stringValue: maybe *const void)
{
    let exfn_ = unwrap ext_glNamedProgramStringEXT
    exfn_(program, target, format, len, stringValue)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glNamedRenderbufferStorageEXT = func(renderbuffer: GLuint, internalformat: GLenum, width: GLsizei, height: GLsizei)
internal var ext_glNamedRenderbufferStorageEXT: maybe extType_glNamedRenderbufferStorageEXT
public func glNamedRenderbufferStorageEXT(renderbuffer: GLuint, internalformat: GLenum, width: GLsizei, height: GLsizei)
{
    let exfn_ = unwrap ext_glNamedRenderbufferStorageEXT
    exfn_(renderbuffer, internalformat, width, height)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glNamedRenderbufferStorageMultisampleCoverageEXT = func(renderbuffer: GLuint, coverageSamples: GLsizei, colorSamples: GLsizei, internalformat: GLenum, width: GLsizei, height: GLsizei)
internal var ext_glNamedRenderbufferStorageMultisampleCoverageEXT: maybe extType_glNamedRenderbufferStorageMultisampleCoverageEXT
public func glNamedRenderbufferStorageMultisampleCoverageEXT(renderbuffer: GLuint, coverageSamples: GLsizei, colorSamples: GLsizei, internalformat: GLenum, width: GLsizei, height: GLsizei)
{
    let exfn_ = unwrap ext_glNamedRenderbufferStorageMultisampleCoverageEXT
    exfn_(renderbuffer, coverageSamples, colorSamples, internalformat, width, height)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glNamedRenderbufferStorageMultisampleEXT = func(renderbuffer: GLuint, samples: GLsizei, internalformat: GLenum, width: GLsizei, height: GLsizei)
internal var ext_glNamedRenderbufferStorageMultisampleEXT: maybe extType_glNamedRenderbufferStorageMultisampleEXT
public func glNamedRenderbufferStorageMultisampleEXT(renderbuffer: GLuint, samples: GLsizei, internalformat: GLenum, width: GLsizei, height: GLsizei)
{
    let exfn_ = unwrap ext_glNamedRenderbufferStorageMultisampleEXT
    exfn_(renderbuffer, samples, internalformat, width, height)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform1dEXT = func(program: GLuint, location: GLint, x: GLdouble)
internal var ext_glProgramUniform1dEXT: maybe extType_glProgramUniform1dEXT
public func glProgramUniform1dEXT(program: GLuint, location: GLint, x: GLdouble)
{
    let exfn_ = unwrap ext_glProgramUniform1dEXT
    exfn_(program, location, x)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform1dvEXT = func(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLdouble)
internal var ext_glProgramUniform1dvEXT: maybe extType_glProgramUniform1dvEXT
public func glProgramUniform1dvEXT(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glProgramUniform1dvEXT
    exfn_(program, location, count, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform1fEXT = func(program: GLuint, location: GLint, v0: GLfloat)
internal var ext_glProgramUniform1fEXT: maybe extType_glProgramUniform1fEXT
public func glProgramUniform1fEXT(program: GLuint, location: GLint, v0: GLfloat)
{
    let exfn_ = unwrap ext_glProgramUniform1fEXT
    exfn_(program, location, v0)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform1fvEXT = func(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLfloat)
internal var ext_glProgramUniform1fvEXT: maybe extType_glProgramUniform1fvEXT
public func glProgramUniform1fvEXT(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glProgramUniform1fvEXT
    exfn_(program, location, count, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform1iEXT = func(program: GLuint, location: GLint, v0: GLint)
internal var ext_glProgramUniform1iEXT: maybe extType_glProgramUniform1iEXT
public func glProgramUniform1iEXT(program: GLuint, location: GLint, v0: GLint)
{
    let exfn_ = unwrap ext_glProgramUniform1iEXT
    exfn_(program, location, v0)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform1ivEXT = func(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLint)
internal var ext_glProgramUniform1ivEXT: maybe extType_glProgramUniform1ivEXT
public func glProgramUniform1ivEXT(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLint)
{
    let exfn_ = unwrap ext_glProgramUniform1ivEXT
    exfn_(program, location, count, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform1uiEXT = func(program: GLuint, location: GLint, v0: GLuint)
internal var ext_glProgramUniform1uiEXT: maybe extType_glProgramUniform1uiEXT
public func glProgramUniform1uiEXT(program: GLuint, location: GLint, v0: GLuint)
{
    let exfn_ = unwrap ext_glProgramUniform1uiEXT
    exfn_(program, location, v0)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform1uivEXT = func(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLuint)
internal var ext_glProgramUniform1uivEXT: maybe extType_glProgramUniform1uivEXT
public func glProgramUniform1uivEXT(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLuint)
{
    let exfn_ = unwrap ext_glProgramUniform1uivEXT
    exfn_(program, location, count, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform2dEXT = func(program: GLuint, location: GLint, x: GLdouble, y: GLdouble)
internal var ext_glProgramUniform2dEXT: maybe extType_glProgramUniform2dEXT
public func glProgramUniform2dEXT(program: GLuint, location: GLint, x: GLdouble, y: GLdouble)
{
    let exfn_ = unwrap ext_glProgramUniform2dEXT
    exfn_(program, location, x, y)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform2dvEXT = func(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLdouble)
internal var ext_glProgramUniform2dvEXT: maybe extType_glProgramUniform2dvEXT
public func glProgramUniform2dvEXT(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glProgramUniform2dvEXT
    exfn_(program, location, count, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform2fEXT = func(program: GLuint, location: GLint, v0: GLfloat, v1: GLfloat)
internal var ext_glProgramUniform2fEXT: maybe extType_glProgramUniform2fEXT
public func glProgramUniform2fEXT(program: GLuint, location: GLint, v0: GLfloat, v1: GLfloat)
{
    let exfn_ = unwrap ext_glProgramUniform2fEXT
    exfn_(program, location, v0, v1)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform2fvEXT = func(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLfloat)
internal var ext_glProgramUniform2fvEXT: maybe extType_glProgramUniform2fvEXT
public func glProgramUniform2fvEXT(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glProgramUniform2fvEXT
    exfn_(program, location, count, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform2iEXT = func(program: GLuint, location: GLint, v0: GLint, v1: GLint)
internal var ext_glProgramUniform2iEXT: maybe extType_glProgramUniform2iEXT
public func glProgramUniform2iEXT(program: GLuint, location: GLint, v0: GLint, v1: GLint)
{
    let exfn_ = unwrap ext_glProgramUniform2iEXT
    exfn_(program, location, v0, v1)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform2ivEXT = func(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLint)
internal var ext_glProgramUniform2ivEXT: maybe extType_glProgramUniform2ivEXT
public func glProgramUniform2ivEXT(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLint)
{
    let exfn_ = unwrap ext_glProgramUniform2ivEXT
    exfn_(program, location, count, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform2uiEXT = func(program: GLuint, location: GLint, v0: GLuint, v1: GLuint)
internal var ext_glProgramUniform2uiEXT: maybe extType_glProgramUniform2uiEXT
public func glProgramUniform2uiEXT(program: GLuint, location: GLint, v0: GLuint, v1: GLuint)
{
    let exfn_ = unwrap ext_glProgramUniform2uiEXT
    exfn_(program, location, v0, v1)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform2uivEXT = func(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLuint)
internal var ext_glProgramUniform2uivEXT: maybe extType_glProgramUniform2uivEXT
public func glProgramUniform2uivEXT(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLuint)
{
    let exfn_ = unwrap ext_glProgramUniform2uivEXT
    exfn_(program, location, count, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform3dEXT = func(program: GLuint, location: GLint, x: GLdouble, y: GLdouble, z: GLdouble)
internal var ext_glProgramUniform3dEXT: maybe extType_glProgramUniform3dEXT
public func glProgramUniform3dEXT(program: GLuint, location: GLint, x: GLdouble, y: GLdouble, z: GLdouble)
{
    let exfn_ = unwrap ext_glProgramUniform3dEXT
    exfn_(program, location, x, y, z)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform3dvEXT = func(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLdouble)
internal var ext_glProgramUniform3dvEXT: maybe extType_glProgramUniform3dvEXT
public func glProgramUniform3dvEXT(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glProgramUniform3dvEXT
    exfn_(program, location, count, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform3fEXT = func(program: GLuint, location: GLint, v0: GLfloat, v1: GLfloat, v2: GLfloat)
internal var ext_glProgramUniform3fEXT: maybe extType_glProgramUniform3fEXT
public func glProgramUniform3fEXT(program: GLuint, location: GLint, v0: GLfloat, v1: GLfloat, v2: GLfloat)
{
    let exfn_ = unwrap ext_glProgramUniform3fEXT
    exfn_(program, location, v0, v1, v2)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform3fvEXT = func(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLfloat)
internal var ext_glProgramUniform3fvEXT: maybe extType_glProgramUniform3fvEXT
public func glProgramUniform3fvEXT(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glProgramUniform3fvEXT
    exfn_(program, location, count, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform3iEXT = func(program: GLuint, location: GLint, v0: GLint, v1: GLint, v2: GLint)
internal var ext_glProgramUniform3iEXT: maybe extType_glProgramUniform3iEXT
public func glProgramUniform3iEXT(program: GLuint, location: GLint, v0: GLint, v1: GLint, v2: GLint)
{
    let exfn_ = unwrap ext_glProgramUniform3iEXT
    exfn_(program, location, v0, v1, v2)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform3ivEXT = func(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLint)
internal var ext_glProgramUniform3ivEXT: maybe extType_glProgramUniform3ivEXT
public func glProgramUniform3ivEXT(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLint)
{
    let exfn_ = unwrap ext_glProgramUniform3ivEXT
    exfn_(program, location, count, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform3uiEXT = func(program: GLuint, location: GLint, v0: GLuint, v1: GLuint, v2: GLuint)
internal var ext_glProgramUniform3uiEXT: maybe extType_glProgramUniform3uiEXT
public func glProgramUniform3uiEXT(program: GLuint, location: GLint, v0: GLuint, v1: GLuint, v2: GLuint)
{
    let exfn_ = unwrap ext_glProgramUniform3uiEXT
    exfn_(program, location, v0, v1, v2)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform3uivEXT = func(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLuint)
internal var ext_glProgramUniform3uivEXT: maybe extType_glProgramUniform3uivEXT
public func glProgramUniform3uivEXT(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLuint)
{
    let exfn_ = unwrap ext_glProgramUniform3uivEXT
    exfn_(program, location, count, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform4dEXT = func(program: GLuint, location: GLint, x: GLdouble, y: GLdouble, z: GLdouble, w: GLdouble)
internal var ext_glProgramUniform4dEXT: maybe extType_glProgramUniform4dEXT
public func glProgramUniform4dEXT(program: GLuint, location: GLint, x: GLdouble, y: GLdouble, z: GLdouble, w: GLdouble)
{
    let exfn_ = unwrap ext_glProgramUniform4dEXT
    exfn_(program, location, x, y, z, w)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform4dvEXT = func(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLdouble)
internal var ext_glProgramUniform4dvEXT: maybe extType_glProgramUniform4dvEXT
public func glProgramUniform4dvEXT(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glProgramUniform4dvEXT
    exfn_(program, location, count, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform4fEXT = func(program: GLuint, location: GLint, v0: GLfloat, v1: GLfloat, v2: GLfloat, v3: GLfloat)
internal var ext_glProgramUniform4fEXT: maybe extType_glProgramUniform4fEXT
public func glProgramUniform4fEXT(program: GLuint, location: GLint, v0: GLfloat, v1: GLfloat, v2: GLfloat, v3: GLfloat)
{
    let exfn_ = unwrap ext_glProgramUniform4fEXT
    exfn_(program, location, v0, v1, v2, v3)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform4fvEXT = func(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLfloat)
internal var ext_glProgramUniform4fvEXT: maybe extType_glProgramUniform4fvEXT
public func glProgramUniform4fvEXT(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glProgramUniform4fvEXT
    exfn_(program, location, count, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform4iEXT = func(program: GLuint, location: GLint, v0: GLint, v1: GLint, v2: GLint, v3: GLint)
internal var ext_glProgramUniform4iEXT: maybe extType_glProgramUniform4iEXT
public func glProgramUniform4iEXT(program: GLuint, location: GLint, v0: GLint, v1: GLint, v2: GLint, v3: GLint)
{
    let exfn_ = unwrap ext_glProgramUniform4iEXT
    exfn_(program, location, v0, v1, v2, v3)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform4ivEXT = func(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLint)
internal var ext_glProgramUniform4ivEXT: maybe extType_glProgramUniform4ivEXT
public func glProgramUniform4ivEXT(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLint)
{
    let exfn_ = unwrap ext_glProgramUniform4ivEXT
    exfn_(program, location, count, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform4uiEXT = func(program: GLuint, location: GLint, v0: GLuint, v1: GLuint, v2: GLuint, v3: GLuint)
internal var ext_glProgramUniform4uiEXT: maybe extType_glProgramUniform4uiEXT
public func glProgramUniform4uiEXT(program: GLuint, location: GLint, v0: GLuint, v1: GLuint, v2: GLuint, v3: GLuint)
{
    let exfn_ = unwrap ext_glProgramUniform4uiEXT
    exfn_(program, location, v0, v1, v2, v3)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniform4uivEXT = func(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLuint)
internal var ext_glProgramUniform4uivEXT: maybe extType_glProgramUniform4uivEXT
public func glProgramUniform4uivEXT(program: GLuint, location: GLint, count: GLsizei, value: maybe *const GLuint)
{
    let exfn_ = unwrap ext_glProgramUniform4uivEXT
    exfn_(program, location, count, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniformMatrix2dvEXT = func(program: GLuint, location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLdouble)
internal var ext_glProgramUniformMatrix2dvEXT: maybe extType_glProgramUniformMatrix2dvEXT
public func glProgramUniformMatrix2dvEXT(program: GLuint, location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glProgramUniformMatrix2dvEXT
    exfn_(program, location, count, transpose, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniformMatrix2fvEXT = func(program: GLuint, location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLfloat)
internal var ext_glProgramUniformMatrix2fvEXT: maybe extType_glProgramUniformMatrix2fvEXT
public func glProgramUniformMatrix2fvEXT(program: GLuint, location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glProgramUniformMatrix2fvEXT
    exfn_(program, location, count, transpose, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniformMatrix2x3dvEXT = func(program: GLuint, location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLdouble)
internal var ext_glProgramUniformMatrix2x3dvEXT: maybe extType_glProgramUniformMatrix2x3dvEXT
public func glProgramUniformMatrix2x3dvEXT(program: GLuint, location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glProgramUniformMatrix2x3dvEXT
    exfn_(program, location, count, transpose, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniformMatrix2x3fvEXT = func(program: GLuint, location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLfloat)
internal var ext_glProgramUniformMatrix2x3fvEXT: maybe extType_glProgramUniformMatrix2x3fvEXT
public func glProgramUniformMatrix2x3fvEXT(program: GLuint, location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glProgramUniformMatrix2x3fvEXT
    exfn_(program, location, count, transpose, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniformMatrix2x4dvEXT = func(program: GLuint, location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLdouble)
internal var ext_glProgramUniformMatrix2x4dvEXT: maybe extType_glProgramUniformMatrix2x4dvEXT
public func glProgramUniformMatrix2x4dvEXT(program: GLuint, location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glProgramUniformMatrix2x4dvEXT
    exfn_(program, location, count, transpose, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniformMatrix2x4fvEXT = func(program: GLuint, location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLfloat)
internal var ext_glProgramUniformMatrix2x4fvEXT: maybe extType_glProgramUniformMatrix2x4fvEXT
public func glProgramUniformMatrix2x4fvEXT(program: GLuint, location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glProgramUniformMatrix2x4fvEXT
    exfn_(program, location, count, transpose, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniformMatrix3dvEXT = func(program: GLuint, location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLdouble)
internal var ext_glProgramUniformMatrix3dvEXT: maybe extType_glProgramUniformMatrix3dvEXT
public func glProgramUniformMatrix3dvEXT(program: GLuint, location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glProgramUniformMatrix3dvEXT
    exfn_(program, location, count, transpose, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniformMatrix3fvEXT = func(program: GLuint, location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLfloat)
internal var ext_glProgramUniformMatrix3fvEXT: maybe extType_glProgramUniformMatrix3fvEXT
public func glProgramUniformMatrix3fvEXT(program: GLuint, location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glProgramUniformMatrix3fvEXT
    exfn_(program, location, count, transpose, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniformMatrix3x2dvEXT = func(program: GLuint, location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLdouble)
internal var ext_glProgramUniformMatrix3x2dvEXT: maybe extType_glProgramUniformMatrix3x2dvEXT
public func glProgramUniformMatrix3x2dvEXT(program: GLuint, location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glProgramUniformMatrix3x2dvEXT
    exfn_(program, location, count, transpose, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniformMatrix3x2fvEXT = func(program: GLuint, location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLfloat)
internal var ext_glProgramUniformMatrix3x2fvEXT: maybe extType_glProgramUniformMatrix3x2fvEXT
public func glProgramUniformMatrix3x2fvEXT(program: GLuint, location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glProgramUniformMatrix3x2fvEXT
    exfn_(program, location, count, transpose, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniformMatrix3x4dvEXT = func(program: GLuint, location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLdouble)
internal var ext_glProgramUniformMatrix3x4dvEXT: maybe extType_glProgramUniformMatrix3x4dvEXT
public func glProgramUniformMatrix3x4dvEXT(program: GLuint, location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glProgramUniformMatrix3x4dvEXT
    exfn_(program, location, count, transpose, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniformMatrix3x4fvEXT = func(program: GLuint, location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLfloat)
internal var ext_glProgramUniformMatrix3x4fvEXT: maybe extType_glProgramUniformMatrix3x4fvEXT
public func glProgramUniformMatrix3x4fvEXT(program: GLuint, location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glProgramUniformMatrix3x4fvEXT
    exfn_(program, location, count, transpose, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniformMatrix4dvEXT = func(program: GLuint, location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLdouble)
internal var ext_glProgramUniformMatrix4dvEXT: maybe extType_glProgramUniformMatrix4dvEXT
public func glProgramUniformMatrix4dvEXT(program: GLuint, location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glProgramUniformMatrix4dvEXT
    exfn_(program, location, count, transpose, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniformMatrix4fvEXT = func(program: GLuint, location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLfloat)
internal var ext_glProgramUniformMatrix4fvEXT: maybe extType_glProgramUniformMatrix4fvEXT
public func glProgramUniformMatrix4fvEXT(program: GLuint, location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glProgramUniformMatrix4fvEXT
    exfn_(program, location, count, transpose, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniformMatrix4x2dvEXT = func(program: GLuint, location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLdouble)
internal var ext_glProgramUniformMatrix4x2dvEXT: maybe extType_glProgramUniformMatrix4x2dvEXT
public func glProgramUniformMatrix4x2dvEXT(program: GLuint, location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glProgramUniformMatrix4x2dvEXT
    exfn_(program, location, count, transpose, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniformMatrix4x2fvEXT = func(program: GLuint, location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLfloat)
internal var ext_glProgramUniformMatrix4x2fvEXT: maybe extType_glProgramUniformMatrix4x2fvEXT
public func glProgramUniformMatrix4x2fvEXT(program: GLuint, location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glProgramUniformMatrix4x2fvEXT
    exfn_(program, location, count, transpose, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniformMatrix4x3dvEXT = func(program: GLuint, location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLdouble)
internal var ext_glProgramUniformMatrix4x3dvEXT: maybe extType_glProgramUniformMatrix4x3dvEXT
public func glProgramUniformMatrix4x3dvEXT(program: GLuint, location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLdouble)
{
    let exfn_ = unwrap ext_glProgramUniformMatrix4x3dvEXT
    exfn_(program, location, count, transpose, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glProgramUniformMatrix4x3fvEXT = func(program: GLuint, location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLfloat)
internal var ext_glProgramUniformMatrix4x3fvEXT: maybe extType_glProgramUniformMatrix4x3fvEXT
public func glProgramUniformMatrix4x3fvEXT(program: GLuint, location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glProgramUniformMatrix4x3fvEXT
    exfn_(program, location, count, transpose, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glPushClientAttribDefaultEXT = func(mask: GLbitfield)
internal var ext_glPushClientAttribDefaultEXT: maybe extType_glPushClientAttribDefaultEXT
public func glPushClientAttribDefaultEXT(mask: GLbitfield)
{
    let exfn_ = unwrap ext_glPushClientAttribDefaultEXT
    exfn_(mask)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTextureBufferEXT = func(texture: GLuint, target: GLenum, internalformat: GLenum, buffer: GLuint)
internal var ext_glTextureBufferEXT: maybe extType_glTextureBufferEXT
public func glTextureBufferEXT(texture: GLuint, target: GLenum, internalformat: GLenum, buffer: GLuint)
{
    let exfn_ = unwrap ext_glTextureBufferEXT
    exfn_(texture, target, internalformat, buffer)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTextureBufferRangeEXT = func(texture: GLuint, target: GLenum, internalformat: GLenum, buffer: GLuint, offset: GLintptr, size: GLsizeiptr)
internal var ext_glTextureBufferRangeEXT: maybe extType_glTextureBufferRangeEXT
public func glTextureBufferRangeEXT(texture: GLuint, target: GLenum, internalformat: GLenum, buffer: GLuint, offset: GLintptr, size: GLsizeiptr)
{
    let exfn_ = unwrap ext_glTextureBufferRangeEXT
    exfn_(texture, target, internalformat, buffer, offset, size)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTextureImage1DEXT = func(texture: GLuint, target: GLenum, level: GLint, internalformat: GLint, width: GLsizei, border: GLint, format: GLenum, type: GLenum, pixels: maybe *const void)
internal var ext_glTextureImage1DEXT: maybe extType_glTextureImage1DEXT
public func glTextureImage1DEXT(texture: GLuint, target: GLenum, level: GLint, internalformat: GLint, width: GLsizei, border: GLint, format: GLenum, type: GLenum, pixels: maybe *const void)
{
    let exfn_ = unwrap ext_glTextureImage1DEXT
    exfn_(texture, target, level, internalformat, width, border, format, type, pixels)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTextureImage2DEXT = func(texture: GLuint, target: GLenum, level: GLint, internalformat: GLint, width: GLsizei, height: GLsizei, border: GLint, format: GLenum, type: GLenum, pixels: maybe *const void)
internal var ext_glTextureImage2DEXT: maybe extType_glTextureImage2DEXT
public func glTextureImage2DEXT(texture: GLuint, target: GLenum, level: GLint, internalformat: GLint, width: GLsizei, height: GLsizei, border: GLint, format: GLenum, type: GLenum, pixels: maybe *const void)
{
    let exfn_ = unwrap ext_glTextureImage2DEXT
    exfn_(texture, target, level, internalformat, width, height, border, format, type, pixels)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTextureImage3DEXT = func(texture: GLuint, target: GLenum, level: GLint, internalformat: GLint, width: GLsizei, height: GLsizei, depth: GLsizei, border: GLint, format: GLenum, type: GLenum, pixels: maybe *const void)
internal var ext_glTextureImage3DEXT: maybe extType_glTextureImage3DEXT
public func glTextureImage3DEXT(texture: GLuint, target: GLenum, level: GLint, internalformat: GLint, width: GLsizei, height: GLsizei, depth: GLsizei, border: GLint, format: GLenum, type: GLenum, pixels: maybe *const void)
{
    let exfn_ = unwrap ext_glTextureImage3DEXT
    exfn_(texture, target, level, internalformat, width, height, depth, border, format, type, pixels)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTexturePageCommitmentEXT = func(texture: GLuint, level: GLint, xoffset: GLint, yoffset: GLint, zoffset: GLint, width: GLsizei, height: GLsizei, depth: GLsizei, commit: GLboolean)
internal var ext_glTexturePageCommitmentEXT: maybe extType_glTexturePageCommitmentEXT
public func glTexturePageCommitmentEXT(texture: GLuint, level: GLint, xoffset: GLint, yoffset: GLint, zoffset: GLint, width: GLsizei, height: GLsizei, depth: GLsizei, commit: GLboolean)
{
    let exfn_ = unwrap ext_glTexturePageCommitmentEXT
    exfn_(texture, level, xoffset, yoffset, zoffset, width, height, depth, commit)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTextureParameterIivEXT = func(texture: GLuint, target: GLenum, pname: GLenum, params: maybe *const GLint)
internal var ext_glTextureParameterIivEXT: maybe extType_glTextureParameterIivEXT
public func glTextureParameterIivEXT(texture: GLuint, target: GLenum, pname: GLenum, params: maybe *const GLint)
{
    let exfn_ = unwrap ext_glTextureParameterIivEXT
    exfn_(texture, target, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTextureParameterIuivEXT = func(texture: GLuint, target: GLenum, pname: GLenum, params: maybe *const GLuint)
internal var ext_glTextureParameterIuivEXT: maybe extType_glTextureParameterIuivEXT
public func glTextureParameterIuivEXT(texture: GLuint, target: GLenum, pname: GLenum, params: maybe *const GLuint)
{
    let exfn_ = unwrap ext_glTextureParameterIuivEXT
    exfn_(texture, target, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTextureParameterfEXT = func(texture: GLuint, target: GLenum, pname: GLenum, param: GLfloat)
internal var ext_glTextureParameterfEXT: maybe extType_glTextureParameterfEXT
public func glTextureParameterfEXT(texture: GLuint, target: GLenum, pname: GLenum, param: GLfloat)
{
    let exfn_ = unwrap ext_glTextureParameterfEXT
    exfn_(texture, target, pname, param)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTextureParameterfvEXT = func(texture: GLuint, target: GLenum, pname: GLenum, params: maybe *const GLfloat)
internal var ext_glTextureParameterfvEXT: maybe extType_glTextureParameterfvEXT
public func glTextureParameterfvEXT(texture: GLuint, target: GLenum, pname: GLenum, params: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glTextureParameterfvEXT
    exfn_(texture, target, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTextureParameteriEXT = func(texture: GLuint, target: GLenum, pname: GLenum, param: GLint)
internal var ext_glTextureParameteriEXT: maybe extType_glTextureParameteriEXT
public func glTextureParameteriEXT(texture: GLuint, target: GLenum, pname: GLenum, param: GLint)
{
    let exfn_ = unwrap ext_glTextureParameteriEXT
    exfn_(texture, target, pname, param)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTextureParameterivEXT = func(texture: GLuint, target: GLenum, pname: GLenum, params: maybe *const GLint)
internal var ext_glTextureParameterivEXT: maybe extType_glTextureParameterivEXT
public func glTextureParameterivEXT(texture: GLuint, target: GLenum, pname: GLenum, params: maybe *const GLint)
{
    let exfn_ = unwrap ext_glTextureParameterivEXT
    exfn_(texture, target, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTextureRenderbufferEXT = func(texture: GLuint, target: GLenum, renderbuffer: GLuint)
internal var ext_glTextureRenderbufferEXT: maybe extType_glTextureRenderbufferEXT
public func glTextureRenderbufferEXT(texture: GLuint, target: GLenum, renderbuffer: GLuint)
{
    let exfn_ = unwrap ext_glTextureRenderbufferEXT
    exfn_(texture, target, renderbuffer)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTextureStorage1DEXT = func(texture: GLuint, target: GLenum, levels: GLsizei, internalformat: GLenum, width: GLsizei)
internal var ext_glTextureStorage1DEXT: maybe extType_glTextureStorage1DEXT
public func glTextureStorage1DEXT(texture: GLuint, target: GLenum, levels: GLsizei, internalformat: GLenum, width: GLsizei)
{
    let exfn_ = unwrap ext_glTextureStorage1DEXT
    exfn_(texture, target, levels, internalformat, width)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTextureStorage2DEXT = func(texture: GLuint, target: GLenum, levels: GLsizei, internalformat: GLenum, width: GLsizei, height: GLsizei)
internal var ext_glTextureStorage2DEXT: maybe extType_glTextureStorage2DEXT
public func glTextureStorage2DEXT(texture: GLuint, target: GLenum, levels: GLsizei, internalformat: GLenum, width: GLsizei, height: GLsizei)
{
    let exfn_ = unwrap ext_glTextureStorage2DEXT
    exfn_(texture, target, levels, internalformat, width, height)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTextureStorage2DMultisampleEXT = func(texture: GLuint, target: GLenum, samples: GLsizei, internalformat: GLenum, width: GLsizei, height: GLsizei, fixedsamplelocations: GLboolean)
internal var ext_glTextureStorage2DMultisampleEXT: maybe extType_glTextureStorage2DMultisampleEXT
public func glTextureStorage2DMultisampleEXT(texture: GLuint, target: GLenum, samples: GLsizei, internalformat: GLenum, width: GLsizei, height: GLsizei, fixedsamplelocations: GLboolean)
{
    let exfn_ = unwrap ext_glTextureStorage2DMultisampleEXT
    exfn_(texture, target, samples, internalformat, width, height, fixedsamplelocations)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTextureStorage3DEXT = func(texture: GLuint, target: GLenum, levels: GLsizei, internalformat: GLenum, width: GLsizei, height: GLsizei, depth: GLsizei)
internal var ext_glTextureStorage3DEXT: maybe extType_glTextureStorage3DEXT
public func glTextureStorage3DEXT(texture: GLuint, target: GLenum, levels: GLsizei, internalformat: GLenum, width: GLsizei, height: GLsizei, depth: GLsizei)
{
    let exfn_ = unwrap ext_glTextureStorage3DEXT
    exfn_(texture, target, levels, internalformat, width, height, depth)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTextureStorage3DMultisampleEXT = func(texture: GLuint, target: GLenum, samples: GLsizei, internalformat: GLenum, width: GLsizei, height: GLsizei, depth: GLsizei, fixedsamplelocations: GLboolean)
internal var ext_glTextureStorage3DMultisampleEXT: maybe extType_glTextureStorage3DMultisampleEXT
public func glTextureStorage3DMultisampleEXT(texture: GLuint, target: GLenum, samples: GLsizei, internalformat: GLenum, width: GLsizei, height: GLsizei, depth: GLsizei, fixedsamplelocations: GLboolean)
{
    let exfn_ = unwrap ext_glTextureStorage3DMultisampleEXT
    exfn_(texture, target, samples, internalformat, width, height, depth, fixedsamplelocations)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTextureSubImage1DEXT = func(texture: GLuint, target: GLenum, level: GLint, xoffset: GLint, width: GLsizei, format: GLenum, type: GLenum, pixels: maybe *const void)
internal var ext_glTextureSubImage1DEXT: maybe extType_glTextureSubImage1DEXT
public func glTextureSubImage1DEXT(texture: GLuint, target: GLenum, level: GLint, xoffset: GLint, width: GLsizei, format: GLenum, type: GLenum, pixels: maybe *const void)
{
    let exfn_ = unwrap ext_glTextureSubImage1DEXT
    exfn_(texture, target, level, xoffset, width, format, type, pixels)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTextureSubImage2DEXT = func(texture: GLuint, target: GLenum, level: GLint, xoffset: GLint, yoffset: GLint, width: GLsizei, height: GLsizei, format: GLenum, type: GLenum, pixels: maybe *const void)
internal var ext_glTextureSubImage2DEXT: maybe extType_glTextureSubImage2DEXT
public func glTextureSubImage2DEXT(texture: GLuint, target: GLenum, level: GLint, xoffset: GLint, yoffset: GLint, width: GLsizei, height: GLsizei, format: GLenum, type: GLenum, pixels: maybe *const void)
{
    let exfn_ = unwrap ext_glTextureSubImage2DEXT
    exfn_(texture, target, level, xoffset, yoffset, width, height, format, type, pixels)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTextureSubImage3DEXT = func(texture: GLuint, target: GLenum, level: GLint, xoffset: GLint, yoffset: GLint, zoffset: GLint, width: GLsizei, height: GLsizei, depth: GLsizei, format: GLenum, type: GLenum, pixels: maybe *const void)
internal var ext_glTextureSubImage3DEXT: maybe extType_glTextureSubImage3DEXT
public func glTextureSubImage3DEXT(texture: GLuint, target: GLenum, level: GLint, xoffset: GLint, yoffset: GLint, zoffset: GLint, width: GLsizei, height: GLsizei, depth: GLsizei, format: GLenum, type: GLenum, pixels: maybe *const void)
{
    let exfn_ = unwrap ext_glTextureSubImage3DEXT
    exfn_(texture, target, level, xoffset, yoffset, zoffset, width, height, depth, format, type, pixels)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUnmapNamedBufferEXT = func(buffer: GLuint)->maybe *void
internal var ext_glUnmapNamedBufferEXT: maybe extType_glUnmapNamedBufferEXT
public func glUnmapNamedBufferEXT(buffer: GLuint)->maybe *void
{
    let exfn_ = unwrap ext_glUnmapNamedBufferEXT
    return exfn_(buffer)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexArrayBindVertexBufferEXT = func(vaobj: GLuint, bindingindex: GLuint, buffer: GLuint, offset: GLintptr, stride: GLsizei)
internal var ext_glVertexArrayBindVertexBufferEXT: maybe extType_glVertexArrayBindVertexBufferEXT
public func glVertexArrayBindVertexBufferEXT(vaobj: GLuint, bindingindex: GLuint, buffer: GLuint, offset: GLintptr, stride: GLsizei)
{
    let exfn_ = unwrap ext_glVertexArrayBindVertexBufferEXT
    exfn_(vaobj, bindingindex, buffer, offset, stride)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexArrayColorOffsetEXT = func(vaobj: GLuint, buffer: GLuint, size: GLint, type: GLenum, stride: GLsizei, offset: GLintptr)
internal var ext_glVertexArrayColorOffsetEXT: maybe extType_glVertexArrayColorOffsetEXT
public func glVertexArrayColorOffsetEXT(vaobj: GLuint, buffer: GLuint, size: GLint, type: GLenum, stride: GLsizei, offset: GLintptr)
{
    let exfn_ = unwrap ext_glVertexArrayColorOffsetEXT
    exfn_(vaobj, buffer, size, type, stride, offset)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexArrayEdgeFlagOffsetEXT = func(vaobj: GLuint, buffer: GLuint, stride: GLsizei, offset: GLintptr)
internal var ext_glVertexArrayEdgeFlagOffsetEXT: maybe extType_glVertexArrayEdgeFlagOffsetEXT
public func glVertexArrayEdgeFlagOffsetEXT(vaobj: GLuint, buffer: GLuint, stride: GLsizei, offset: GLintptr)
{
    let exfn_ = unwrap ext_glVertexArrayEdgeFlagOffsetEXT
    exfn_(vaobj, buffer, stride, offset)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexArrayFogCoordOffsetEXT = func(vaobj: GLuint, buffer: GLuint, type: GLenum, stride: GLsizei, offset: GLintptr)
internal var ext_glVertexArrayFogCoordOffsetEXT: maybe extType_glVertexArrayFogCoordOffsetEXT
public func glVertexArrayFogCoordOffsetEXT(vaobj: GLuint, buffer: GLuint, type: GLenum, stride: GLsizei, offset: GLintptr)
{
    let exfn_ = unwrap ext_glVertexArrayFogCoordOffsetEXT
    exfn_(vaobj, buffer, type, stride, offset)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexArrayIndexOffsetEXT = func(vaobj: GLuint, buffer: GLuint, type: GLenum, stride: GLsizei, offset: GLintptr)
internal var ext_glVertexArrayIndexOffsetEXT: maybe extType_glVertexArrayIndexOffsetEXT
public func glVertexArrayIndexOffsetEXT(vaobj: GLuint, buffer: GLuint, type: GLenum, stride: GLsizei, offset: GLintptr)
{
    let exfn_ = unwrap ext_glVertexArrayIndexOffsetEXT
    exfn_(vaobj, buffer, type, stride, offset)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexArrayMultiTexCoordOffsetEXT = func(vaobj: GLuint, buffer: GLuint, texunit: GLenum, size: GLint, type: GLenum, stride: GLsizei, offset: GLintptr)
internal var ext_glVertexArrayMultiTexCoordOffsetEXT: maybe extType_glVertexArrayMultiTexCoordOffsetEXT
public func glVertexArrayMultiTexCoordOffsetEXT(vaobj: GLuint, buffer: GLuint, texunit: GLenum, size: GLint, type: GLenum, stride: GLsizei, offset: GLintptr)
{
    let exfn_ = unwrap ext_glVertexArrayMultiTexCoordOffsetEXT
    exfn_(vaobj, buffer, texunit, size, type, stride, offset)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexArrayNormalOffsetEXT = func(vaobj: GLuint, buffer: GLuint, type: GLenum, stride: GLsizei, offset: GLintptr)
internal var ext_glVertexArrayNormalOffsetEXT: maybe extType_glVertexArrayNormalOffsetEXT
public func glVertexArrayNormalOffsetEXT(vaobj: GLuint, buffer: GLuint, type: GLenum, stride: GLsizei, offset: GLintptr)
{
    let exfn_ = unwrap ext_glVertexArrayNormalOffsetEXT
    exfn_(vaobj, buffer, type, stride, offset)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexArraySecondaryColorOffsetEXT = func(vaobj: GLuint, buffer: GLuint, size: GLint, type: GLenum, stride: GLsizei, offset: GLintptr)
internal var ext_glVertexArraySecondaryColorOffsetEXT: maybe extType_glVertexArraySecondaryColorOffsetEXT
public func glVertexArraySecondaryColorOffsetEXT(vaobj: GLuint, buffer: GLuint, size: GLint, type: GLenum, stride: GLsizei, offset: GLintptr)
{
    let exfn_ = unwrap ext_glVertexArraySecondaryColorOffsetEXT
    exfn_(vaobj, buffer, size, type, stride, offset)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexArrayTexCoordOffsetEXT = func(vaobj: GLuint, buffer: GLuint, size: GLint, type: GLenum, stride: GLsizei, offset: GLintptr)
internal var ext_glVertexArrayTexCoordOffsetEXT: maybe extType_glVertexArrayTexCoordOffsetEXT
public func glVertexArrayTexCoordOffsetEXT(vaobj: GLuint, buffer: GLuint, size: GLint, type: GLenum, stride: GLsizei, offset: GLintptr)
{
    let exfn_ = unwrap ext_glVertexArrayTexCoordOffsetEXT
    exfn_(vaobj, buffer, size, type, stride, offset)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexArrayVertexAttribBindingEXT = func(vaobj: GLuint, attribindex: GLuint, bindingindex: GLuint)
internal var ext_glVertexArrayVertexAttribBindingEXT: maybe extType_glVertexArrayVertexAttribBindingEXT
public func glVertexArrayVertexAttribBindingEXT(vaobj: GLuint, attribindex: GLuint, bindingindex: GLuint)
{
    let exfn_ = unwrap ext_glVertexArrayVertexAttribBindingEXT
    exfn_(vaobj, attribindex, bindingindex)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexArrayVertexAttribDivisorEXT = func(vaobj: GLuint, index: GLuint, divisor: GLuint)
internal var ext_glVertexArrayVertexAttribDivisorEXT: maybe extType_glVertexArrayVertexAttribDivisorEXT
public func glVertexArrayVertexAttribDivisorEXT(vaobj: GLuint, index: GLuint, divisor: GLuint)
{
    let exfn_ = unwrap ext_glVertexArrayVertexAttribDivisorEXT
    exfn_(vaobj, index, divisor)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexArrayVertexAttribFormatEXT = func(vaobj: GLuint, attribindex: GLuint, size: GLint, type: GLenum, normalized: GLboolean, relativeoffset: GLuint)
internal var ext_glVertexArrayVertexAttribFormatEXT: maybe extType_glVertexArrayVertexAttribFormatEXT
public func glVertexArrayVertexAttribFormatEXT(vaobj: GLuint, attribindex: GLuint, size: GLint, type: GLenum, normalized: GLboolean, relativeoffset: GLuint)
{
    let exfn_ = unwrap ext_glVertexArrayVertexAttribFormatEXT
    exfn_(vaobj, attribindex, size, type, normalized, relativeoffset)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexArrayVertexAttribIFormatEXT = func(vaobj: GLuint, attribindex: GLuint, size: GLint, type: GLenum, relativeoffset: GLuint)
internal var ext_glVertexArrayVertexAttribIFormatEXT: maybe extType_glVertexArrayVertexAttribIFormatEXT
public func glVertexArrayVertexAttribIFormatEXT(vaobj: GLuint, attribindex: GLuint, size: GLint, type: GLenum, relativeoffset: GLuint)
{
    let exfn_ = unwrap ext_glVertexArrayVertexAttribIFormatEXT
    exfn_(vaobj, attribindex, size, type, relativeoffset)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexArrayVertexAttribIOffsetEXT = func(vaobj: GLuint, buffer: GLuint, index: GLuint, size: GLint, type: GLenum, stride: GLsizei, offset: GLintptr)
internal var ext_glVertexArrayVertexAttribIOffsetEXT: maybe extType_glVertexArrayVertexAttribIOffsetEXT
public func glVertexArrayVertexAttribIOffsetEXT(vaobj: GLuint, buffer: GLuint, index: GLuint, size: GLint, type: GLenum, stride: GLsizei, offset: GLintptr)
{
    let exfn_ = unwrap ext_glVertexArrayVertexAttribIOffsetEXT
    exfn_(vaobj, buffer, index, size, type, stride, offset)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexArrayVertexAttribLFormatEXT = func(vaobj: GLuint, attribindex: GLuint, size: GLint, type: GLenum, relativeoffset: GLuint)
internal var ext_glVertexArrayVertexAttribLFormatEXT: maybe extType_glVertexArrayVertexAttribLFormatEXT
public func glVertexArrayVertexAttribLFormatEXT(vaobj: GLuint, attribindex: GLuint, size: GLint, type: GLenum, relativeoffset: GLuint)
{
    let exfn_ = unwrap ext_glVertexArrayVertexAttribLFormatEXT
    exfn_(vaobj, attribindex, size, type, relativeoffset)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexArrayVertexAttribLOffsetEXT = func(vaobj: GLuint, buffer: GLuint, index: GLuint, size: GLint, type: GLenum, stride: GLsizei, offset: GLintptr)
internal var ext_glVertexArrayVertexAttribLOffsetEXT: maybe extType_glVertexArrayVertexAttribLOffsetEXT
public func glVertexArrayVertexAttribLOffsetEXT(vaobj: GLuint, buffer: GLuint, index: GLuint, size: GLint, type: GLenum, stride: GLsizei, offset: GLintptr)
{
    let exfn_ = unwrap ext_glVertexArrayVertexAttribLOffsetEXT
    exfn_(vaobj, buffer, index, size, type, stride, offset)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexArrayVertexAttribOffsetEXT = func(vaobj: GLuint, buffer: GLuint, index: GLuint, size: GLint, type: GLenum, normalized: GLboolean, stride: GLsizei, offset: GLintptr)
internal var ext_glVertexArrayVertexAttribOffsetEXT: maybe extType_glVertexArrayVertexAttribOffsetEXT
public func glVertexArrayVertexAttribOffsetEXT(vaobj: GLuint, buffer: GLuint, index: GLuint, size: GLint, type: GLenum, normalized: GLboolean, stride: GLsizei, offset: GLintptr)
{
    let exfn_ = unwrap ext_glVertexArrayVertexAttribOffsetEXT
    exfn_(vaobj, buffer, index, size, type, normalized, stride, offset)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexArrayVertexBindingDivisorEXT = func(vaobj: GLuint, bindingindex: GLuint, divisor: GLuint)
internal var ext_glVertexArrayVertexBindingDivisorEXT: maybe extType_glVertexArrayVertexBindingDivisorEXT
public func glVertexArrayVertexBindingDivisorEXT(vaobj: GLuint, bindingindex: GLuint, divisor: GLuint)
{
    let exfn_ = unwrap ext_glVertexArrayVertexBindingDivisorEXT
    exfn_(vaobj, bindingindex, divisor)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexArrayVertexOffsetEXT = func(vaobj: GLuint, buffer: GLuint, size: GLint, type: GLenum, stride: GLsizei, offset: GLintptr)
internal var ext_glVertexArrayVertexOffsetEXT: maybe extType_glVertexArrayVertexOffsetEXT
public func glVertexArrayVertexOffsetEXT(vaobj: GLuint, buffer: GLuint, size: GLint, type: GLenum, stride: GLsizei, offset: GLintptr)
{
    let exfn_ = unwrap ext_glVertexArrayVertexOffsetEXT
    exfn_(vaobj, buffer, size, type, stride, offset)
}
// swc-format on
// END GENERATED

/* ------------------------- GL_EXT_draw_instanced ------------------------- */

const GL_EXT_draw_instanced = 1

// BEGIN GENERATED ogl.ext.swg 4
// swc-format off

#[Swag.CallingConvention(.C)]
internal alias extType_glDrawArraysInstancedEXT = func(mode: GLenum, start: GLint, count: GLsizei, primcount: GLsizei)
internal var ext_glDrawArraysInstancedEXT: maybe extType_glDrawArraysInstancedEXT
public func glDrawArraysInstancedEXT(mode: GLenum, start: GLint, count: GLsizei, primcount: GLsizei)
{
    let exfn_ = unwrap ext_glDrawArraysInstancedEXT
    exfn_(mode, start, count, primcount)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glDrawElementsInstancedEXT = func(mode: GLenum, count: GLsizei, type: GLenum, indices: maybe *const void, primcount: GLsizei)
internal var ext_glDrawElementsInstancedEXT: maybe extType_glDrawElementsInstancedEXT
public func glDrawElementsInstancedEXT(mode: GLenum, count: GLsizei, type: GLenum, indices: maybe *const void, primcount: GLsizei)
{
    let exfn_ = unwrap ext_glDrawElementsInstancedEXT
    exfn_(mode, count, type, indices, primcount)
}
// swc-format on
// END GENERATED

/* --------------------- GL_EXT_fragment_shading_rate ---------------------- */

const GL_EXT_fragment_shading_rate                                               = 1
const GL_SHADING_RATE_1X1_PIXELS_EXT                                             = 0x96A6
const GL_SHADING_RATE_1X2_PIXELS_EXT                                             = 0x96A7
const GL_SHADING_RATE_2X1_PIXELS_EXT                                             = 0x96A8
const GL_SHADING_RATE_2X2_PIXELS_EXT                                             = 0x96A9
const GL_SHADING_RATE_1X4_PIXELS_EXT                                             = 0x96AA
const GL_SHADING_RATE_4X1_PIXELS_EXT                                             = 0x96AB
const GL_SHADING_RATE_4X2_PIXELS_EXT                                             = 0x96AC
const GL_SHADING_RATE_2X4_PIXELS_EXT                                             = 0x96AD
const GL_SHADING_RATE_4X4_PIXELS_EXT                                             = 0x96AE
const GL_SHADING_RATE_EXT = 0x96D0
const GL_SHADING_RATE_ATTACHMENT_EXT                                             = 0x96D1
const GL_FRAGMENT_SHADING_RATE_COMBINER_OP_KEEP_EXT                              = 0x96D2
const GL_FRAGMENT_SHADING_RATE_COMBINER_OP_REPLACE_EXT                           = 0x96D3
const GL_FRAGMENT_SHADING_RATE_COMBINER_OP_MIN_EXT                               = 0x96D4
const GL_FRAGMENT_SHADING_RATE_COMBINER_OP_MAX_EXT                               = 0x96D5
const GL_FRAGMENT_SHADING_RATE_COMBINER_OP_MUL_EXT                               = 0x96D6
const GL_MIN_FRAGMENT_SHADING_RATE_ATTACHMENT_TEXEL_WIDTH_EXT                    = 0x96D7
const GL_MAX_FRAGMENT_SHADING_RATE_ATTACHMENT_TEXEL_WIDTH_EXT                    = 0x96D8
const GL_MIN_FRAGMENT_SHADING_RATE_ATTACHMENT_TEXEL_HEIGHT_EXT                   = 0x96D9
const GL_MAX_FRAGMENT_SHADING_RATE_ATTACHMENT_TEXEL_HEIGHT_EXT                   = 0x96DA
const GL_MAX_FRAGMENT_SHADING_RATE_ATTACHMENT_TEXEL_ASPECT_RATIO_EXT             = 0x96DB
const GL_MAX_FRAGMENT_SHADING_RATE_ATTACHMENT_LAYERS_EXT                         = 0x96DC
const GL_FRAGMENT_SHADING_RATE_WITH_SHADER_DEPTH_STENCIL_WRITES_SUPPORTED_EXT    = 0x96DD
const GL_FRAGMENT_SHADING_RATE_WITH_SAMPLE_MASK_SUPPORTED_EXT                    = 0x96DE
const GL_FRAGMENT_SHADING_RATE_ATTACHMENT_WITH_DEFAULT_FRAMEBUFFER_SUPPORTED_EXT = 0x96DF
const GL_FRAGMENT_SHADING_RATE_NON_TRIVIAL_COMBINERS_SUPPORTED_EXT               = 0x8F6F
const GL_FRAGMENT_SHADING_RATE_PRIMITIVE_RATE_WITH_MULTI_VIEWPORT_SUPPORTED_EXT  = 0x9780

// BEGIN GENERATED ogl.ext.swg 5
// swc-format off

#[Swag.CallingConvention(.C)]
internal alias extType_glFramebufferShadingRateEXT = func(target: GLenum, attachment: GLenum, texture: GLuint, baseLayer: GLint, numLayers: GLsizei, texelWidth: GLsizei, texelHeight: GLsizei)
internal var ext_glFramebufferShadingRateEXT: maybe extType_glFramebufferShadingRateEXT
public func glFramebufferShadingRateEXT(target: GLenum, attachment: GLenum, texture: GLuint, baseLayer: GLint, numLayers: GLsizei, texelWidth: GLsizei, texelHeight: GLsizei)
{
    let exfn_ = unwrap ext_glFramebufferShadingRateEXT
    exfn_(target, attachment, texture, baseLayer, numLayers, texelWidth, texelHeight)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetFragmentShadingRatesEXT = func(samples: GLsizei, maxCount: GLsizei, count: maybe *GLsizei, shadingRates: maybe *GLenum)
internal var ext_glGetFragmentShadingRatesEXT: maybe extType_glGetFragmentShadingRatesEXT
public func glGetFragmentShadingRatesEXT(samples: GLsizei, maxCount: GLsizei, count: maybe *GLsizei, shadingRates: maybe *GLenum)
{
    let exfn_ = unwrap ext_glGetFragmentShadingRatesEXT
    exfn_(samples, maxCount, count, shadingRates)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glShadingRateCombinerOpsEXT = func(combinerOp0: GLenum, combinerOp1: GLenum)
internal var ext_glShadingRateCombinerOpsEXT: maybe extType_glShadingRateCombinerOpsEXT
public func glShadingRateCombinerOpsEXT(combinerOp0: GLenum, combinerOp1: GLenum)
{
    let exfn_ = unwrap ext_glShadingRateCombinerOpsEXT
    exfn_(combinerOp0, combinerOp1)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glShadingRateEXT = func(rate: GLenum)
internal var ext_glShadingRateEXT: maybe extType_glShadingRateEXT
public func glShadingRateEXT(rate: GLenum)
{
    let exfn_ = unwrap ext_glShadingRateEXT
    exfn_(rate)
}
// swc-format on
// END GENERATED

/* -------------------------- GL_EXT_mesh_shader --------------------------- */

const GL_EXT_mesh_shader                                     = 1
const GL_MESH_SHADER_EXT                                     = 0x9559
const GL_TASK_SHADER_EXT                                     = 0x955A
const GL_MAX_MESH_UNIFORM_BLOCKS_EXT                         = 0x8E60
const GL_MAX_MESH_TEXTURE_IMAGE_UNITS_EXT                    = 0x8E61
const GL_MAX_MESH_IMAGE_UNIFORMS_EXT                         = 0x8E62
const GL_MAX_MESH_UNIFORM_COMPONENTS_EXT                     = 0x8E63
const GL_MAX_MESH_ATOMIC_COUNTER_BUFFERS_EXT                 = 0x8E64
const GL_MAX_MESH_ATOMIC_COUNTERS_EXT                        = 0x8E65
const GL_MAX_MESH_SHADER_STORAGE_BLOCKS_EXT                  = 0x8E66
const GL_MAX_COMBINED_MESH_UNIFORM_COMPONENTS_EXT            = 0x8E67
const GL_MAX_TASK_UNIFORM_BLOCKS_EXT                         = 0x8E68
const GL_MAX_TASK_TEXTURE_IMAGE_UNITS_EXT                    = 0x8E69
const GL_MAX_TASK_IMAGE_UNIFORMS_EXT                         = 0x8E6A
const GL_MAX_TASK_UNIFORM_COMPONENTS_EXT                     = 0x8E6B
const GL_MAX_TASK_ATOMIC_COUNTER_BUFFERS_EXT                 = 0x8E6C
const GL_MAX_TASK_ATOMIC_COUNTERS_EXT                        = 0x8E6D
const GL_MAX_TASK_SHADER_STORAGE_BLOCKS_EXT                  = 0x8E6E
const GL_MAX_COMBINED_TASK_UNIFORM_COMPONENTS_EXT            = 0x8E6F
const GL_MAX_TASK_WORK_GROUP_TOTAL_COUNT_EXT                 = 0x9740
const GL_MAX_MESH_WORK_GROUP_TOTAL_COUNT_EXT                 = 0x9741
const GL_MAX_MESH_WORK_GROUP_INVOCATIONS_EXT                 = 0x9757
const GL_MAX_TASK_WORK_GROUP_INVOCATIONS_EXT                 = 0x9759
const GL_MAX_TASK_PAYLOAD_SIZE_EXT                           = 0x9742
const GL_MAX_TASK_SHARED_MEMORY_SIZE_EXT                     = 0x9743
const GL_MAX_MESH_SHARED_MEMORY_SIZE_EXT                     = 0x9744
const GL_MAX_TASK_PAYLOAD_AND_SHARED_MEMORY_SIZE_EXT         = 0x9745
const GL_MAX_MESH_PAYLOAD_AND_SHARED_MEMORY_SIZE_EXT         = 0x9746
const GL_MAX_MESH_OUTPUT_MEMORY_SIZE_EXT                     = 0x9747
const GL_MAX_MESH_PAYLOAD_AND_OUTPUT_MEMORY_SIZE_EXT         = 0x9748
const GL_MAX_MESH_OUTPUT_VERTICES_EXT                        = 0x9538
const GL_MAX_MESH_OUTPUT_PRIMITIVES_EXT                      = 0x9756
const GL_MAX_MESH_OUTPUT_COMPONENTS_EXT                      = 0x9749
const GL_MAX_MESH_OUTPUT_LAYERS_EXT                          = 0x974A
const GL_MAX_MESH_MULTIVIEW_VIEW_COUNT_EXT                   = 0x9557
const GL_MESH_OUTPUT_PER_VERTEX_GRANULARITY_EXT              = 0x92DF
const GL_MESH_OUTPUT_PER_PRIMITIVE_GRANULARITY_EXT           = 0x9543
const GL_MAX_PREFERRED_TASK_WORK_GROUP_INVOCATIONS_EXT       = 0x974B
const GL_MAX_PREFERRED_MESH_WORK_GROUP_INVOCATIONS_EXT       = 0x974C
const GL_MESH_PREFERS_LOCAL_INVOCATION_VERTEX_OUTPUT_EXT     = 0x974D
const GL_MESH_PREFERS_LOCAL_INVOCATION_PRIMITIVE_OUTPUT_EXT  = 0x974E
const GL_MESH_PREFERS_COMPACT_VERTEX_OUTPUT_EXT              = 0x974F
const GL_MESH_PREFERS_COMPACT_PRIMITIVE_OUTPUT_EXT           = 0x9750
const GL_MAX_TASK_WORK_GROUP_COUNT_EXT                       = 0x9751
const GL_MAX_MESH_WORK_GROUP_COUNT_EXT                       = 0x9752
const GL_MAX_MESH_WORK_GROUP_SIZE_EXT                        = 0x9758
const GL_MAX_TASK_WORK_GROUP_SIZE_EXT                        = 0x975A
const GL_MESH_WORK_GROUP_SIZE_EXT                            = 0x953E
const GL_TASK_WORK_GROUP_SIZE_EXT                            = 0x953F
const GL_MESH_VERTICES_OUT_EXT                               = 0x9579
const GL_MESH_PRIMITIVES_OUT_EXT                             = 0x957A
const GL_MESH_OUTPUT_TYPE_EXT                                = 0x957B
const GL_UNIFORM_BLOCK_REFERENCED_BY_MESH_SHADER_EXT         = 0x959C
const GL_UNIFORM_BLOCK_REFERENCED_BY_TASK_SHADER_EXT         = 0x959D
const GL_REFERENCED_BY_MESH_SHADER_EXT                       = 0x95A0
const GL_REFERENCED_BY_TASK_SHADER_EXT                       = 0x95A1
const GL_TASK_SHADER_INVOCATIONS_EXT                         = 0x9753
const GL_MESH_SHADER_INVOCATIONS_EXT                         = 0x9754
const GL_MESH_PRIMITIVES_GENERATED_EXT                       = 0x9755
const GL_MESH_SHADER_BIT_EXT                                 = 0x00000040
const GL_TASK_SHADER_BIT_EXT                                 = 0x00000080
const GL_MESH_SUBROUTINE_EXT                                 = 0x957C
const GL_TASK_SUBROUTINE_EXT                                 = 0x957D
const GL_MESH_SUBROUTINE_UNIFORM_EXT                         = 0x957E
const GL_TASK_SUBROUTINE_UNIFORM_EXT                         = 0x957F
const GL_ATOMIC_COUNTER_BUFFER_REFERENCED_BY_MESH_SHADER_EXT = 0x959E
const GL_ATOMIC_COUNTER_BUFFER_REFERENCED_BY_TASK_SHADER_EXT = 0x959F

// BEGIN GENERATED ogl.ext.swg 6
// swc-format off

#[Swag.CallingConvention(.C)]
internal alias extType_glDrawMeshTasksEXT = func(num_groups_x: GLuint, num_groups_y: GLuint, num_groups_z: GLuint)
internal var ext_glDrawMeshTasksEXT: maybe extType_glDrawMeshTasksEXT
public func glDrawMeshTasksEXT(num_groups_x: GLuint, num_groups_y: GLuint, num_groups_z: GLuint)
{
    let exfn_ = unwrap ext_glDrawMeshTasksEXT
    exfn_(num_groups_x, num_groups_y, num_groups_z)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glDrawMeshTasksIndirectEXT = func(indirect: GLintptr)
internal var ext_glDrawMeshTasksIndirectEXT: maybe extType_glDrawMeshTasksIndirectEXT
public func glDrawMeshTasksIndirectEXT(indirect: GLintptr)
{
    let exfn_ = unwrap ext_glDrawMeshTasksIndirectEXT
    exfn_(indirect)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMultiDrawMeshTasksIndirectCountEXT = func(indirect: GLintptr, drawcount: GLintptr, maxdrawcount: GLsizei, stride: GLsizei)
internal var ext_glMultiDrawMeshTasksIndirectCountEXT: maybe extType_glMultiDrawMeshTasksIndirectCountEXT
public func glMultiDrawMeshTasksIndirectCountEXT(indirect: GLintptr, drawcount: GLintptr, maxdrawcount: GLsizei, stride: GLsizei)
{
    let exfn_ = unwrap ext_glMultiDrawMeshTasksIndirectCountEXT
    exfn_(indirect, drawcount, maxdrawcount, stride)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMultiDrawMeshTasksIndirectEXT = func(indirect: GLintptr, drawcount: GLsizei, stride: GLsizei)
internal var ext_glMultiDrawMeshTasksIndirectEXT: maybe extType_glMultiDrawMeshTasksIndirectEXT
public func glMultiDrawMeshTasksIndirectEXT(indirect: GLintptr, drawcount: GLsizei, stride: GLsizei)
{
    let exfn_ = unwrap ext_glMultiDrawMeshTasksIndirectEXT
    exfn_(indirect, drawcount, stride)
}
// swc-format on
// END GENERATED

/* ------------- GL_EXT_multiview_tessellation_geometry_shader ------------- */

const GL_EXT_multiview_tessellation_geometry_shader = 1

/* ----------------- GL_EXT_multiview_texture_multisample ------------------ */

const GL_EXT_multiview_texture_multisample = 1

/* --------------------- GL_EXT_multiview_timer_query ---------------------- */

const GL_EXT_multiview_timer_query = 1

/* ---------------------- GL_EXT_polygon_offset_clamp ---------------------- */

const GL_EXT_polygon_offset_clamp = 1
const GL_POLYGON_OFFSET_CLAMP_EXT = 0x8E1B

// BEGIN GENERATED ogl.ext.swg 7
// swc-format off

#[Swag.CallingConvention(.C)]
internal alias extType_glPolygonOffsetClampEXT = func(factor: GLfloat, units: GLfloat, clamp: GLfloat)
internal var ext_glPolygonOffsetClampEXT: maybe extType_glPolygonOffsetClampEXT
public func glPolygonOffsetClampEXT(factor: GLfloat, units: GLfloat, clamp: GLfloat)
{
    let exfn_ = unwrap ext_glPolygonOffsetClampEXT
    exfn_(factor, units, clamp)
}
// swc-format on
// END GENERATED

/* ---------------------- GL_EXT_post_depth_coverage ----------------------- */

const GL_EXT_post_depth_coverage = 1

/* ----------------------- GL_EXT_raster_multisample ----------------------- */

const GL_EXT_raster_multisample                = 1
const GL_RASTER_MULTISAMPLE_EXT                = 0x9327
const GL_RASTER_SAMPLES_EXT                    = 0x9328
const GL_MAX_RASTER_SAMPLES_EXT                = 0x9329
const GL_RASTER_FIXED_SAMPLE_LOCATIONS_EXT     = 0x932A
const GL_MULTISAMPLE_RASTERIZATION_ALLOWED_EXT = 0x932B
const GL_EFFECTIVE_RASTER_SAMPLES_EXT          = 0x932C

// BEGIN GENERATED ogl.ext.swg 8
// swc-format off

#[Swag.CallingConvention(.C)]
internal alias extType_glRasterSamplesEXT = func(samples: GLuint, fixedsamplelocations: GLboolean)
internal var ext_glRasterSamplesEXT: maybe extType_glRasterSamplesEXT
public func glRasterSamplesEXT(samples: GLuint, fixedsamplelocations: GLboolean)
{
    let exfn_ = unwrap ext_glRasterSamplesEXT
    exfn_(samples, fixedsamplelocations)
}
// swc-format on
// END GENERATED

/* -------------------- GL_EXT_separate_shader_objects --------------------- */

const GL_EXT_separate_shader_objects = 1
const GL_ACTIVE_PROGRAM_EXT = 0x8B8D

// BEGIN GENERATED ogl.ext.swg 9
// swc-format off

#[Swag.CallingConvention(.C)]
internal alias extType_glActiveProgramEXT = func(program: GLuint)
internal var ext_glActiveProgramEXT: maybe extType_glActiveProgramEXT
public func glActiveProgramEXT(program: GLuint)
{
    let exfn_ = unwrap ext_glActiveProgramEXT
    exfn_(program)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glCreateShaderProgramEXT = func(type: GLenum, stringValue: maybe *const GLchar)->GLuint
internal var ext_glCreateShaderProgramEXT: maybe extType_glCreateShaderProgramEXT
public func glCreateShaderProgramEXT(type: GLenum, stringValue: maybe *const GLchar)->GLuint
{
    let exfn_ = unwrap ext_glCreateShaderProgramEXT
    return exfn_(type, stringValue)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUseShaderProgramEXT = func(type: GLenum, program: GLuint)
internal var ext_glUseShaderProgramEXT: maybe extType_glUseShaderProgramEXT
public func glUseShaderProgramEXT(type: GLenum, program: GLuint)
{
    let exfn_ = unwrap ext_glUseShaderProgramEXT
    exfn_(type, program)
}
// swc-format on
// END GENERATED

/* -------------------- GL_EXT_shader_framebuffer_fetch -------------------- */

const GL_EXT_shader_framebuffer_fetch         = 1
const GL_FRAGMENT_SHADER_DISCARDS_SAMPLES_EXT = 0x8A52

/* ------------- GL_EXT_shader_framebuffer_fetch_non_coherent -------------- */

const GL_EXT_shader_framebuffer_fetch_non_coherent = 1

// BEGIN GENERATED ogl.ext.swg 10
// swc-format off

#[Swag.CallingConvention(.C)]
internal alias extType_glFramebufferFetchBarrierEXT = func()
internal var ext_glFramebufferFetchBarrierEXT: maybe extType_glFramebufferFetchBarrierEXT
public func glFramebufferFetchBarrierEXT()
{
    let exfn_ = unwrap ext_glFramebufferFetchBarrierEXT
    exfn_()
}
// swc-format on
// END GENERATED

/* ----------------------- GL_EXT_shader_integer_mix ----------------------- */

const GL_EXT_shader_integer_mix = 1

/* -------------------- GL_EXT_texture_compression_s3tc -------------------- */

const GL_EXT_texture_compression_s3tc  = 1
const GL_COMPRESSED_RGB_S3TC_DXT1_EXT  = 0x83F0
const GL_COMPRESSED_RGBA_S3TC_DXT1_EXT = 0x83F1
const GL_COMPRESSED_RGBA_S3TC_DXT3_EXT = 0x83F2
const GL_COMPRESSED_RGBA_S3TC_DXT5_EXT = 0x83F3

/* --------------------- GL_EXT_texture_filter_minmax ---------------------- */

const GL_EXT_texture_filter_minmax  = 1
const GL_TEXTURE_REDUCTION_MODE_EXT = 0x9366
const GL_WEIGHTED_AVERAGE_EXT       = 0x9367

/* -------------------------- GL_EXT_texture_sRGB -------------------------- */

const GL_EXT_texture_sRGB                    = 1
const GL_SRGB_EXT                            = 0x8C40
const GL_SRGB8_EXT                           = 0x8C41
const GL_SRGB_ALPHA_EXT                      = 0x8C42
const GL_SRGB8_ALPHA8_EXT                    = 0x8C43
const GL_COMPRESSED_SRGB_EXT                 = 0x8C48
const GL_COMPRESSED_SRGB_ALPHA_EXT           = 0x8C49
const GL_COMPRESSED_SRGB_S3TC_DXT1_EXT       = 0x8C4C
const GL_COMPRESSED_SRGB_ALPHA_S3TC_DXT1_EXT = 0x8C4D
const GL_COMPRESSED_SRGB_ALPHA_S3TC_DXT3_EXT = 0x8C4E
const GL_COMPRESSED_SRGB_ALPHA_S3TC_DXT5_EXT = 0x8C4F

/* ------------------------ GL_EXT_texture_sRGB_R8 ------------------------- */

const GL_EXT_texture_sRGB_R8 = 1
const GL_SR8_EXT = 0x8FBD

/* ------------------------ GL_EXT_texture_sRGB_RG8 ------------------------ */

const GL_EXT_texture_sRGB_RG8 = 1
const GL_SRG8_EXT = 0x8FBE

/* ---------------------- GL_EXT_texture_sRGB_decode ----------------------- */

const GL_EXT_texture_sRGB_decode = 1
const GL_TEXTURE_SRGB_DECODE_EXT = 0x8A48
const GL_DECODE_EXT              = 0x8A49
const GL_SKIP_DECODE_EXT         = 0x8A4A

/* ----------------------- GL_EXT_texture_shadow_lod ----------------------- */

const GL_EXT_texture_shadow_lod = 1

/* ------------------------ GL_EXT_texture_storage ------------------------- */

const GL_EXT_texture_storage          = 1
const GL_TEXTURE_IMMUTABLE_FORMAT_EXT = 0x912F
const GL_ALPHA8_EXT                   = 0x803C
const GL_LUMINANCE8_EXT               = 0x8040
const GL_LUMINANCE8_ALPHA8_EXT        = 0x8045
const GL_RGBA32F_EXT                  = 0x8814
const GL_RGB32F_EXT                   = 0x8815
const GL_ALPHA32F_EXT                 = 0x8816
const GL_LUMINANCE32F_EXT             = 0x8818
const GL_LUMINANCE_ALPHA32F_EXT       = 0x8819
const GL_RGBA16F_EXT                  = 0x881A
const GL_RGB16F_EXT                   = 0x881B
const GL_ALPHA16F_EXT                 = 0x881C
const GL_LUMINANCE16F_EXT             = 0x881E
const GL_LUMINANCE_ALPHA16F_EXT       = 0x881F
const GL_RGB10_A2_EXT                 = 0x8059
const GL_RGB10_EXT                    = 0x8052
const GL_BGRA8_EXT                    = 0x93A1
const GL_R8_EXT                       = 0x8229
const GL_RG8_EXT                      = 0x822B
const GL_R32F_EXT                     = 0x822E
const GL_RG32F_EXT                    = 0x8230
const GL_R16F_EXT                     = 0x822D
const GL_RG16F_EXT                    = 0x822F

// BEGIN GENERATED ogl.ext.swg 11
// swc-format off

#[Swag.CallingConvention(.C)]
internal alias extType_glTexStorage1DEXT = func(target: GLenum, levels: GLsizei, internalformat: GLenum, width: GLsizei)
internal var ext_glTexStorage1DEXT: maybe extType_glTexStorage1DEXT
public func glTexStorage1DEXT(target: GLenum, levels: GLsizei, internalformat: GLenum, width: GLsizei)
{
    let exfn_ = unwrap ext_glTexStorage1DEXT
    exfn_(target, levels, internalformat, width)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTexStorage2DEXT = func(target: GLenum, levels: GLsizei, internalformat: GLenum, width: GLsizei, height: GLsizei)
internal var ext_glTexStorage2DEXT: maybe extType_glTexStorage2DEXT
public func glTexStorage2DEXT(target: GLenum, levels: GLsizei, internalformat: GLenum, width: GLsizei, height: GLsizei)
{
    let exfn_ = unwrap ext_glTexStorage2DEXT
    exfn_(target, levels, internalformat, width, height)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTexStorage3DEXT = func(target: GLenum, levels: GLsizei, internalformat: GLenum, width: GLsizei, height: GLsizei, depth: GLsizei)
internal var ext_glTexStorage3DEXT: maybe extType_glTexStorage3DEXT
public func glTexStorage3DEXT(target: GLenum, levels: GLsizei, internalformat: GLenum, width: GLsizei, height: GLsizei, depth: GLsizei)
{
    let exfn_ = unwrap ext_glTexStorage3DEXT
    exfn_(target, levels, internalformat, width, height, depth)
}
// swc-format on
// END GENERATED

/* ----------------------- GL_EXT_window_rectangles ------------------------ */

const GL_EXT_window_rectangles     = 1
const GL_INCLUSIVE_EXT             = 0x8F10
const GL_EXCLUSIVE_EXT             = 0x8F11
const GL_WINDOW_RECTANGLE_EXT      = 0x8F12
const GL_WINDOW_RECTANGLE_MODE_EXT = 0x8F13
const GL_MAX_WINDOW_RECTANGLES_EXT = 0x8F14
const GL_NUM_WINDOW_RECTANGLES_EXT = 0x8F15

// BEGIN GENERATED ogl.ext.swg 12
// swc-format off

#[Swag.CallingConvention(.C)]
internal alias extType_glWindowRectanglesEXT = func(mode: GLenum, count: GLsizei, box: maybe *const GLint)
internal var ext_glWindowRectanglesEXT: maybe extType_glWindowRectanglesEXT
public func glWindowRectanglesEXT(mode: GLenum, count: GLsizei, box: maybe *const GLint)
{
    let exfn_ = unwrap ext_glWindowRectanglesEXT
    exfn_(mode, count, box)
}
// swc-format on
// END GENERATED

/* ---------------------- GL_EXT_external_objects ------------------------- */

const GL_EXT_memory_object           = 1
const GL_EXT_semaphore               = 1
const GL_DEDICATED_MEMORY_OBJECT_EXT = 0x9581
const GL_LAYOUT_GENERAL_EXT          = 0x958D
const GL_NUM_DEVICE_UUIDS_EXT        = 0x9596
const GL_DEVICE_UUID_EXT             = 0x9597
const GL_DRIVER_UUID_EXT             = 0x9598

// BEGIN GENERATED ogl.ext.swg 13
// swc-format off

#[Swag.CallingConvention(.C)]
internal alias extType_glGetUnsignedBytevEXT = func(pname: GLenum, data: maybe *GLubyte)
internal var ext_glGetUnsignedBytevEXT: maybe extType_glGetUnsignedBytevEXT
public func glGetUnsignedBytevEXT(pname: GLenum, data: maybe *GLubyte)
{
    let exfn_ = unwrap ext_glGetUnsignedBytevEXT
    exfn_(pname, data)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetUnsignedBytei_vEXT = func(target: GLenum, index: GLuint, data: maybe *GLubyte)
internal var ext_glGetUnsignedBytei_vEXT: maybe extType_glGetUnsignedBytei_vEXT
public func glGetUnsignedBytei_vEXT(target: GLenum, index: GLuint, data: maybe *GLubyte)
{
    let exfn_ = unwrap ext_glGetUnsignedBytei_vEXT
    exfn_(target, index, data)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glCreateMemoryObjectsEXT = func(count: GLsizei, memoryObjects: maybe *GLuint)
internal var ext_glCreateMemoryObjectsEXT: maybe extType_glCreateMemoryObjectsEXT
public func glCreateMemoryObjectsEXT(count: GLsizei, memoryObjects: maybe *GLuint)
{
    let exfn_ = unwrap ext_glCreateMemoryObjectsEXT
    exfn_(count, memoryObjects)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glDeleteMemoryObjectsEXT = func(count: GLsizei, memoryObjects: maybe *const GLuint)
internal var ext_glDeleteMemoryObjectsEXT: maybe extType_glDeleteMemoryObjectsEXT
public func glDeleteMemoryObjectsEXT(count: GLsizei, memoryObjects: maybe *const GLuint)
{
    let exfn_ = unwrap ext_glDeleteMemoryObjectsEXT
    exfn_(count, memoryObjects)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMemoryObjectParameterivEXT = func(memoryObject: GLuint, pname: GLenum, params: maybe *const GLint)
internal var ext_glMemoryObjectParameterivEXT: maybe extType_glMemoryObjectParameterivEXT
public func glMemoryObjectParameterivEXT(memoryObject: GLuint, pname: GLenum, params: maybe *const GLint)
{
    let exfn_ = unwrap ext_glMemoryObjectParameterivEXT
    exfn_(memoryObject, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTexStorageMem2DEXT = func(target: GLenum, levels: GLsizei, internalFormat: GLenum, width: GLsizei, height: GLsizei, memory: GLuint, offset: GLuint64)
internal var ext_glTexStorageMem2DEXT: maybe extType_glTexStorageMem2DEXT
public func glTexStorageMem2DEXT(target: GLenum, levels: GLsizei, internalFormat: GLenum, width: GLsizei, height: GLsizei, memory: GLuint, offset: GLuint64)
{
    let exfn_ = unwrap ext_glTexStorageMem2DEXT
    exfn_(target, levels, internalFormat, width, height, memory, offset)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGenSemaphoresEXT = func(count: GLsizei, semaphores: maybe *GLuint)
internal var ext_glGenSemaphoresEXT: maybe extType_glGenSemaphoresEXT
public func glGenSemaphoresEXT(count: GLsizei, semaphores: maybe *GLuint)
{
    let exfn_ = unwrap ext_glGenSemaphoresEXT
    exfn_(count, semaphores)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glDeleteSemaphoresEXT = func(count: GLsizei, semaphores: maybe *const GLuint)
internal var ext_glDeleteSemaphoresEXT: maybe extType_glDeleteSemaphoresEXT
public func glDeleteSemaphoresEXT(count: GLsizei, semaphores: maybe *const GLuint)
{
    let exfn_ = unwrap ext_glDeleteSemaphoresEXT
    exfn_(count, semaphores)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glWaitSemaphoreEXT = func(semaphore: GLuint, bufferCount: GLuint, buffers: maybe [*] const GLuint, textureCount: GLuint, textures: maybe [*] const GLuint, sourceLayouts: maybe [*] const GLenum)
internal var ext_glWaitSemaphoreEXT: maybe extType_glWaitSemaphoreEXT
public func glWaitSemaphoreEXT(semaphore: GLuint, bufferCount: GLuint, buffers: maybe [*] const GLuint, textureCount: GLuint, textures: maybe [*] const GLuint, sourceLayouts: maybe [*] const GLenum)
{
    let exfn_ = unwrap ext_glWaitSemaphoreEXT
    exfn_(semaphore, bufferCount, buffers, textureCount, textures, sourceLayouts)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glSignalSemaphoreEXT = func(semaphore: GLuint, bufferCount: GLuint, buffers: maybe [*] const GLuint, textureCount: GLuint, textures: maybe [*] const GLuint, destinationLayouts: maybe [*] const GLenum)
internal var ext_glSignalSemaphoreEXT: maybe extType_glSignalSemaphoreEXT
public func glSignalSemaphoreEXT(semaphore: GLuint, bufferCount: GLuint, buffers: maybe [*] const GLuint, textureCount: GLuint, textures: maybe [*] const GLuint, destinationLayouts: maybe [*] const GLenum)
{
    let exfn_ = unwrap ext_glSignalSemaphoreEXT
    exfn_(semaphore, bufferCount, buffers, textureCount, textures, destinationLayouts)
}
// swc-format on
// END GENERATED

/* ------------------- GL_EXT_external_objects_fd ------------------------- */

const GL_EXT_memory_object_fd      = 1
const GL_HANDLE_TYPE_OPAQUE_FD_EXT = 0x9586

// BEGIN GENERATED ogl.ext.swg 14
// swc-format off

#[Swag.CallingConvention(.C)]
internal alias extType_glImportMemoryFdEXT = func(memory: GLuint, size: GLuint64, handleType: GLenum, fd: GLint)
internal var ext_glImportMemoryFdEXT: maybe extType_glImportMemoryFdEXT
public func glImportMemoryFdEXT(memory: GLuint, size: GLuint64, handleType: GLenum, fd: GLint)
{
    let exfn_ = unwrap ext_glImportMemoryFdEXT
    exfn_(memory, size, handleType, fd)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glImportSemaphoreFdEXT = func(semaphore: GLuint, handleType: GLenum, fd: GLint)
internal var ext_glImportSemaphoreFdEXT: maybe extType_glImportSemaphoreFdEXT
public func glImportSemaphoreFdEXT(semaphore: GLuint, handleType: GLenum, fd: GLint)
{
    let exfn_ = unwrap ext_glImportSemaphoreFdEXT
    exfn_(semaphore, handleType, fd)
}
// swc-format on
// END GENERATED

/* ------------------ GL_EXT_external_objects_win32 ----------------------- */

const GL_EXT_memory_object_win32      = 1
const GL_EXT_semaphore_win32          = 1
const GL_HANDLE_TYPE_OPAQUE_WIN32_EXT = 0x9587

// BEGIN GENERATED ogl.ext.swg 15
// swc-format off

#[Swag.CallingConvention(.C)]
internal alias extType_glImportMemoryWin32HandleEXT = func(memory: GLuint, size: GLuint64, handleType: GLenum, handle: maybe *void)
internal var ext_glImportMemoryWin32HandleEXT: maybe extType_glImportMemoryWin32HandleEXT
public func glImportMemoryWin32HandleEXT(memory: GLuint, size: GLuint64, handleType: GLenum, handle: maybe *void)
{
    let exfn_ = unwrap ext_glImportMemoryWin32HandleEXT
    exfn_(memory, size, handleType, handle)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glImportMemoryWin32NameEXT = func(memory: GLuint, size: GLuint64, handleType: GLenum, name: maybe *const void)
internal var ext_glImportMemoryWin32NameEXT: maybe extType_glImportMemoryWin32NameEXT
public func glImportMemoryWin32NameEXT(memory: GLuint, size: GLuint64, handleType: GLenum, name: maybe *const void)
{
    let exfn_ = unwrap ext_glImportMemoryWin32NameEXT
    exfn_(memory, size, handleType, name)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glImportSemaphoreWin32HandleEXT = func(semaphore: GLuint, handleType: GLenum, handle: maybe *void)
internal var ext_glImportSemaphoreWin32HandleEXT: maybe extType_glImportSemaphoreWin32HandleEXT
public func glImportSemaphoreWin32HandleEXT(semaphore: GLuint, handleType: GLenum, handle: maybe *void)
{
    let exfn_ = unwrap ext_glImportSemaphoreWin32HandleEXT
    exfn_(semaphore, handleType, handle)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glImportSemaphoreWin32NameEXT = func(semaphore: GLuint, handleType: GLenum, name: maybe *const void)
internal var ext_glImportSemaphoreWin32NameEXT: maybe extType_glImportSemaphoreWin32NameEXT
public func glImportSemaphoreWin32NameEXT(semaphore: GLuint, handleType: GLenum, name: maybe *const void)
{
    let exfn_ = unwrap ext_glImportSemaphoreWin32NameEXT
    exfn_(semaphore, handleType, name)
}
// swc-format on
// END GENERATED
