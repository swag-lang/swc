#!/usr/bin/env python3
"""Expands dumped Prism shader texts with the Vulkan prelude and compiles them to SPIR-V.

usage: prism-all.py <dump-dir> <out-dir> [--glslang glslangValidator]

Every `<hash>-<kind>.glsl` of the dump holds the text of one stage as the renderer hands it to the
device (kinds: v, f, c, t, m, with an `rq.` prefix on a device with ray queries). The prelude is
the one of Prism's Vulkan device (device/vulkan/pipelines.swg).
"""
import os, re, subprocess, sys

PRELUDE = '''#extension GL_EXT_nonuniform_qualifier : require
#extension GL_EXT_samplerless_texture_functions : require
#define PRISM_VULKAN 1
layout(set = 0, binding = 0) uniform texture2D prismTextures2D[];
layout(set = 0, binding = 0) uniform textureCube prismTexturesCube[];
layout(set = 0, binding = 0) uniform texture3D prismTextures3D[];
layout(set = 0, binding = 0) uniform texture2DArray prismTextures2DArray[];
layout(set = 0, binding = 0) uniform utexture2D prismUTextures2D[];
layout(set = 0, binding = 0) uniform texture2DMS prismTextures2DMS[];
layout(set = 0, binding = 1) uniform sampler prismSamplers[];
#define PRISM_PUSH_CONSTANTS layout(push_constant, std430) uniform PrismPushConstants
#define PRISM_TEXTURE_2D(name)
#define PRISM_TEXTURE_CUBE(name)
#define prismTexture2D(name, textureIndex, samplerIndex) sampler2D(prismTextures2D[nonuniformEXT(textureIndex)], prismSamplers[nonuniformEXT(samplerIndex)])
#define prismTextureCube(name, textureIndex, samplerIndex) samplerCube(prismTexturesCube[nonuniformEXT(textureIndex)], prismSamplers[nonuniformEXT(samplerIndex)])
#define prismTexture2DShadow(textureIndex, samplerIndex) sampler2DShadow(prismTextures2D[nonuniformEXT(textureIndex)], prismSamplers[nonuniformEXT(samplerIndex)])
#define prismTexture3D(textureIndex, samplerIndex) sampler3D(prismTextures3D[nonuniformEXT(textureIndex)], prismSamplers[nonuniformEXT(samplerIndex)])
#define prismTextureArray(textureIndex, samplerIndex) sampler2DArray(prismTextures2DArray[nonuniformEXT(textureIndex)], prismSamplers[nonuniformEXT(samplerIndex)])
#define prismUTexture2D(textureIndex) prismUTextures2D[nonuniformEXT(textureIndex)]
#define prismTexture2DMS(textureIndex) prismTextures2DMS[nonuniformEXT(textureIndex)]
#define PRISM_BUFFER(block) layout(std430, set = 0, binding = 2) buffer block
#define PRISM_BUFFER_INSTANCE(name) name[]
#define prismBuffer(name, index) name[nonuniformEXT(index)]
'''
IMAGE = '''#define PRISM_STORAGE_TEXTURES 1
#define PRISM_IMAGE(format, type, name) layout(set = 0, binding = 3, format) uniform type name[]
#define prismImage(name, index) name[nonuniformEXT(index)]
'''
RAYQUERY = '''#extension GL_EXT_ray_query : require
#define PRISM_RAY_QUERY 1
#define PRISM_ACCELERATION_STRUCTURES(name) layout(set = 0, binding = 4) uniform accelerationStructureEXT name[]
'''
STAGES = {'v': 'vert', 'f': 'frag', 'c': 'comp', 't': 'task', 'm': 'mesh'}


def expand(text, kind):
    ray = kind.startswith('rq.')
    version = '#version 460\n' if ray else '#version 450\n'
    mesh = '#extension GL_EXT_mesh_shader : require\n' if kind[-1] in 'tm' else ''
    body = text.lstrip(' \t\r\n')
    if body.startswith('#version'):
        nl = body.find('\n')
        body = body[nl:] if nl >= 0 else ''
    else:
        body = text
    return version + mesh + PRELUDE + IMAGE + (RAYQUERY if ray else '') + body


def main():
    dump, out = sys.argv[1], sys.argv[2]
    glslang = 'glslangValidator'
    os.makedirs(out, exist_ok=True)
    failed = []
    count = 0
    for name in sorted(os.listdir(dump)):
        m = re.match(r'(\w+)-((?:rq\.)?[vfctm])\.glsl$', name)
        if not m:
            continue
        digest, kind = m.groups()
        text = open(os.path.join(dump, name), encoding='utf-8').read()
        stage = STAGES[kind[-1]]
        base = os.path.join(out, '%s.%s' % (digest, kind))
        src = base + '.' + stage
        open(src, 'w', encoding='utf-8').write(expand(text, kind))
        cmd = [glslang, '-V', '--target-env', 'vulkan1.3', '--amb', '--aml', '-S', stage, src, '-o', base + '.spv']
        r = subprocess.run(cmd, capture_output=True, text=True)
        if r.returncode != 0:
            failed.append((name, (r.stdout + r.stderr).strip()[:400]))
            continue
        count += 1
    print('compiled %d, failed %d' % (count, len(failed)))
    for name, message in failed:
        print('FAILED', name, message)


if __name__ == '__main__':
    main()
