#global #[Swag.Proven(.BoundCheck | .Overflow)]
//! Format: Brother PEC thread colors.
//! Role: Maps stitch color indices to opaque RGBA values.
//
// Palette derived from PyEmbroidery at c16d1b46390a1632ee36ff98eb8b3ec01934a8e9.
// https://github.com/EmbroidePy/pyembroidery/blob/c16d1b46390a1632ee36ff98eb8b3ec01934a8e9/pyembroidery/EmbThreadPec.py
//
// MIT License
//
// Copyright (c) 2018
//
// Permission is hereby granted, free of charge, to any person obtaining a copy
// of this software and associated documentation files (the "Software"), to deal
// in the Software without restriction, including without limitation the rights
// to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
// copies of the Software, and to permit persons to whom the Software is
// furnished to do so, subject to the following conditions:
//
// The above copyright notice and this permission notice shall be included in all
// copies or substantial portions of the Software.
//
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
// AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
// SOFTWARE.

#global namespace Pes

internal const BrotherColors: [65] u32 = [
    0xFF000000,     //  0, Unknown
    0xFF7C1F0E,     //  1, Prussian Blue
    0xFFA3550A,     //  2, Blue
    0xFF778700,     //  3, Teal Green
    0xFFAF6B4B,     //  4, Cornflower Blue
    0xFF1F17ED,     //  5, Red
    0xFF005CD1,     //  6, Reddish Brown
    0xFF973691,     //  7, Magenta
    0xFFCB9AE4,     //  8, Light Lilac
    0xFFAC5F91,     //  9, Lilac
    0xFF7DD69E,     // 10, Mint Green
    0xFF00A9E8,     // 11, Deep Gold
    0xFF35BAFE,     // 12, Orange
    0xFF00FFFF,     // 13, Yellow
    0xFF1FBC70,     // 14, Lime Green
    0xFF0098BA,     // 15, Brass
    0xFFA8A8A8,     // 16, Silver
    0xFF006F7D,     // 17, Russet Brown
    0xFFB3FFFF,     // 18, Cream Brown
    0xFF56554F,     // 19, Pewter
    0xFF000000,     // 20, Black
    0xFF913D0B,     // 21, Ultramarine
    0xFF760177,     // 22, Royal Purple
    0xFF333129,     // 23, Dark Gray
    0xFF01132A,     // 24, Dark Brown
    0xFF8A4AF6,     // 25, Deep Rose
    0xFF2476B2,     // 26, Light Brown
    0xFFC5BBFC,     // 27, Salmon Pink
    0xFF0F37FE,     // 28, Vermilion
    0xFFF0F0F0,     // 29, White
    0xFF8A1C6A,     // 30, Violet
    0xFFC4DDA8,     // 31, Seacrest
    0xFFBB8425,     // 32, Sky Blue
    0xFF43B3FE,     // 33, Pumpkin
    0xFF6BF3FF,     // 34, Cream Yellow
    0xFF60A6D0,     // 35, Khaki
    0xFF0054D1,     // 36, Clay Brown
    0xFF49BA66,     // 37, Leaf Green
    0xFF464A13,     // 38, Peacock Blue
    0xFF878787,     // 39, Gray
    0xFFC6CCD8,     // 40, Warm Gray
    0xFF075643,     // 41, Dark Olive
    0xFFDED9FD,     // 42, Flesh Pink
    0xFFBC93F9,     // 43, Pink
    0xFF223800,     // 44, Deep Green
    0xFFD4AFB2,     // 45, Lavender
    0xFFB06A68,     // 46, Wisteria Violet
    0xFFB9E3EF,     // 47, Beige
    0xFF6638F7,     // 48, Carmine
    0xFF644BB5,     // 49, Amber Red
    0xFF1A2B13,     // 50, Olive Green
    0xFF5601C7,     // 51, Dark Fuchsia
    0xFF329EFE,     // 52, Tangerine
    0xFFEBDEA8,     // 53, Light Blue
    0xFF3E6700,     // 54, Emerald Green
    0xFF90294E,     // 55, Purple
    0xFF207E2F,     // 56, Moss Green
    0xFFCCCCFF,     // 57, Flesh Pink
    0xFF11D9FF,     // 58, Harvest Gold
    0xFFA65B09,     // 59, Electric Blue
    0xFF70F9F0,     // 60, Lemon Yellow
    0xFF5BF3E3,     // 61, Fresh Green
    0xFF0099FF,     // 62, Orange
    0xFF8DF0FF,     // 63, Cream Yellow
    0xFFC8C8FF      // 64, Applique
    ]
