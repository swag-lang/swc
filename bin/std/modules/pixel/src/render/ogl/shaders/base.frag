uniform sampler2D inTexture0;

uniform vec4  boundRect;
uniform float textureW; // texture resolution
uniform float textureH; // texture resolution
uniform vec4  textureRect;
uniform vec4  texturePixelBounds;
uniform float uvMode;
uniform float interpolationMode;

uniform float paintType;
uniform float gradientSpread;
uniform vec2  gradientStart;
uniform vec2  gradientEnd;
uniform vec2  gradientRadius;
uniform vec2  gradientAngles;
uniform int   gradientCount;
uniform float gradientOffsets[8];
uniform vec4  gradientColors[8];
uniform sampler2D gradientTexture;
uniform bool gradientTextureEnabled;
uniform bool  premultiplyBlendSource;
uniform bool  copyMode;

// The clipping region, as coverage per device pixel of the target: 0 leaves the region
// alone, 1 cuts every fragment by it, 2 writes the fragment's own coverage into it.
uniform int       clipMaskMode;
uniform sampler2D clipMask;
uniform vec2      clipMaskSize;

float gradientOffsetAt(int index)
{
    if(gradientTextureEnabled)
        return texelFetch(gradientTexture, ivec2(index, 0), 0).r;
    return gradientOffsets[index];
}

vec4 gradientColorAt(int index)
{
    if(gradientTextureEnabled)
        return texelFetch(gradientTexture, ivec2(index, 1), 0);
    return gradientColors[index];
}

void applyBlendingMode(inout vec4 value)
{
    // Writing a clipping region: the fragment's coverage is what joins the mask.
    if(clipMaskMode == 2)
    {
        value = vec4(value.w);
        return;
    }

    // Painting through one: the region cuts the coverage. A copy has no coverage to cut,
    // so the region decides alone whether the pixel is written.
    if(clipMaskMode == 1)
    {
        float clip = texture(clipMask, gl_FragCoord.xy / clipMaskSize).r;
        if(copyMode)
        {
            if(clip < 0.5)
                discard;
        }
        else
            value.w *= clip;
    }

    if(premultiplyBlendSource)
        value.rgb *= value.a;
}

float applyGradientSpread(float t)
{
    if(gradientSpread < 0.5)
        return clamp(t, 0.0, 1.0);

    if(gradientSpread < 1.5)
        return fract(t);

    float u = fract(t * 0.5) * 2.0;
    return u <= 1.0 ? u : 2.0 - u;
}

vec4 sampleGradientStops(float t)
{
    if(gradientCount <= 0)
        return vec4(1.0);

    t = applyGradientSpread(t);

    // Two-stop gradients are the common case. Skip the dynamic stop loop and avoid
    // loading the first stop again while interpolating between the pair.
    if(gradientCount == 2)
    {
        float lo = gradientOffsetAt(0);
        if(t <= lo)
            return gradientColorAt(0);

        float hi = gradientOffsetAt(1);
        if(t >= hi)
            return gradientColorAt(1);

        vec4 color0 = gradientColorAt(0);
        vec4 color1 = gradientColorAt(1);
        float u = hi == lo ? 1.0 : clamp((t - lo) / (hi - lo), 0.0, 1.0);
        return mix(color0, color1, u);
    }

    if(gradientCount == 3)
    {
        float offset0 = gradientOffsetAt(0);
        if(t <= offset0)
            return gradientColorAt(0);

        float offset1 = gradientOffsetAt(1);
        if(t <= offset1)
        {
            vec4 color0 = gradientColorAt(0);
            vec4 color1 = gradientColorAt(1);
            float u = offset1 == offset0 ? 1.0 : clamp((t - offset0) / (offset1 - offset0), 0.0, 1.0);
            return mix(color0, color1, u);
        }

        float offset2 = gradientOffsetAt(2);
        if(t <= offset2)
        {
            vec4 color1 = gradientColorAt(1);
            vec4 color2 = gradientColorAt(2);
            float u = offset2 == offset1 ? 1.0 : clamp((t - offset1) / (offset2 - offset1), 0.0, 1.0);
            return mix(color1, color2, u);
        }

        return gradientColorAt(2);
    }

    if(gradientCount == 4)
    {
        float offset0 = gradientOffsetAt(0);
        if(t <= offset0)
            return gradientColorAt(0);

        float offset1 = gradientOffsetAt(1);
        if(t <= offset1)
        {
            vec4 color0 = gradientColorAt(0);
            vec4 color1 = gradientColorAt(1);
            float u = offset1 == offset0 ? 1.0 : clamp((t - offset0) / (offset1 - offset0), 0.0, 1.0);
            return mix(color0, color1, u);
        }

        float offset2 = gradientOffsetAt(2);
        if(t <= offset2)
        {
            vec4 color1 = gradientColorAt(1);
            vec4 color2 = gradientColorAt(2);
            float u = offset2 == offset1 ? 1.0 : clamp((t - offset1) / (offset2 - offset1), 0.0, 1.0);
            return mix(color1, color2, u);
        }

        float offset3 = gradientOffsetAt(3);
        if(t <= offset3)
        {
            vec4 color2 = gradientColorAt(2);
            vec4 color3 = gradientColorAt(3);
            float u = offset3 == offset2 ? 1.0 : clamp((t - offset2) / (offset3 - offset2), 0.0, 1.0);
            return mix(color2, color3, u);
        }

        return gradientColorAt(3);
    }

#ifndef SWAG_COMPACT_GRADIENTS
    if(gradientCount == 5)
    {
        float offset0 = gradientOffsetAt(0);
        if(t <= offset0)
            return gradientColorAt(0);

        float offset1 = gradientOffsetAt(1);
        if(t <= offset1)
        {
            vec4 color0 = gradientColorAt(0);
            vec4 color1 = gradientColorAt(1);
            float u = offset1 == offset0 ? 1.0 : clamp((t - offset0) / (offset1 - offset0), 0.0, 1.0);
            return mix(color0, color1, u);
        }

        float offset2 = gradientOffsetAt(2);
        if(t <= offset2)
        {
            vec4 color1 = gradientColorAt(1);
            vec4 color2 = gradientColorAt(2);
            float u = offset2 == offset1 ? 1.0 : clamp((t - offset1) / (offset2 - offset1), 0.0, 1.0);
            return mix(color1, color2, u);
        }

        float offset3 = gradientOffsetAt(3);
        if(t <= offset3)
        {
            vec4 color2 = gradientColorAt(2);
            vec4 color3 = gradientColorAt(3);
            float u = offset3 == offset2 ? 1.0 : clamp((t - offset2) / (offset3 - offset2), 0.0, 1.0);
            return mix(color2, color3, u);
        }

        float offset4 = gradientOffsetAt(4);
        if(t <= offset4)
        {
            vec4 color3 = gradientColorAt(3);
            vec4 color4 = gradientColorAt(4);
            float u = offset4 == offset3 ? 1.0 : clamp((t - offset3) / (offset4 - offset3), 0.0, 1.0);
            return mix(color3, color4, u);
        }

        return gradientColorAt(4);
    }

    if(gradientCount == 6)
    {
        float offset0 = gradientOffsetAt(0);
        if(t <= offset0)
            return gradientColorAt(0);

        float offset1 = gradientOffsetAt(1);
        if(t <= offset1)
        {
            vec4 color0 = gradientColorAt(0);
            vec4 color1 = gradientColorAt(1);
            float u = offset1 == offset0 ? 1.0 : clamp((t - offset0) / (offset1 - offset0), 0.0, 1.0);
            return mix(color0, color1, u);
        }

        float offset2 = gradientOffsetAt(2);
        if(t <= offset2)
        {
            vec4 color1 = gradientColorAt(1);
            vec4 color2 = gradientColorAt(2);
            float u = offset2 == offset1 ? 1.0 : clamp((t - offset1) / (offset2 - offset1), 0.0, 1.0);
            return mix(color1, color2, u);
        }

        float offset3 = gradientOffsetAt(3);
        if(t <= offset3)
        {
            vec4 color2 = gradientColorAt(2);
            vec4 color3 = gradientColorAt(3);
            float u = offset3 == offset2 ? 1.0 : clamp((t - offset2) / (offset3 - offset2), 0.0, 1.0);
            return mix(color2, color3, u);
        }

        float offset4 = gradientOffsetAt(4);
        if(t <= offset4)
        {
            vec4 color3 = gradientColorAt(3);
            vec4 color4 = gradientColorAt(4);
            float u = offset4 == offset3 ? 1.0 : clamp((t - offset3) / (offset4 - offset3), 0.0, 1.0);
            return mix(color3, color4, u);
        }

        float offset5 = gradientOffsetAt(5);
        if(t <= offset5)
        {
            vec4 color4 = gradientColorAt(4);
            vec4 color5 = gradientColorAt(5);
            float u = offset5 == offset4 ? 1.0 : clamp((t - offset4) / (offset5 - offset4), 0.0, 1.0);
            return mix(color4, color5, u);
        }

        return gradientColorAt(5);
    }

    if(gradientCount == 7)
    {
        float offset0 = gradientOffsetAt(0);
        if(t <= offset0)
            return gradientColorAt(0);

        float offset1 = gradientOffsetAt(1);
        if(t <= offset1)
        {
            vec4 color0 = gradientColorAt(0);
            vec4 color1 = gradientColorAt(1);
            float u = offset1 == offset0 ? 1.0 : clamp((t - offset0) / (offset1 - offset0), 0.0, 1.0);
            return mix(color0, color1, u);
        }

        float offset2 = gradientOffsetAt(2);
        if(t <= offset2)
        {
            vec4 color1 = gradientColorAt(1);
            vec4 color2 = gradientColorAt(2);
            float u = offset2 == offset1 ? 1.0 : clamp((t - offset1) / (offset2 - offset1), 0.0, 1.0);
            return mix(color1, color2, u);
        }

        float offset3 = gradientOffsetAt(3);
        if(t <= offset3)
        {
            vec4 color2 = gradientColorAt(2);
            vec4 color3 = gradientColorAt(3);
            float u = offset3 == offset2 ? 1.0 : clamp((t - offset2) / (offset3 - offset2), 0.0, 1.0);
            return mix(color2, color3, u);
        }

        float offset4 = gradientOffsetAt(4);
        if(t <= offset4)
        {
            vec4 color3 = gradientColorAt(3);
            vec4 color4 = gradientColorAt(4);
            float u = offset4 == offset3 ? 1.0 : clamp((t - offset3) / (offset4 - offset3), 0.0, 1.0);
            return mix(color3, color4, u);
        }

        float offset5 = gradientOffsetAt(5);
        if(t <= offset5)
        {
            vec4 color4 = gradientColorAt(4);
            vec4 color5 = gradientColorAt(5);
            float u = offset5 == offset4 ? 1.0 : clamp((t - offset4) / (offset5 - offset4), 0.0, 1.0);
            return mix(color4, color5, u);
        }

        float offset6 = gradientOffsetAt(6);
        if(t <= offset6)
        {
            vec4 color5 = gradientColorAt(5);
            vec4 color6 = gradientColorAt(6);
            float u = offset6 == offset5 ? 1.0 : clamp((t - offset5) / (offset6 - offset5), 0.0, 1.0);
            return mix(color5, color6, u);
        }

        return gradientColorAt(6);
    }

    if(gradientCount == 8)
    {
        float offset0 = gradientOffsetAt(0);
        if(t <= offset0)
            return gradientColorAt(0);

        float offset1 = gradientOffsetAt(1);
        if(t <= offset1)
        {
            vec4 color0 = gradientColorAt(0);
            vec4 color1 = gradientColorAt(1);
            float u = offset1 == offset0 ? 1.0 : clamp((t - offset0) / (offset1 - offset0), 0.0, 1.0);
            return mix(color0, color1, u);
        }

        float offset2 = gradientOffsetAt(2);
        if(t <= offset2)
        {
            vec4 color1 = gradientColorAt(1);
            vec4 color2 = gradientColorAt(2);
            float u = offset2 == offset1 ? 1.0 : clamp((t - offset1) / (offset2 - offset1), 0.0, 1.0);
            return mix(color1, color2, u);
        }

        float offset3 = gradientOffsetAt(3);
        if(t <= offset3)
        {
            vec4 color2 = gradientColorAt(2);
            vec4 color3 = gradientColorAt(3);
            float u = offset3 == offset2 ? 1.0 : clamp((t - offset2) / (offset3 - offset2), 0.0, 1.0);
            return mix(color2, color3, u);
        }

        float offset4 = gradientOffsetAt(4);
        if(t <= offset4)
        {
            vec4 color3 = gradientColorAt(3);
            vec4 color4 = gradientColorAt(4);
            float u = offset4 == offset3 ? 1.0 : clamp((t - offset3) / (offset4 - offset3), 0.0, 1.0);
            return mix(color3, color4, u);
        }

        float offset5 = gradientOffsetAt(5);
        if(t <= offset5)
        {
            vec4 color4 = gradientColorAt(4);
            vec4 color5 = gradientColorAt(5);
            float u = offset5 == offset4 ? 1.0 : clamp((t - offset4) / (offset5 - offset4), 0.0, 1.0);
            return mix(color4, color5, u);
        }

        float offset6 = gradientOffsetAt(6);
        if(t <= offset6)
        {
            vec4 color5 = gradientColorAt(5);
            vec4 color6 = gradientColorAt(6);
            float u = offset6 == offset5 ? 1.0 : clamp((t - offset5) / (offset6 - offset5), 0.0, 1.0);
            return mix(color5, color6, u);
        }

        float offset7 = gradientOffsetAt(7);
        if(t <= offset7)
        {
            vec4 color6 = gradientColorAt(6);
            vec4 color7 = gradientColorAt(7);
            float u = offset7 == offset6 ? 1.0 : clamp((t - offset6) / (offset7 - offset6), 0.0, 1.0);
            return mix(color6, color7, u);
        }

        return gradientColorAt(7);
    }
    if(gradientCount == 9)
    {
        float offset0 = gradientOffsetAt(0);
        if(t <= offset0)
            return gradientColorAt(0);

        float offset1 = gradientOffsetAt(1);
        if(t <= offset1)
        {
            vec4 color0 = gradientColorAt(0);
            vec4 color1 = gradientColorAt(1);
            float u = offset1 == offset0 ? 1.0 : clamp((t - offset0) / (offset1 - offset0), 0.0, 1.0);
            return mix(color0, color1, u);
        }

        float offset2 = gradientOffsetAt(2);
        if(t <= offset2)
        {
            vec4 color1 = gradientColorAt(1);
            vec4 color2 = gradientColorAt(2);
            float u = offset2 == offset1 ? 1.0 : clamp((t - offset1) / (offset2 - offset1), 0.0, 1.0);
            return mix(color1, color2, u);
        }

        float offset3 = gradientOffsetAt(3);
        if(t <= offset3)
        {
            vec4 color2 = gradientColorAt(2);
            vec4 color3 = gradientColorAt(3);
            float u = offset3 == offset2 ? 1.0 : clamp((t - offset2) / (offset3 - offset2), 0.0, 1.0);
            return mix(color2, color3, u);
        }

        float offset4 = gradientOffsetAt(4);
        if(t <= offset4)
        {
            vec4 color3 = gradientColorAt(3);
            vec4 color4 = gradientColorAt(4);
            float u = offset4 == offset3 ? 1.0 : clamp((t - offset3) / (offset4 - offset3), 0.0, 1.0);
            return mix(color3, color4, u);
        }

        float offset5 = gradientOffsetAt(5);
        if(t <= offset5)
        {
            vec4 color4 = gradientColorAt(4);
            vec4 color5 = gradientColorAt(5);
            float u = offset5 == offset4 ? 1.0 : clamp((t - offset4) / (offset5 - offset4), 0.0, 1.0);
            return mix(color4, color5, u);
        }

        float offset6 = gradientOffsetAt(6);
        if(t <= offset6)
        {
            vec4 color5 = gradientColorAt(5);
            vec4 color6 = gradientColorAt(6);
            float u = offset6 == offset5 ? 1.0 : clamp((t - offset5) / (offset6 - offset5), 0.0, 1.0);
            return mix(color5, color6, u);
        }

        float offset7 = gradientOffsetAt(7);
        if(t <= offset7)
        {
            vec4 color6 = gradientColorAt(6);
            vec4 color7 = gradientColorAt(7);
            float u = offset7 == offset6 ? 1.0 : clamp((t - offset6) / (offset7 - offset6), 0.0, 1.0);
            return mix(color6, color7, u);
        }

        float offset8 = gradientOffsetAt(8);
        if(t <= offset8)
        {
            vec4 color7 = gradientColorAt(7);
            vec4 color8 = gradientColorAt(8);
            float u = offset8 == offset7 ? 1.0 : clamp((t - offset7) / (offset8 - offset7), 0.0, 1.0);
            return mix(color7, color8, u);
        }

        return gradientColorAt(8);
    }

    if(gradientCount == 12)
    {
        float offset0 = gradientOffsetAt(0);
        if(t <= offset0)
            return gradientColorAt(0);

        float offset1 = gradientOffsetAt(1);
        if(t <= offset1)
        {
            vec4 color0 = gradientColorAt(0);
            vec4 color1 = gradientColorAt(1);
            float u = offset1 == offset0 ? 1.0 : clamp((t - offset0) / (offset1 - offset0), 0.0, 1.0);
            return mix(color0, color1, u);
        }

        float offset2 = gradientOffsetAt(2);
        if(t <= offset2)
        {
            vec4 color1 = gradientColorAt(1);
            vec4 color2 = gradientColorAt(2);
            float u = offset2 == offset1 ? 1.0 : clamp((t - offset1) / (offset2 - offset1), 0.0, 1.0);
            return mix(color1, color2, u);
        }

        float offset3 = gradientOffsetAt(3);
        if(t <= offset3)
        {
            vec4 color2 = gradientColorAt(2);
            vec4 color3 = gradientColorAt(3);
            float u = offset3 == offset2 ? 1.0 : clamp((t - offset2) / (offset3 - offset2), 0.0, 1.0);
            return mix(color2, color3, u);
        }

        float offset4 = gradientOffsetAt(4);
        if(t <= offset4)
        {
            vec4 color3 = gradientColorAt(3);
            vec4 color4 = gradientColorAt(4);
            float u = offset4 == offset3 ? 1.0 : clamp((t - offset3) / (offset4 - offset3), 0.0, 1.0);
            return mix(color3, color4, u);
        }

        float offset5 = gradientOffsetAt(5);
        if(t <= offset5)
        {
            vec4 color4 = gradientColorAt(4);
            vec4 color5 = gradientColorAt(5);
            float u = offset5 == offset4 ? 1.0 : clamp((t - offset4) / (offset5 - offset4), 0.0, 1.0);
            return mix(color4, color5, u);
        }

        float offset6 = gradientOffsetAt(6);
        if(t <= offset6)
        {
            vec4 color5 = gradientColorAt(5);
            vec4 color6 = gradientColorAt(6);
            float u = offset6 == offset5 ? 1.0 : clamp((t - offset5) / (offset6 - offset5), 0.0, 1.0);
            return mix(color5, color6, u);
        }

        float offset7 = gradientOffsetAt(7);
        if(t <= offset7)
        {
            vec4 color6 = gradientColorAt(6);
            vec4 color7 = gradientColorAt(7);
            float u = offset7 == offset6 ? 1.0 : clamp((t - offset6) / (offset7 - offset6), 0.0, 1.0);
            return mix(color6, color7, u);
        }

        float offset8 = gradientOffsetAt(8);
        if(t <= offset8)
        {
            vec4 color7 = gradientColorAt(7);
            vec4 color8 = gradientColorAt(8);
            float u = offset8 == offset7 ? 1.0 : clamp((t - offset7) / (offset8 - offset7), 0.0, 1.0);
            return mix(color7, color8, u);
        }

        float offset9 = gradientOffsetAt(9);
        if(t <= offset9)
        {
            vec4 color8 = gradientColorAt(8);
            vec4 color9 = gradientColorAt(9);
            float u = offset9 == offset8 ? 1.0 : clamp((t - offset8) / (offset9 - offset8), 0.0, 1.0);
            return mix(color8, color9, u);
        }

        float offset10 = gradientOffsetAt(10);
        if(t <= offset10)
        {
            vec4 color9 = gradientColorAt(9);
            vec4 color10 = gradientColorAt(10);
            float u = offset10 == offset9 ? 1.0 : clamp((t - offset9) / (offset10 - offset9), 0.0, 1.0);
            return mix(color9, color10, u);
        }

        float offset11 = gradientOffsetAt(11);
        if(t <= offset11)
        {
            vec4 color10 = gradientColorAt(10);
            vec4 color11 = gradientColorAt(11);
            float u = offset11 == offset10 ? 1.0 : clamp((t - offset10) / (offset11 - offset10), 0.0, 1.0);
            return mix(color10, color11, u);
        }

        return gradientColorAt(11);
    }

    if(gradientCount == 16)
    {
        float offset0 = gradientOffsetAt(0);
        if(t <= offset0)
            return gradientColorAt(0);

        float offset1 = gradientOffsetAt(1);
        if(t <= offset1)
        {
            vec4 color0 = gradientColorAt(0);
            vec4 color1 = gradientColorAt(1);
            float u = offset1 == offset0 ? 1.0 : clamp((t - offset0) / (offset1 - offset0), 0.0, 1.0);
            return mix(color0, color1, u);
        }

        float offset2 = gradientOffsetAt(2);
        if(t <= offset2)
        {
            vec4 color1 = gradientColorAt(1);
            vec4 color2 = gradientColorAt(2);
            float u = offset2 == offset1 ? 1.0 : clamp((t - offset1) / (offset2 - offset1), 0.0, 1.0);
            return mix(color1, color2, u);
        }

        float offset3 = gradientOffsetAt(3);
        if(t <= offset3)
        {
            vec4 color2 = gradientColorAt(2);
            vec4 color3 = gradientColorAt(3);
            float u = offset3 == offset2 ? 1.0 : clamp((t - offset2) / (offset3 - offset2), 0.0, 1.0);
            return mix(color2, color3, u);
        }

        float offset4 = gradientOffsetAt(4);
        if(t <= offset4)
        {
            vec4 color3 = gradientColorAt(3);
            vec4 color4 = gradientColorAt(4);
            float u = offset4 == offset3 ? 1.0 : clamp((t - offset3) / (offset4 - offset3), 0.0, 1.0);
            return mix(color3, color4, u);
        }

        float offset5 = gradientOffsetAt(5);
        if(t <= offset5)
        {
            vec4 color4 = gradientColorAt(4);
            vec4 color5 = gradientColorAt(5);
            float u = offset5 == offset4 ? 1.0 : clamp((t - offset4) / (offset5 - offset4), 0.0, 1.0);
            return mix(color4, color5, u);
        }

        float offset6 = gradientOffsetAt(6);
        if(t <= offset6)
        {
            vec4 color5 = gradientColorAt(5);
            vec4 color6 = gradientColorAt(6);
            float u = offset6 == offset5 ? 1.0 : clamp((t - offset5) / (offset6 - offset5), 0.0, 1.0);
            return mix(color5, color6, u);
        }

        float offset7 = gradientOffsetAt(7);
        if(t <= offset7)
        {
            vec4 color6 = gradientColorAt(6);
            vec4 color7 = gradientColorAt(7);
            float u = offset7 == offset6 ? 1.0 : clamp((t - offset6) / (offset7 - offset6), 0.0, 1.0);
            return mix(color6, color7, u);
        }

        float offset8 = gradientOffsetAt(8);
        if(t <= offset8)
        {
            vec4 color7 = gradientColorAt(7);
            vec4 color8 = gradientColorAt(8);
            float u = offset8 == offset7 ? 1.0 : clamp((t - offset7) / (offset8 - offset7), 0.0, 1.0);
            return mix(color7, color8, u);
        }

        float offset9 = gradientOffsetAt(9);
        if(t <= offset9)
        {
            vec4 color8 = gradientColorAt(8);
            vec4 color9 = gradientColorAt(9);
            float u = offset9 == offset8 ? 1.0 : clamp((t - offset8) / (offset9 - offset8), 0.0, 1.0);
            return mix(color8, color9, u);
        }

        float offset10 = gradientOffsetAt(10);
        if(t <= offset10)
        {
            vec4 color9 = gradientColorAt(9);
            vec4 color10 = gradientColorAt(10);
            float u = offset10 == offset9 ? 1.0 : clamp((t - offset9) / (offset10 - offset9), 0.0, 1.0);
            return mix(color9, color10, u);
        }

        float offset11 = gradientOffsetAt(11);
        if(t <= offset11)
        {
            vec4 color10 = gradientColorAt(10);
            vec4 color11 = gradientColorAt(11);
            float u = offset11 == offset10 ? 1.0 : clamp((t - offset10) / (offset11 - offset10), 0.0, 1.0);
            return mix(color10, color11, u);
        }

        float offset12 = gradientOffsetAt(12);
        if(t <= offset12)
        {
            vec4 color11 = gradientColorAt(11);
            vec4 color12 = gradientColorAt(12);
            float u = offset12 == offset11 ? 1.0 : clamp((t - offset11) / (offset12 - offset11), 0.0, 1.0);
            return mix(color11, color12, u);
        }

        float offset13 = gradientOffsetAt(13);
        if(t <= offset13)
        {
            vec4 color12 = gradientColorAt(12);
            vec4 color13 = gradientColorAt(13);
            float u = offset13 == offset12 ? 1.0 : clamp((t - offset12) / (offset13 - offset12), 0.0, 1.0);
            return mix(color12, color13, u);
        }

        float offset14 = gradientOffsetAt(14);
        if(t <= offset14)
        {
            vec4 color13 = gradientColorAt(13);
            vec4 color14 = gradientColorAt(14);
            float u = offset14 == offset13 ? 1.0 : clamp((t - offset13) / (offset14 - offset13), 0.0, 1.0);
            return mix(color13, color14, u);
        }

        float offset15 = gradientOffsetAt(15);
        if(t <= offset15)
        {
            vec4 color14 = gradientColorAt(14);
            vec4 color15 = gradientColorAt(15);
            float u = offset15 == offset14 ? 1.0 : clamp((t - offset14) / (offset15 - offset14), 0.0, 1.0);
            return mix(color14, color15, u);
        }

        return gradientColorAt(15);
    }
#endif

    float firstOffset = gradientOffsetAt(0);
    vec4 firstColor = gradientColorAt(0);
    if(t <= firstOffset)
        return firstColor;

    for(int i = 1; i < gradientCount; ++i)
    {
        float offset = gradientOffsetAt(i);

        if(t <= offset)
        {
            float lo = gradientOffsetAt(i - 1);
            float hi = offset;
            vec4 color0 = gradientColorAt(i - 1);
            vec4 color1 = gradientColorAt(i);
            float u  = hi == lo ? 1.0 : clamp((t - lo) / (hi - lo), 0.0, 1.0);
            return mix(color0, color1, u);
        }
    }

    return gradientColorAt(gradientCount - 1);
}

vec2 subRectPixelMin()
{
    return texturePixelBounds.xy;
}

vec2 subRectPixelMax()
{
    return texturePixelBounds.zw;
}

vec2 subRectUVFromPixel(vec2 p)
{
    return vec2((p.x + 0.5) / textureW, 1.0 - (p.y + 0.5) / textureH);
}

vec2 subRectPixelFromPaint(vec2 paintPos)
{
    vec2 minP = subRectPixelMin();
    vec2 maxP = subRectPixelMax();
    vec2 size = max(maxP - minP + 1.0, vec2(1.0));
    vec2 dst  = max(boundRect.zw - boundRect.xy, vec2(0.000001));
    vec2 t    = clamp((paintPos - boundRect.xy) / dst, vec2(0.0), vec2(1.0));
    return minP + t * size - 0.5;
}

vec4 sampleSubRectNearest(vec2 paintPos)
{
    vec2 minP = subRectPixelMin();
    vec2 maxP = subRectPixelMax();
    vec2 p    = subRectPixelFromPaint(paintPos);
    p = clamp(floor(p + 0.5), minP, maxP);
    return texture(inTexture0, subRectUVFromPixel(p));
}

vec4 sampleSubRectLinear(vec2 paintPos)
{
    vec2 minP = subRectPixelMin();
    vec2 maxP = subRectPixelMax();
    vec2 p    = subRectPixelFromPaint(paintPos);
    p = clamp(p, minP, maxP);

    // Linear brushes already bind GL_LINEAR. Clamp to the source texel centers before
    // sampling, so the hardware filters once without bleeding into neighboring atlas cells.
    return texture(inTexture0, subRectUVFromPixel(p));
}

// Sharp bilinear: nearest sampling with exactly one device pixel of smoothing at
// each texel boundary. At a fractional content scale, true bilinear spreads a
// one-texel tile border across several device pixels and washes it out, while pure
// nearest drops or doubles texels; this keeps texel edges crisp at any scale and
// degrades to bilinear where the mapping minifies.
vec4 sampleSubRectSharp(vec2 paintPos)
{
    vec2 minP = subRectPixelMin();
    vec2 maxP = subRectPixelMax();
    vec2 p    = subRectPixelFromPaint(paintPos);
    p = clamp(p, minP, maxP);

    vec2 p0 = clamp(floor(p), minP, maxP);
    vec2 p1 = clamp(p0 + 1.0, minP, maxP);

    vec2 w = clamp(fwidth(p), vec2(0.0001), vec2(1.0));
    vec2 f = clamp((p - p0 - 0.5) / w + 0.5, vec2(0.0), vec2(1.0));

    vec4 c00 = texture(inTexture0, subRectUVFromPixel(p0));
    vec4 c10 = texture(inTexture0, subRectUVFromPixel(vec2(p1.x, p0.y)));
    vec4 c01 = texture(inTexture0, subRectUVFromPixel(vec2(p0.x, p1.y)));
    vec4 c11 = texture(inTexture0, subRectUVFromPixel(p1));

    return mix(mix(c00, c10, f.x), mix(c01, c11, f.x), f.y);
}

vec4 sampleTexture(vec2 paintPos, vec2 uv)
{
    if(uvMode > 0.5 && uvMode < 1.5)
    {
        if(interpolationMode < 0.5)
            return sampleSubRectNearest(paintPos);

        if(interpolationMode < 1.5)
            return sampleSubRectLinear(paintPos);

        return sampleSubRectSharp(paintPos);
    }

    return texture(inTexture0, uv);
}

vec4 samplePaint(vec2 paintPos, vec2 uv)
{
    // A solid brush carries all its color in the vertices; its bound white texture is
    // only compatibility state for custom programs, not a source that needs sampling.
    if(paintType < 0.5)
        return vec4(1.0);

    if(paintType < 2.5)
        return sampleTexture(paintPos, uv);

    if(paintType < 3.5)
    {
        vec2  axis = gradientEnd - gradientStart;
        float len2 = dot(axis, axis);
        float t    = len2 <= 0.000001 ? 0.0 : dot(paintPos - gradientStart, axis) / len2;
        return sampleGradientStops(t);
    }

    if(paintType < 4.5)
    {
        float radius = max(gradientRadius.y - gradientRadius.x, 0.000001);
        float t      = (length(paintPos - gradientStart) - gradientRadius.x) / radius;
        return sampleGradientStops(t);
    }

    float span  = gradientAngles.y - gradientAngles.x;
    span        = abs(span) <= 0.000001 ? 6.28318530718 : span;
    float angle = atan(paintPos.y - gradientStart.y, paintPos.x - gradientStart.x);
    float t     = (angle - gradientAngles.x) / span;
    return sampleGradientStops(t);
}
