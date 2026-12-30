#global #[Swag.StrictSafety, Swag.NeverLocks]

//! Format: X.Org RGB color specifications for XPM.
//! Role: Resolves named and hexadecimal X11 colors without a display server.
//
// Derived from the X.Org rgb.txt database at 41599a3703e7b95c73a44c548d2ba074aa3eb3d8.
// https://github.com/freedesktop-unofficial-mirror/xorg__app__rgb/tree/41599a3703e7b95c73a44c548d2ba074aa3eb3d8
//
// Copyright 1985, 1989, 1998  The Open Group
//
// Permission to use, copy, modify, distribute, and sell this software and its
// documentation for any purpose is hereby granted without fee, provided that
// the above copyright notice appear in all copies and that both that
// copyright notice and this permission notice appear in supporting
// documentation.
//
// The above copyright notice and this permission notice shall be included
// in all copies or substantial portions of the Software.
//
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS
// OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF
// MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.
// IN NO EVENT SHALL THE OPEN GROUP BE LIABLE FOR ANY CLAIM, DAMAGES OR
// OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE,
// ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR
// OTHER DEALINGS IN THE SOFTWARE.
//
// Except as contained in this notice, the name of The Open Group shall
// not be used in advertising or otherwise to promote the sale, use or
// other dealings in this Software without prior written authorization
// from The Open Group.
//
// Copyright (c) 1994, 2008, Oracle and/or its affiliates. All rights reserved.
//
// Permission is hereby granted, free of charge, to any person obtaining a
// copy of this software and associated documentation files (the "Software"),
// to deal in the Software without restriction, including without limitation
// the rights to use, copy, modify, merge, publish, distribute, sublicense,
// and/or sell copies of the Software, and to permit persons to whom the
// Software is furnished to do so, subject to the following conditions:
//
// The above copyright notice and this permission notice (including the next
// paragraph) shall be included in all copies or substantial portions of the
// Software.
//
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.  IN NO EVENT SHALL
// THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING
// FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER
// DEALINGS IN THE SOFTWARE.

#global namespace Xpm

using Swag, Core, Core.Errors

private const Gray: [101] u8 = [
    0, 3, 5, 8, 10, 13, 15, 18, 20, 23, 26, 28, 31, 33, 36, 38,
    41, 43, 46, 48, 51, 54, 56, 59, 61, 64, 66, 69, 71, 74, 77, 79,
    82, 84, 87, 89, 92, 94, 97, 99, 102, 105, 107, 110, 112, 115, 117, 120,
    122, 125, 127, 130, 133, 135, 138, 140, 143, 145, 148, 150, 153, 156, 158, 161,
    163, 166, 168, 171, 173, 176, 179, 181, 184, 186, 189, 191, 194, 196, 199, 201,
    204, 207, 209, 212, 214, 217, 219, 222, 224, 227, 229, 232, 235, 237, 240, 242,
    245, 247, 250, 252, 255]

private const Colors: [474] struct {name: string, value: u32} = [
    {"aliceblue",            0xFFFFF8F0},
    {"antiquewhite",         0xFFD7EBFA},
    {"antiquewhite1",        0xFFDBEFFF},
    {"antiquewhite2",        0xFFCCDFEE},
    {"antiquewhite3",        0xFFB0C0CD},
    {"antiquewhite4",        0xFF78838B},
    {"aqua",                 0xFFFFFF00},
    {"aquamarine",           0xFFD4FF7F},
    {"aquamarine1",          0xFFD4FF7F},
    {"aquamarine2",          0xFFC6EE76},
    {"aquamarine3",          0xFFAACD66},
    {"aquamarine4",          0xFF748B45},
    {"azure",                0xFFFFFFF0},
    {"azure1",               0xFFFFFFF0},
    {"azure2",               0xFFEEEEE0},
    {"azure3",               0xFFCDCDC1},
    {"azure4",               0xFF8B8B83},
    {"beige",                0xFFDCF5F5},
    {"bisque",               0xFFC4E4FF},
    {"bisque1",              0xFFC4E4FF},
    {"bisque2",              0xFFB7D5EE},
    {"bisque3",              0xFF9EB7CD},
    {"bisque4",              0xFF6B7D8B},
    {"black",                0xFF000000},
    {"blanchedalmond",       0xFFCDEBFF},
    {"blue",                 0xFFFF0000},
    {"blue1",                0xFFFF0000},
    {"blue2",                0xFFEE0000},
    {"blue3",                0xFFCD0000},
    {"blue4",                0xFF8B0000},
    {"blueviolet",           0xFFE22B8A},
    {"brown",                0xFF2A2AA5},
    {"brown1",               0xFF4040FF},
    {"brown2",               0xFF3B3BEE},
    {"brown3",               0xFF3333CD},
    {"brown4",               0xFF23238B},
    {"burlywood",            0xFF87B8DE},
    {"burlywood1",           0xFF9BD3FF},
    {"burlywood2",           0xFF91C5EE},
    {"burlywood3",           0xFF7DAACD},
    {"burlywood4",           0xFF55738B},
    {"cadetblue",            0xFFA09E5F},
    {"cadetblue1",           0xFFFFF598},
    {"cadetblue2",           0xFFEEE58E},
    {"cadetblue3",           0xFFCDC57A},
    {"cadetblue4",           0xFF8B8653},
    {"chartreuse",           0xFF00FF7F},
    {"chartreuse1",          0xFF00FF7F},
    {"chartreuse2",          0xFF00EE76},
    {"chartreuse3",          0xFF00CD66},
    {"chartreuse4",          0xFF008B45},
    {"chocolate",            0xFF1E69D2},
    {"chocolate1",           0xFF247FFF},
    {"chocolate2",           0xFF2176EE},
    {"chocolate3",           0xFF1D66CD},
    {"chocolate4",           0xFF13458B},
    {"coral",                0xFF507FFF},
    {"coral1",               0xFF5672FF},
    {"coral2",               0xFF506AEE},
    {"coral3",               0xFF455BCD},
    {"coral4",               0xFF2F3E8B},
    {"cornflowerblue",       0xFFED9564},
    {"cornsilk",             0xFFDCF8FF},
    {"cornsilk1",            0xFFDCF8FF},
    {"cornsilk2",            0xFFCDE8EE},
    {"cornsilk3",            0xFFB1C8CD},
    {"cornsilk4",            0xFF78888B},
    {"crimson",              0xFF3C14DC},
    {"cyan",                 0xFFFFFF00},
    {"cyan1",                0xFFFFFF00},
    {"cyan2",                0xFFEEEE00},
    {"cyan3",                0xFFCDCD00},
    {"cyan4",                0xFF8B8B00},
    {"darkblue",             0xFF8B0000},
    {"darkcyan",             0xFF8B8B00},
    {"darkgoldenrod",        0xFF0B86B8},
    {"darkgoldenrod1",       0xFF0FB9FF},
    {"darkgoldenrod2",       0xFF0EADEE},
    {"darkgoldenrod3",       0xFF0C95CD},
    {"darkgoldenrod4",       0xFF08658B},
    {"darkgray",             0xFFA9A9A9},
    {"darkgreen",            0xFF006400},
    {"darkgrey",             0xFFA9A9A9},
    {"darkkhaki",            0xFF6BB7BD},
    {"darkmagenta",          0xFF8B008B},
    {"darkolivegreen",       0xFF2F6B55},
    {"darkolivegreen1",      0xFF70FFCA},
    {"darkolivegreen2",      0xFF68EEBC},
    {"darkolivegreen3",      0xFF5ACDA2},
    {"darkolivegreen4",      0xFF3D8B6E},
    {"darkorange",           0xFF008CFF},
    {"darkorange1",          0xFF007FFF},
    {"darkorange2",          0xFF0076EE},
    {"darkorange3",          0xFF0066CD},
    {"darkorange4",          0xFF00458B},
    {"darkorchid",           0xFFCC3299},
    {"darkorchid1",          0xFFFF3EBF},
    {"darkorchid2",          0xFFEE3AB2},
    {"darkorchid3",          0xFFCD329A},
    {"darkorchid4",          0xFF8B2268},
    {"darkred",              0xFF00008B},
    {"darksalmon",           0xFF7A96E9},
    {"darkseagreen",         0xFF8FBC8F},
    {"darkseagreen1",        0xFFC1FFC1},
    {"darkseagreen2",        0xFFB4EEB4},
    {"darkseagreen3",        0xFF9BCD9B},
    {"darkseagreen4",        0xFF698B69},
    {"darkslateblue",        0xFF8B3D48},
    {"darkslategray",        0xFF4F4F2F},
    {"darkslategray1",       0xFFFFFF97},
    {"darkslategray2",       0xFFEEEE8D},
    {"darkslategray3",       0xFFCDCD79},
    {"darkslategray4",       0xFF8B8B52},
    {"darkslategrey",        0xFF4F4F2F},
    {"darkturquoise",        0xFFD1CE00},
    {"darkviolet",           0xFFD30094},
    {"deeppink",             0xFF9314FF},
    {"deeppink1",            0xFF9314FF},
    {"deeppink2",            0xFF8912EE},
    {"deeppink3",            0xFF7610CD},
    {"deeppink4",            0xFF500A8B},
    {"deepskyblue",          0xFFFFBF00},
    {"deepskyblue1",         0xFFFFBF00},
    {"deepskyblue2",         0xFFEEB200},
    {"deepskyblue3",         0xFFCD9A00},
    {"deepskyblue4",         0xFF8B6800},
    {"dimgray",              0xFF696969},
    {"dimgrey",              0xFF696969},
    {"dodgerblue",           0xFFFF901E},
    {"dodgerblue1",          0xFFFF901E},
    {"dodgerblue2",          0xFFEE861C},
    {"dodgerblue3",          0xFFCD7418},
    {"dodgerblue4",          0xFF8B4E10},
    {"firebrick",            0xFF2222B2},
    {"firebrick1",           0xFF3030FF},
    {"firebrick2",           0xFF2C2CEE},
    {"firebrick3",           0xFF2626CD},
    {"firebrick4",           0xFF1A1A8B},
    {"floralwhite",          0xFFF0FAFF},
    {"forestgreen",          0xFF228B22},
    {"fuchsia",              0xFFFF00FF},
    {"gainsboro",            0xFFDCDCDC},
    {"ghostwhite",           0xFFFFF8F8},
    {"gold",                 0xFF00D7FF},
    {"gold1",                0xFF00D7FF},
    {"gold2",                0xFF00C9EE},
    {"gold3",                0xFF00ADCD},
    {"gold4",                0xFF00758B},
    {"goldenrod",            0xFF20A5DA},
    {"goldenrod1",           0xFF25C1FF},
    {"goldenrod2",           0xFF22B4EE},
    {"goldenrod3",           0xFF1D9BCD},
    {"goldenrod4",           0xFF14698B},
    {"gray",                 0xFFBEBEBE},
    {"green",                0xFF00FF00},
    {"green1",               0xFF00FF00},
    {"green2",               0xFF00EE00},
    {"green3",               0xFF00CD00},
    {"green4",               0xFF008B00},
    {"greenyellow",          0xFF2FFFAD},
    {"grey",                 0xFFBEBEBE},
    {"honeydew",             0xFFF0FFF0},
    {"honeydew1",            0xFFF0FFF0},
    {"honeydew2",            0xFFE0EEE0},
    {"honeydew3",            0xFFC1CDC1},
    {"honeydew4",            0xFF838B83},
    {"hotpink",              0xFFB469FF},
    {"hotpink1",             0xFFB46EFF},
    {"hotpink2",             0xFFA76AEE},
    {"hotpink3",             0xFF9060CD},
    {"hotpink4",             0xFF623A8B},
    {"indianred",            0xFF5C5CCD},
    {"indianred1",           0xFF6A6AFF},
    {"indianred2",           0xFF6363EE},
    {"indianred3",           0xFF5555CD},
    {"indianred4",           0xFF3A3A8B},
    {"indigo",               0xFF82004B},
    {"ivory",                0xFFF0FFFF},
    {"ivory1",               0xFFF0FFFF},
    {"ivory2",               0xFFE0EEEE},
    {"ivory3",               0xFFC1CDCD},
    {"ivory4",               0xFF838B8B},
    {"khaki",                0xFF8CE6F0},
    {"khaki1",               0xFF8FF6FF},
    {"khaki2",               0xFF85E6EE},
    {"khaki3",               0xFF73C6CD},
    {"khaki4",               0xFF4E868B},
    {"lavender",             0xFFFAE6E6},
    {"lavenderblush",        0xFFF5F0FF},
    {"lavenderblush1",       0xFFF5F0FF},
    {"lavenderblush2",       0xFFE5E0EE},
    {"lavenderblush3",       0xFFC5C1CD},
    {"lavenderblush4",       0xFF86838B},
    {"lawngreen",            0xFF00FC7C},
    {"lemonchiffon",         0xFFCDFAFF},
    {"lemonchiffon1",        0xFFCDFAFF},
    {"lemonchiffon2",        0xFFBFE9EE},
    {"lemonchiffon3",        0xFFA5C9CD},
    {"lemonchiffon4",        0xFF70898B},
    {"lightblue",            0xFFE6D8AD},
    {"lightblue1",           0xFFFFEFBF},
    {"lightblue2",           0xFFEEDFB2},
    {"lightblue3",           0xFFCDC09A},
    {"lightblue4",           0xFF8B8368},
    {"lightcoral",           0xFF8080F0},
    {"lightcyan",            0xFFFFFFE0},
    {"lightcyan1",           0xFFFFFFE0},
    {"lightcyan2",           0xFFEEEED1},
    {"lightcyan3",           0xFFCDCDB4},
    {"lightcyan4",           0xFF8B8B7A},
    {"lightgoldenrod",       0xFF82DDEE},
    {"lightgoldenrod1",      0xFF8BECFF},
    {"lightgoldenrod2",      0xFF82DCEE},
    {"lightgoldenrod3",      0xFF70BECD},
    {"lightgoldenrod4",      0xFF4C818B},
    {"lightgoldenrodyellow", 0xFFD2FAFA},
    {"lightgray",            0xFFD3D3D3},
    {"lightgreen",           0xFF90EE90},
    {"lightgrey",            0xFFD3D3D3},
    {"lightpink",            0xFFC1B6FF},
    {"lightpink1",           0xFFB9AEFF},
    {"lightpink2",           0xFFADA2EE},
    {"lightpink3",           0xFF958CCD},
    {"lightpink4",           0xFF655F8B},
    {"lightsalmon",          0xFF7AA0FF},
    {"lightsalmon1",         0xFF7AA0FF},
    {"lightsalmon2",         0xFF7295EE},
    {"lightsalmon3",         0xFF6281CD},
    {"lightsalmon4",         0xFF42578B},
    {"lightseagreen",        0xFFAAB220},
    {"lightskyblue",         0xFFFACE87},
    {"lightskyblue1",        0xFFFFE2B0},
    {"lightskyblue2",        0xFFEED3A4},
    {"lightskyblue3",        0xFFCDB68D},
    {"lightskyblue4",        0xFF8B7B60},
    {"lightslateblue",       0xFFFF7084},
    {"lightslategray",       0xFF998877},
    {"lightslategrey",       0xFF998877},
    {"lightsteelblue",       0xFFDEC4B0},
    {"lightsteelblue1",      0xFFFFE1CA},
    {"lightsteelblue2",      0xFFEED2BC},
    {"lightsteelblue3",      0xFFCDB5A2},
    {"lightsteelblue4",      0xFF8B7B6E},
    {"lightyellow",          0xFFE0FFFF},
    {"lightyellow1",         0xFFE0FFFF},
    {"lightyellow2",         0xFFD1EEEE},
    {"lightyellow3",         0xFFB4CDCD},
    {"lightyellow4",         0xFF7A8B8B},
    {"lime",                 0xFF00FF00},
    {"limegreen",            0xFF32CD32},
    {"linen",                0xFFE6F0FA},
    {"magenta",              0xFFFF00FF},
    {"magenta1",             0xFFFF00FF},
    {"magenta2",             0xFFEE00EE},
    {"magenta3",             0xFFCD00CD},
    {"magenta4",             0xFF8B008B},
    {"maroon",               0xFF6030B0},
    {"maroon1",              0xFFB334FF},
    {"maroon2",              0xFFA730EE},
    {"maroon3",              0xFF9029CD},
    {"maroon4",              0xFF621C8B},
    {"mediumaquamarine",     0xFFAACD66},
    {"mediumblue",           0xFFCD0000},
    {"mediumorchid",         0xFFD355BA},
    {"mediumorchid1",        0xFFFF66E0},
    {"mediumorchid2",        0xFFEE5FD1},
    {"mediumorchid3",        0xFFCD52B4},
    {"mediumorchid4",        0xFF8B377A},
    {"mediumpurple",         0xFFDB7093},
    {"mediumpurple1",        0xFFFF82AB},
    {"mediumpurple2",        0xFFEE799F},
    {"mediumpurple3",        0xFFCD6889},
    {"mediumpurple4",        0xFF8B475D},
    {"mediumseagreen",       0xFF71B33C},
    {"mediumslateblue",      0xFFEE687B},
    {"mediumspringgreen",    0xFF9AFA00},
    {"mediumturquoise",      0xFFCCD148},
    {"mediumvioletred",      0xFF8515C7},
    {"midnightblue",         0xFF701919},
    {"mintcream",            0xFFFAFFF5},
    {"mistyrose",            0xFFE1E4FF},
    {"mistyrose1",           0xFFE1E4FF},
    {"mistyrose2",           0xFFD2D5EE},
    {"mistyrose3",           0xFFB5B7CD},
    {"mistyrose4",           0xFF7B7D8B},
    {"moccasin",             0xFFB5E4FF},
    {"navajowhite",          0xFFADDEFF},
    {"navajowhite1",         0xFFADDEFF},
    {"navajowhite2",         0xFFA1CFEE},
    {"navajowhite3",         0xFF8BB3CD},
    {"navajowhite4",         0xFF5E798B},
    {"navy",                 0xFF800000},
    {"navyblue",             0xFF800000},
    {"oldlace",              0xFFE6F5FD},
    {"olive",                0xFF008080},
    {"olivedrab",            0xFF238E6B},
    {"olivedrab1",           0xFF3EFFC0},
    {"olivedrab2",           0xFF3AEEB3},
    {"olivedrab3",           0xFF32CD9A},
    {"olivedrab4",           0xFF228B69},
    {"orange",               0xFF00A5FF},
    {"orange1",              0xFF00A5FF},
    {"orange2",              0xFF009AEE},
    {"orange3",              0xFF0085CD},
    {"orange4",              0xFF005A8B},
    {"orangered",            0xFF0045FF},
    {"orangered1",           0xFF0045FF},
    {"orangered2",           0xFF0040EE},
    {"orangered3",           0xFF0037CD},
    {"orangered4",           0xFF00258B},
    {"orchid",               0xFFD670DA},
    {"orchid1",              0xFFFA83FF},
    {"orchid2",              0xFFE97AEE},
    {"orchid3",              0xFFC969CD},
    {"orchid4",              0xFF89478B},
    {"palegoldenrod",        0xFFAAE8EE},
    {"palegreen",            0xFF98FB98},
    {"palegreen1",           0xFF9AFF9A},
    {"palegreen2",           0xFF90EE90},
    {"palegreen3",           0xFF7CCD7C},
    {"palegreen4",           0xFF548B54},
    {"paleturquoise",        0xFFEEEEAF},
    {"paleturquoise1",       0xFFFFFFBB},
    {"paleturquoise2",       0xFFEEEEAE},
    {"paleturquoise3",       0xFFCDCD96},
    {"paleturquoise4",       0xFF8B8B66},
    {"palevioletred",        0xFF9370DB},
    {"palevioletred1",       0xFFAB82FF},
    {"palevioletred2",       0xFF9F79EE},
    {"palevioletred3",       0xFF8968CD},
    {"palevioletred4",       0xFF5D478B},
    {"papayawhip",           0xFFD5EFFF},
    {"peachpuff",            0xFFB9DAFF},
    {"peachpuff1",           0xFFB9DAFF},
    {"peachpuff2",           0xFFADCBEE},
    {"peachpuff3",           0xFF95AFCD},
    {"peachpuff4",           0xFF65778B},
    {"peru",                 0xFF3F85CD},
    {"pink",                 0xFFCBC0FF},
    {"pink1",                0xFFC5B5FF},
    {"pink2",                0xFFB8A9EE},
    {"pink3",                0xFF9E91CD},
    {"pink4",                0xFF6C638B},
    {"plum",                 0xFFDDA0DD},
    {"plum1",                0xFFFFBBFF},
    {"plum2",                0xFFEEAEEE},
    {"plum3",                0xFFCD96CD},
    {"plum4",                0xFF8B668B},
    {"powderblue",           0xFFE6E0B0},
    {"purple",               0xFFF020A0},
    {"purple1",              0xFFFF309B},
    {"purple2",              0xFFEE2C91},
    {"purple3",              0xFFCD267D},
    {"purple4",              0xFF8B1A55},
    {"rebeccapurple",        0xFF993366},
    {"red",                  0xFF0000FF},
    {"red1",                 0xFF0000FF},
    {"red2",                 0xFF0000EE},
    {"red3",                 0xFF0000CD},
    {"red4",                 0xFF00008B},
    {"rosybrown",            0xFF8F8FBC},
    {"rosybrown1",           0xFFC1C1FF},
    {"rosybrown2",           0xFFB4B4EE},
    {"rosybrown3",           0xFF9B9BCD},
    {"rosybrown4",           0xFF69698B},
    {"royalblue",            0xFFE16941},
    {"royalblue1",           0xFFFF7648},
    {"royalblue2",           0xFFEE6E43},
    {"royalblue3",           0xFFCD5F3A},
    {"royalblue4",           0xFF8B4027},
    {"saddlebrown",          0xFF13458B},
    {"salmon",               0xFF7280FA},
    {"salmon1",              0xFF698CFF},
    {"salmon2",              0xFF6282EE},
    {"salmon3",              0xFF5470CD},
    {"salmon4",              0xFF394C8B},
    {"sandybrown",           0xFF60A4F4},
    {"seagreen",             0xFF578B2E},
    {"seagreen1",            0xFF9FFF54},
    {"seagreen2",            0xFF94EE4E},
    {"seagreen3",            0xFF80CD43},
    {"seagreen4",            0xFF578B2E},
    {"seashell",             0xFFEEF5FF},
    {"seashell1",            0xFFEEF5FF},
    {"seashell2",            0xFFDEE5EE},
    {"seashell3",            0xFFBFC5CD},
    {"seashell4",            0xFF82868B},
    {"sienna",               0xFF2D52A0},
    {"sienna1",              0xFF4782FF},
    {"sienna2",              0xFF4279EE},
    {"sienna3",              0xFF3968CD},
    {"sienna4",              0xFF26478B},
    {"silver",               0xFFC0C0C0},
    {"skyblue",              0xFFEBCE87},
    {"skyblue1",             0xFFFFCE87},
    {"skyblue2",             0xFFEEC07E},
    {"skyblue3",             0xFFCDA66C},
    {"skyblue4",             0xFF8B704A},
    {"slateblue",            0xFFCD5A6A},
    {"slateblue1",           0xFFFF6F83},
    {"slateblue2",           0xFFEE677A},
    {"slateblue3",           0xFFCD5969},
    {"slateblue4",           0xFF8B3C47},
    {"slategray",            0xFF908070},
    {"slategray1",           0xFFFFE2C6},
    {"slategray2",           0xFFEED3B9},
    {"slategray3",           0xFFCDB69F},
    {"slategray4",           0xFF8B7B6C},
    {"slategrey",            0xFF908070},
    {"snow",                 0xFFFAFAFF},
    {"snow1",                0xFFFAFAFF},
    {"snow2",                0xFFE9E9EE},
    {"snow3",                0xFFC9C9CD},
    {"snow4",                0xFF89898B},
    {"springgreen",          0xFF7FFF00},
    {"springgreen1",         0xFF7FFF00},
    {"springgreen2",         0xFF76EE00},
    {"springgreen3",         0xFF66CD00},
    {"springgreen4",         0xFF458B00},
    {"steelblue",            0xFFB48246},
    {"steelblue1",           0xFFFFB863},
    {"steelblue2",           0xFFEEAC5C},
    {"steelblue3",           0xFFCD944F},
    {"steelblue4",           0xFF8B6436},
    {"tan",                  0xFF8CB4D2},
    {"tan1",                 0xFF4FA5FF},
    {"tan2",                 0xFF499AEE},
    {"tan3",                 0xFF3F85CD},
    {"tan4",                 0xFF2B5A8B},
    {"teal",                 0xFF808000},
    {"thistle",              0xFFD8BFD8},
    {"thistle1",             0xFFFFE1FF},
    {"thistle2",             0xFFEED2EE},
    {"thistle3",             0xFFCDB5CD},
    {"thistle4",             0xFF8B7B8B},
    {"tomato",               0xFF4763FF},
    {"tomato1",              0xFF4763FF},
    {"tomato2",              0xFF425CEE},
    {"tomato3",              0xFF394FCD},
    {"tomato4",              0xFF26368B},
    {"turquoise",            0xFFD0E040},
    {"turquoise1",           0xFFFFF500},
    {"turquoise2",           0xFFEEE500},
    {"turquoise3",           0xFFCDC500},
    {"turquoise4",           0xFF8B8600},
    {"violet",               0xFFEE82EE},
    {"violetred",            0xFF9020D0},
    {"violetred1",           0xFF963EFF},
    {"violetred2",           0xFF8C3AEE},
    {"violetred3",           0xFF7832CD},
    {"violetred4",           0xFF52228B},
    {"webgray",              0xFF808080},
    {"webgreen",             0xFF008000},
    {"webgrey",              0xFF808080},
    {"webmaroon",            0xFF000080},
    {"webpurple",            0xFF800080},
    {"wheat",                0xFFB3DEF5},
    {"wheat1",               0xFFBAE7FF},
    {"wheat2",               0xFFAED8EE},
    {"wheat3",               0xFF96BACD},
    {"wheat4",               0xFF667E8B},
    {"white",                0xFFFFFFFF},
    {"whitesmoke",           0xFFF5F5F5},
    {"x11gray",              0xFFBEBEBE},
    {"x11green",             0xFF00FF00},
    {"x11grey",              0xFFBEBEBE},
    {"x11maroon",            0xFF6030B0},
    {"x11purple",            0xFFF020A0},
    {"yellow",               0xFF00FFFF},
    {"yellow1",              0xFF00FFFF},
    {"yellow2",              0xFF00EEEE},
    {"yellow3",              0xFF00CDCD},
    {"yellow4",              0xFF008B8B},
    {"yellowgreen",          0xFF32CD9A}]

private const MaxNameBytes = 20

#[Swag.Inline]
private func packColor(red, green, blue: u32)->u32 => 0xFF00_0000 | (blue << 16) | (green << 8) | red

private func namedColor(source: [..] const u8)->struct {value: u32, found: bool}
{
    var word:   [MaxNameBytes] u8
    var length: u64
    for byte in source
    {
        if isSpace(byte)
        {
            continue
        }

        if length == word.count
        {
            return {0, false}
        }

        word[length] = Latin1.toLower(byte)
        length       += 1
    }

    let name = word[until length]
    if cast(string, name) == "none"
    {
        return {0, true}
    }

    if length > 4 and
       length <= 7 and
       Latin1.isDigit(name[4]) and
       (cast(string, name[until 4]) == "gray" or cast(string, name[until 4]) == "grey")
    {
        var index: u32
        for byte in name[4 until length]
        {
            if not Latin1.isDigit(byte)
            {
                return {0, false}
            }

            index = 10 * index + byte - '0'
        }

        if index <= 100
        {
            let channel = cast(u32, Gray[index])
            return {packColor(channel, channel, channel), true}
        }

        return {0, false}
    }

    var first = 0_u64
    var end   = cast(u64, Colors.count)
    while first < end
    {
        let middle = first + (end - first) / 2
        let color  = ref Colors[middle]
        let order  = Latin1.compare(name, cast([..] const u8, color.name))
        if order == 0
        {
            return {color.value, true}
        }

        if order < 0
        {
            end = middle
        }
        else
        {
            first = middle + 1
        }
    }

    return {0, false}
}

private func readHex(bytes: [..] const u8)->u32 fail
{
    var result: u32
    for byte in bytes
    {
        if not Latin1.isHexDigit(byte)
        {
            fail InvalidFormatError{"XPM hexadecimal color contains an invalid digit"}
        }

        let digit = Latin1.isDigit(byte) ? byte - '0' : Latin1.toLower(byte) - 'a' + 10
        result = (result << 4) | digit
    }

    return result
}

private func sharpColor(bytes: [..] const u8)->u32 fail
{
    let digits = bytes.count / 3
    if not digits or digits > 4 or digits * 3 != bytes.count
    {
        fail InvalidFormatError{"XPM hexadecimal color must give the same width for three channels"}
    }

    var channels: [3] u32
    for i in 3_u32
    {
        let value = try readHex(bytes[i * digits until (i + 1) * digits])

        // The X11 sharp syntax fills the high bits instead of rescaling short values.
        channels[i] = digits == 1 ? value << 4 : value >> ((digits - 2) * 4)
    }

    return packColor(channels[0], channels[1], channels[2])
}

private func deviceColor(bytes: [..] const u8)->u32 fail
{
    var channels: [3] u32
    var offset:   u64
    for i in 3
    {
        let start = offset
        while offset < bytes.count and bytes[offset] != '/'
        {
            offset += 1
        }

        let width = offset - start
        if not width or
           width > 4 or
           (i < 2 and offset == bytes.count) or
           (i == 2 and offset != bytes.count)
        {
            fail InvalidFormatError{"XPM rgb: color requires three hexadecimal components"}
        }

        let value   = try readHex(bytes[start until offset])
        let maximum = (1_u32 << (4 * width)) - 1
        channels[i] = (value * 255 + maximum / 2) / maximum
        offset      += 1
    }

    return packColor(channels[0], channels[1], channels[2])
}

internal func decodeColor(bytes: [..] const u8)->u32 fail
{
    if not bytes.count
    {
        fail InvalidFormatError{"XPM palette entry is missing its color"}
    }

    if bytes[0] == '#'
    {
        return try sharpColor(bytes[1 until bytes.count])
    }

    if bytes.count > 4 and not Latin1.compare(bytes[until 4], cast([..] const u8, "rgb:"), ignoreCase: true)
    {
        return try deviceColor(bytes[4 until bytes.count])
    }

    let named = namedColor(bytes)
    if named.found
    {
        return named.value
    }

    fail UnsupportedFormatError{"XPM color name is not in the X11 color database"}
}
