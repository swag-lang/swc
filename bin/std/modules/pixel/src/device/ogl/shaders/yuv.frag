#version 330 core
#include base

// A picture the decoder handed over unconverted: full-resolution luma on the brush texture and
// the two chroma planes beside it. Filtering them upsamples the chroma for free, which is
// exactly the two-by-two spread the format defines.
uniform sampler2D inChromaB;
uniform sampler2D inChromaR;
uniform sampler2D inOpacity; // White for an opaque picture.
uniform vec4 yuvLumaRed; // Luma offset, luma scale, red-from-Cr, blue-from-Cb.
uniform vec4 yuvGreen;   // Green-from-Cb, green-from-Cr, then the luma share and the bias of red and blue.

in vec4 vcolor;
in vec2 vuv0;
in vec2 vpaintPos;

out vec4 color;

void main()
{
    // The planes arrive in the order a decoder reconstructs them, first row at the top, while
    // every packed image this renderer uploads is stored bottom-up. The vertex stage resolves
    // uv for the bottom-up case, so the one program that knows the storage class undoes it.
    vec2 uv = vec2(vuv0.x, 1.0 - vuv0.y);

    // A subsampled chroma texel covers two luma texels, and the last one of an odd size goes past
    // the picture.
    ivec2 lumaSize   = textureSize(inTexture0, 0);
    ivec2 chromaSize = textureSize(inChromaB, 0);
    vec2 covered     = vec2(chromaSize.x < lumaSize.x ? 2 * chromaSize.x : lumaSize.x,
                            chromaSize.y < lumaSize.y ? 2 * chromaSize.y : lumaSize.y);
    vec2 chromaUv    = uv * vec2(lumaSize) / covered;

    // Fixed-point terms match Pixel.YuvPlanarView for the range and matrix carried by this texture.
    float luma = texture(inTexture0, uv).r * 255.0;
    float d    = texture(inChromaB, chromaUv).r * 255.0 - 128.0;
    float e    = texture(inChromaR, chromaUv).r * 255.0 - 128.0;
    float c    = max(luma - yuvLumaRed.x, 0.0) * yuvLumaRed.y;

    float side = c * yuvGreen.z + yuvGreen.w;
    vec3 rgb = vec3(side + yuvLumaRed.z * e,
                    c + yuvGreen.x * d + yuvGreen.y * e + 128.0,
                    side + yuvLumaRed.w * d);

    color = vcolor * vec4(clamp(rgb / 256.0, 0.0, 255.0) / 255.0, texture(inOpacity, uv).r);
    applyBlendingMode(color);
}
