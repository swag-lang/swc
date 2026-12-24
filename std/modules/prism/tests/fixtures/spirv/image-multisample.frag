#version 450
// Multisampled image: fetch of one sample and the size and sample count queries.
layout(set = 0, binding = 0) uniform sampler2DMS tex;
layout(location = 0) flat in int sampleIndex;
layout(location = 0) out vec4 fetched;
layout(location = 1) out ivec4 sizes;

void main()
{
    fetched = texelFetch(tex, ivec2(1, 0), sampleIndex);
    sizes   = ivec4(textureSize(tex), textureSamples(tex), 0);
}
