// @LICENCE: BSD-3-Clause
// @ORIGIN: Adobe Glyph List and Adobe Glyph List For New Fonts, https://github.com/adobe-type-tools/agl-aglfn
// @MODIFIED: Selected names, arranged as a Swag table.
// @NOTICE: /THIRDPARTY.md#adobe-glyph-list

#global #[Swag.StrictSafety, Swag.NeverLocks]

using Swag, Core

// Names Adobe recommends for the glyphs of a new font, and the ones that Type 1 fonts gave to Cyrillic letters, small
// figures and letters with a cedilla, with the character each one stands for.
//
// The standard strings, the encodings of PostScript and the names of a PDF document all come from this vocabulary.
// The entries are in the order of their names, which a binary search relies on.
private const GlyphNameRunes: [748] struct { name: string, value: u16 } = [
    {name: "A", value: 0x0041}, {name: "AE", value: 0x00C6}, {name: "AEacute", value: 0x01FC},
    {name: "Aacute", value: 0x00C1}, {name: "Abreve", value: 0x0102}, {name: "Acircumflex", value: 0x00C2},
    {name: "Adieresis", value: 0x00C4}, {name: "Agrave", value: 0x00C0}, {name: "Alpha", value: 0x0391},
    {name: "Alphatonos", value: 0x0386}, {name: "Amacron", value: 0x0100}, {name: "Aogonek", value: 0x0104},
    {name: "Aring", value: 0x00C5}, {name: "Aringacute", value: 0x01FA}, {name: "Atilde", value: 0x00C3},
    {name: "B", value: 0x0042}, {name: "Beta", value: 0x0392}, {name: "C", value: 0x0043},
    {name: "Cacute", value: 0x0106}, {name: "Ccaron", value: 0x010C}, {name: "Ccedilla", value: 0x00C7},
    {name: "Ccircumflex", value: 0x0108}, {name: "Cdotaccent", value: 0x010A}, {name: "Chi", value: 0x03A7},
    {name: "D", value: 0x0044}, {name: "Dcaron", value: 0x010E}, {name: "Dcedilla", value: 0x1E10},
    {name: "Dcroat", value: 0x0110}, {name: "Delta", value: 0x2206}, {name: "E", value: 0x0045},
    {name: "Eacute", value: 0x00C9}, {name: "Ebreve", value: 0x0114}, {name: "Ecaron", value: 0x011A},
    {name: "Ecircumflex", value: 0x00CA}, {name: "Edieresis", value: 0x00CB}, {name: "Edotaccent", value: 0x0116},
    {name: "Egrave", value: 0x00C8}, {name: "Emacron", value: 0x0112}, {name: "Eng", value: 0x014A},
    {name: "Eogonek", value: 0x0118}, {name: "Epsilon", value: 0x0395}, {name: "Epsilontonos", value: 0x0388},
    {name: "Eta", value: 0x0397}, {name: "Etatonos", value: 0x0389}, {name: "Eth", value: 0x00D0},
    {name: "Euro", value: 0x20AC}, {name: "F", value: 0x0046}, {name: "G", value: 0x0047},
    {name: "Gamma", value: 0x0393}, {name: "Gbreve", value: 0x011E}, {name: "Gcaron", value: 0x01E6},
    {name: "Gcedilla", value: 0x0122}, {name: "Gcircumflex", value: 0x011C}, {name: "Gcommaaccent", value: 0x0122},
    {name: "Gdotaccent", value: 0x0120}, {name: "H", value: 0x0048}, {name: "H18533", value: 0x25CF},
    {name: "H18543", value: 0x25AA}, {name: "H18551", value: 0x25AB}, {name: "H22073", value: 0x25A1},
    {name: "Hbar", value: 0x0126}, {name: "Hcedilla", value: 0x1E28}, {name: "Hcircumflex", value: 0x0124},
    {name: "I", value: 0x0049}, {name: "IJ", value: 0x0132}, {name: "Iacute", value: 0x00CD},
    {name: "Ibreve", value: 0x012C}, {name: "Icircumflex", value: 0x00CE}, {name: "Idieresis", value: 0x00CF},
    {name: "Idotaccent", value: 0x0130}, {name: "Ifraktur", value: 0x2111}, {name: "Igrave", value: 0x00CC},
    {name: "Imacron", value: 0x012A}, {name: "Iogonek", value: 0x012E}, {name: "Iota", value: 0x0399},
    {name: "Iotadieresis", value: 0x03AA}, {name: "Iotatonos", value: 0x038A}, {name: "Itilde", value: 0x0128},
    {name: "J", value: 0x004A}, {name: "Jcircumflex", value: 0x0134}, {name: "K", value: 0x004B},
    {name: "Kappa", value: 0x039A}, {name: "Kcedilla", value: 0x0136}, {name: "Kcommaaccent", value: 0x0136},
    {name: "L", value: 0x004C}, {name: "Lacute", value: 0x0139}, {name: "Lambda", value: 0x039B},
    {name: "Lcaron", value: 0x013D}, {name: "Lcedilla", value: 0x013B}, {name: "Lcommaaccent", value: 0x013B},
    {name: "Ldot", value: 0x013F}, {name: "Lslash", value: 0x0141}, {name: "M", value: 0x004D},
    {name: "Mu", value: 0x039C}, {name: "N", value: 0x004E}, {name: "Nacute", value: 0x0143},
    {name: "Ncaron", value: 0x0147}, {name: "Ncedilla", value: 0x0145}, {name: "Ncommaaccent", value: 0x0145},
    {name: "Ntilde", value: 0x00D1}, {name: "Nu", value: 0x039D}, {name: "O", value: 0x004F},
    {name: "OE", value: 0x0152}, {name: "Oacute", value: 0x00D3}, {name: "Obreve", value: 0x014E},
    {name: "Ocircumflex", value: 0x00D4}, {name: "Odieresis", value: 0x00D6}, {name: "Ograve", value: 0x00D2},
    {name: "Ohorn", value: 0x01A0}, {name: "Ohungarumlaut", value: 0x0150}, {name: "Omacron", value: 0x014C},
    {name: "Omega", value: 0x03A9}, {name: "Omegatonos", value: 0x038F}, {name: "Omicron", value: 0x039F},
    {name: "Omicrontonos", value: 0x038C}, {name: "Oslash", value: 0x00D8}, {name: "Oslashacute", value: 0x01FE},
    {name: "Otilde", value: 0x00D5}, {name: "P", value: 0x0050}, {name: "Phi", value: 0x03A6},
    {name: "Pi", value: 0x03A0}, {name: "Psi", value: 0x03A8}, {name: "Q", value: 0x0051}, {name: "R", value: 0x0052},
    {name: "Racute", value: 0x0154}, {name: "Rcaron", value: 0x0158}, {name: "Rcedilla", value: 0x0156},
    {name: "Rcommaaccent", value: 0x0156}, {name: "Rfraktur", value: 0x211C}, {name: "Rho", value: 0x03A1},
    {name: "S", value: 0x0053}, {name: "SF010000", value: 0x250C}, {name: "SF020000", value: 0x2514},
    {name: "SF030000", value: 0x2510}, {name: "SF040000", value: 0x2518}, {name: "SF050000", value: 0x253C},
    {name: "SF060000", value: 0x252C}, {name: "SF070000", value: 0x2534}, {name: "SF080000", value: 0x251C},
    {name: "SF090000", value: 0x2524}, {name: "SF100000", value: 0x2500}, {name: "SF110000", value: 0x2502},
    {name: "SF190000", value: 0x2561}, {name: "SF200000", value: 0x2562}, {name: "SF210000", value: 0x2556},
    {name: "SF220000", value: 0x2555}, {name: "SF230000", value: 0x2563}, {name: "SF240000", value: 0x2551},
    {name: "SF250000", value: 0x2557}, {name: "SF260000", value: 0x255D}, {name: "SF270000", value: 0x255C},
    {name: "SF280000", value: 0x255B}, {name: "SF360000", value: 0x255E}, {name: "SF370000", value: 0x255F},
    {name: "SF380000", value: 0x255A}, {name: "SF390000", value: 0x2554}, {name: "SF400000", value: 0x2569},
    {name: "SF410000", value: 0x2566}, {name: "SF420000", value: 0x2560}, {name: "SF430000", value: 0x2550},
    {name: "SF440000", value: 0x256C}, {name: "SF450000", value: 0x2567}, {name: "SF460000", value: 0x2568},
    {name: "SF470000", value: 0x2564}, {name: "SF480000", value: 0x2565}, {name: "SF490000", value: 0x2559},
    {name: "SF500000", value: 0x2558}, {name: "SF510000", value: 0x2552}, {name: "SF520000", value: 0x2553},
    {name: "SF530000", value: 0x256B}, {name: "SF540000", value: 0x256A}, {name: "Sacute", value: 0x015A},
    {name: "Scaron", value: 0x0160}, {name: "Scedilla", value: 0x015E}, {name: "Scircumflex", value: 0x015C},
    {name: "Scommaaccent", value: 0x0218}, {name: "Sigma", value: 0x03A3}, {name: "T", value: 0x0054},
    {name: "Tau", value: 0x03A4}, {name: "Tbar", value: 0x0166}, {name: "Tcaron", value: 0x0164},
    {name: "Tcedilla", value: 0x0162}, {name: "Tcommaaccent", value: 0x0162}, {name: "Theta", value: 0x0398},
    {name: "Thorn", value: 0x00DE}, {name: "U", value: 0x0055}, {name: "Uacute", value: 0x00DA},
    {name: "Ubreve", value: 0x016C}, {name: "Ucircumflex", value: 0x00DB}, {name: "Udieresis", value: 0x00DC},
    {name: "Ugrave", value: 0x00D9}, {name: "Uhorn", value: 0x01AF}, {name: "Uhungarumlaut", value: 0x0170},
    {name: "Umacron", value: 0x016A}, {name: "Uogonek", value: 0x0172}, {name: "Upsilon", value: 0x03A5},
    {name: "Upsilon1", value: 0x03D2}, {name: "Upsilondieresis", value: 0x03AB},
    {name: "Upsilontonos", value: 0x038E}, {name: "Uring", value: 0x016E}, {name: "Utilde", value: 0x0168},
    {name: "V", value: 0x0056}, {name: "W", value: 0x0057}, {name: "Wacute", value: 0x1E82},
    {name: "Wcircumflex", value: 0x0174}, {name: "Wdieresis", value: 0x1E84}, {name: "Wgrave", value: 0x1E80},
    {name: "X", value: 0x0058}, {name: "Xi", value: 0x039E}, {name: "Y", value: 0x0059},
    {name: "Yacute", value: 0x00DD}, {name: "Ycircumflex", value: 0x0176}, {name: "Ydieresis", value: 0x0178},
    {name: "Ygrave", value: 0x1EF2}, {name: "Z", value: 0x005A}, {name: "Zacute", value: 0x0179},
    {name: "Zcaron", value: 0x017D}, {name: "Zdotaccent", value: 0x017B}, {name: "Zeta", value: 0x0396},
    {name: "a", value: 0x0061}, {name: "aacute", value: 0x00E1}, {name: "abreve", value: 0x0103},
    {name: "acircumflex", value: 0x00E2}, {name: "acute", value: 0x00B4}, {name: "acutecomb", value: 0x0301},
    {name: "adieresis", value: 0x00E4}, {name: "ae", value: 0x00E6}, {name: "aeacute", value: 0x01FD},
    {name: "afii10017", value: 0x0410}, {name: "afii10018", value: 0x0411}, {name: "afii10019", value: 0x0412},
    {name: "afii10020", value: 0x0413}, {name: "afii10021", value: 0x0414}, {name: "afii10022", value: 0x0415},
    {name: "afii10023", value: 0x0401}, {name: "afii10024", value: 0x0416}, {name: "afii10025", value: 0x0417},
    {name: "afii10026", value: 0x0418}, {name: "afii10027", value: 0x0419}, {name: "afii10028", value: 0x041A},
    {name: "afii10029", value: 0x041B}, {name: "afii10030", value: 0x041C}, {name: "afii10031", value: 0x041D},
    {name: "afii10032", value: 0x041E}, {name: "afii10033", value: 0x041F}, {name: "afii10034", value: 0x0420},
    {name: "afii10035", value: 0x0421}, {name: "afii10036", value: 0x0422}, {name: "afii10037", value: 0x0423},
    {name: "afii10038", value: 0x0424}, {name: "afii10039", value: 0x0425}, {name: "afii10040", value: 0x0426},
    {name: "afii10041", value: 0x0427}, {name: "afii10042", value: 0x0428}, {name: "afii10043", value: 0x0429},
    {name: "afii10044", value: 0x042A}, {name: "afii10045", value: 0x042B}, {name: "afii10046", value: 0x042C},
    {name: "afii10047", value: 0x042D}, {name: "afii10048", value: 0x042E}, {name: "afii10049", value: 0x042F},
    {name: "afii10050", value: 0x0490}, {name: "afii10051", value: 0x0402}, {name: "afii10052", value: 0x0403},
    {name: "afii10053", value: 0x0404}, {name: "afii10054", value: 0x0405}, {name: "afii10055", value: 0x0406},
    {name: "afii10056", value: 0x0407}, {name: "afii10057", value: 0x0408}, {name: "afii10058", value: 0x0409},
    {name: "afii10059", value: 0x040A}, {name: "afii10060", value: 0x040B}, {name: "afii10061", value: 0x040C},
    {name: "afii10062", value: 0x040E}, {name: "afii10065", value: 0x0430}, {name: "afii10066", value: 0x0431},
    {name: "afii10067", value: 0x0432}, {name: "afii10068", value: 0x0433}, {name: "afii10069", value: 0x0434},
    {name: "afii10070", value: 0x0435}, {name: "afii10071", value: 0x0451}, {name: "afii10072", value: 0x0436},
    {name: "afii10073", value: 0x0437}, {name: "afii10074", value: 0x0438}, {name: "afii10075", value: 0x0439},
    {name: "afii10076", value: 0x043A}, {name: "afii10077", value: 0x043B}, {name: "afii10078", value: 0x043C},
    {name: "afii10079", value: 0x043D}, {name: "afii10080", value: 0x043E}, {name: "afii10081", value: 0x043F},
    {name: "afii10082", value: 0x0440}, {name: "afii10083", value: 0x0441}, {name: "afii10084", value: 0x0442},
    {name: "afii10085", value: 0x0443}, {name: "afii10086", value: 0x0444}, {name: "afii10087", value: 0x0445},
    {name: "afii10088", value: 0x0446}, {name: "afii10089", value: 0x0447}, {name: "afii10090", value: 0x0448},
    {name: "afii10091", value: 0x0449}, {name: "afii10092", value: 0x044A}, {name: "afii10093", value: 0x044B},
    {name: "afii10094", value: 0x044C}, {name: "afii10095", value: 0x044D}, {name: "afii10096", value: 0x044E},
    {name: "afii10097", value: 0x044F}, {name: "afii10098", value: 0x0491}, {name: "afii10099", value: 0x0452},
    {name: "afii10100", value: 0x0453}, {name: "afii10101", value: 0x0454}, {name: "afii10102", value: 0x0455},
    {name: "afii10103", value: 0x0456}, {name: "afii10104", value: 0x0457}, {name: "afii10105", value: 0x0458},
    {name: "afii10106", value: 0x0459}, {name: "afii10107", value: 0x045A}, {name: "afii10108", value: 0x045B},
    {name: "afii10109", value: 0x045C}, {name: "afii10110", value: 0x045E}, {name: "afii10145", value: 0x040F},
    {name: "afii10146", value: 0x0462}, {name: "afii10147", value: 0x0472}, {name: "afii10148", value: 0x0474},
    {name: "afii10193", value: 0x045F}, {name: "afii10194", value: 0x0463}, {name: "afii10195", value: 0x0473},
    {name: "afii10196", value: 0x0475}, {name: "afii10846", value: 0x04D9}, {name: "afii61352", value: 0x2116},
    {name: "agrave", value: 0x00E0}, {name: "aleph", value: 0x2135}, {name: "alpha", value: 0x03B1},
    {name: "alphatonos", value: 0x03AC}, {name: "amacron", value: 0x0101}, {name: "ampersand", value: 0x0026},
    {name: "angle", value: 0x2220}, {name: "angleleft", value: 0x2329}, {name: "angleright", value: 0x232A},
    {name: "anoteleia", value: 0x0387}, {name: "aogonek", value: 0x0105}, {name: "apple", value: 0xF8FF},
    {name: "approxequal", value: 0x2248}, {name: "aring", value: 0x00E5}, {name: "aringacute", value: 0x01FB},
    {name: "arrowboth", value: 0x2194}, {name: "arrowdblboth", value: 0x21D4}, {name: "arrowdbldown", value: 0x21D3},
    {name: "arrowdblleft", value: 0x21D0}, {name: "arrowdblright", value: 0x21D2},
    {name: "arrowdblup", value: 0x21D1}, {name: "arrowdown", value: 0x2193}, {name: "arrowleft", value: 0x2190},
    {name: "arrowright", value: 0x2192}, {name: "arrowup", value: 0x2191}, {name: "arrowupdn", value: 0x2195},
    {name: "arrowupdnbse", value: 0x21A8}, {name: "asciicircum", value: 0x005E}, {name: "asciitilde", value: 0x007E},
    {name: "asterisk", value: 0x002A}, {name: "asteriskmath", value: 0x2217}, {name: "at", value: 0x0040},
    {name: "atilde", value: 0x00E3}, {name: "b", value: 0x0062}, {name: "backslash", value: 0x005C},
    {name: "bar", value: 0x007C}, {name: "beta", value: 0x03B2}, {name: "block", value: 0x2588},
    {name: "braceleft", value: 0x007B}, {name: "braceright", value: 0x007D}, {name: "bracketleft", value: 0x005B},
    {name: "bracketright", value: 0x005D}, {name: "breve", value: 0x02D8}, {name: "brokenbar", value: 0x00A6},
    {name: "bullet", value: 0x2022}, {name: "c", value: 0x0063}, {name: "cacute", value: 0x0107},
    {name: "caron", value: 0x02C7}, {name: "carriagereturn", value: 0x21B5}, {name: "ccaron", value: 0x010D},
    {name: "ccedilla", value: 0x00E7}, {name: "ccircumflex", value: 0x0109}, {name: "cdotaccent", value: 0x010B},
    {name: "cedilla", value: 0x00B8}, {name: "cent", value: 0x00A2}, {name: "chi", value: 0x03C7},
    {name: "circle", value: 0x25CB}, {name: "circlemultiply", value: 0x2297}, {name: "circleplus", value: 0x2295},
    {name: "circumflex", value: 0x02C6}, {name: "club", value: 0x2663}, {name: "colon", value: 0x003A},
    {name: "colonmonetary", value: 0x20A1}, {name: "comma", value: 0x002C}, {name: "congruent", value: 0x2245},
    {name: "copyright", value: 0x00A9}, {name: "currency", value: 0x00A4}, {name: "d", value: 0x0064},
    {name: "dagger", value: 0x2020}, {name: "daggerdbl", value: 0x2021}, {name: "dcaron", value: 0x010F},
    {name: "dcedilla", value: 0x1E11}, {name: "dcroat", value: 0x0111}, {name: "degree", value: 0x00B0},
    {name: "delta", value: 0x03B4}, {name: "diamond", value: 0x2666}, {name: "dieresis", value: 0x00A8},
    {name: "dieresistonos", value: 0x0385}, {name: "divide", value: 0x00F7}, {name: "dkshade", value: 0x2593},
    {name: "dnblock", value: 0x2584}, {name: "dollar", value: 0x0024}, {name: "dong", value: 0x20AB},
    {name: "dotaccent", value: 0x02D9}, {name: "dotbelowcomb", value: 0x0323}, {name: "dotlessi", value: 0x0131},
    {name: "dotmath", value: 0x22C5}, {name: "e", value: 0x0065}, {name: "eacute", value: 0x00E9},
    {name: "ebreve", value: 0x0115}, {name: "ecaron", value: 0x011B}, {name: "ecircumflex", value: 0x00EA},
    {name: "edieresis", value: 0x00EB}, {name: "edotaccent", value: 0x0117}, {name: "egrave", value: 0x00E8},
    {name: "eight", value: 0x0038}, {name: "eightinferior", value: 0x2088}, {name: "eightsuperior", value: 0x2078},
    {name: "element", value: 0x2208}, {name: "ellipsis", value: 0x2026}, {name: "emacron", value: 0x0113},
    {name: "emdash", value: 0x2014}, {name: "emptyset", value: 0x2205}, {name: "endash", value: 0x2013},
    {name: "eng", value: 0x014B}, {name: "eogonek", value: 0x0119}, {name: "epsilon", value: 0x03B5},
    {name: "epsilontonos", value: 0x03AD}, {name: "equal", value: 0x003D}, {name: "equivalence", value: 0x2261},
    {name: "estimated", value: 0x212E}, {name: "eta", value: 0x03B7}, {name: "etatonos", value: 0x03AE},
    {name: "eth", value: 0x00F0}, {name: "exclam", value: 0x0021}, {name: "exclamdbl", value: 0x203C},
    {name: "exclamdown", value: 0x00A1}, {name: "existential", value: 0x2203}, {name: "f", value: 0x0066},
    {name: "female", value: 0x2640}, {name: "fi", value: 0xFB01}, {name: "figuredash", value: 0x2012},
    {name: "filledbox", value: 0x25A0}, {name: "filledrect", value: 0x25AC}, {name: "five", value: 0x0035},
    {name: "fiveeighths", value: 0x215D}, {name: "fiveinferior", value: 0x2085},
    {name: "fivesuperior", value: 0x2075}, {name: "fl", value: 0xFB02}, {name: "florin", value: 0x0192},
    {name: "four", value: 0x0034}, {name: "fourinferior", value: 0x2084}, {name: "foursuperior", value: 0x2074},
    {name: "fraction", value: 0x2044}, {name: "franc", value: 0x20A3}, {name: "g", value: 0x0067},
    {name: "gacute", value: 0x01F5}, {name: "gamma", value: 0x03B3}, {name: "gbreve", value: 0x011F},
    {name: "gcaron", value: 0x01E7}, {name: "gcedilla", value: 0x0123}, {name: "gcircumflex", value: 0x011D},
    {name: "gcommaaccent", value: 0x0123}, {name: "gdotaccent", value: 0x0121}, {name: "germandbls", value: 0x00DF},
    {name: "gradient", value: 0x2207}, {name: "grave", value: 0x0060}, {name: "gravecomb", value: 0x0300},
    {name: "greater", value: 0x003E}, {name: "greaterequal", value: 0x2265}, {name: "guillemotleft", value: 0x00AB},
    {name: "guillemotright", value: 0x00BB}, {name: "guilsinglleft", value: 0x2039},
    {name: "guilsinglright", value: 0x203A}, {name: "h", value: 0x0068}, {name: "hbar", value: 0x0127},
    {name: "hcedilla", value: 0x1E29}, {name: "hcircumflex", value: 0x0125}, {name: "heart", value: 0x2665},
    {name: "hookabovecomb", value: 0x0309}, {name: "house", value: 0x2302}, {name: "hungarumlaut", value: 0x02DD},
    {name: "hyphen", value: 0x002D}, {name: "i", value: 0x0069}, {name: "iacute", value: 0x00ED},
    {name: "ibreve", value: 0x012D}, {name: "icircumflex", value: 0x00EE}, {name: "idieresis", value: 0x00EF},
    {name: "igrave", value: 0x00EC}, {name: "ij", value: 0x0133}, {name: "imacron", value: 0x012B},
    {name: "infinity", value: 0x221E}, {name: "integral", value: 0x222B}, {name: "integralbt", value: 0x2321},
    {name: "integraltp", value: 0x2320}, {name: "intersection", value: 0x2229}, {name: "invbullet", value: 0x25D8},
    {name: "invcircle", value: 0x25D9}, {name: "invsmileface", value: 0x263B}, {name: "iogonek", value: 0x012F},
    {name: "iota", value: 0x03B9}, {name: "iotadieresis", value: 0x03CA}, {name: "iotadieresistonos", value: 0x0390},
    {name: "iotatonos", value: 0x03AF}, {name: "itilde", value: 0x0129}, {name: "j", value: 0x006A},
    {name: "jcircumflex", value: 0x0135}, {name: "k", value: 0x006B}, {name: "kappa", value: 0x03BA},
    {name: "kcedilla", value: 0x0137}, {name: "kcommaaccent", value: 0x0137}, {name: "kgreenlandic", value: 0x0138},
    {name: "l", value: 0x006C}, {name: "lacute", value: 0x013A}, {name: "lambda", value: 0x03BB},
    {name: "lcaron", value: 0x013E}, {name: "lcedilla", value: 0x013C}, {name: "lcommaaccent", value: 0x013C},
    {name: "ldot", value: 0x0140}, {name: "less", value: 0x003C}, {name: "lessequal", value: 0x2264},
    {name: "lfblock", value: 0x258C}, {name: "lira", value: 0x20A4}, {name: "logicaland", value: 0x2227},
    {name: "logicalnot", value: 0x00AC}, {name: "logicalor", value: 0x2228}, {name: "longs", value: 0x017F},
    {name: "lozenge", value: 0x25CA}, {name: "lslash", value: 0x0142}, {name: "ltshade", value: 0x2591},
    {name: "m", value: 0x006D}, {name: "macron", value: 0x00AF}, {name: "male", value: 0x2642},
    {name: "minus", value: 0x2212}, {name: "minute", value: 0x2032}, {name: "mu", value: 0x00B5},
    {name: "multiply", value: 0x00D7}, {name: "musicalnote", value: 0x266A}, {name: "musicalnotedbl", value: 0x266B},
    {name: "n", value: 0x006E}, {name: "nacute", value: 0x0144}, {name: "napostrophe", value: 0x0149},
    {name: "ncaron", value: 0x0148}, {name: "ncedilla", value: 0x0146}, {name: "ncommaaccent", value: 0x0146},
    {name: "nine", value: 0x0039}, {name: "nineinferior", value: 0x2089}, {name: "ninesuperior", value: 0x2079},
    {name: "notelement", value: 0x2209}, {name: "notequal", value: 0x2260}, {name: "notsubset", value: 0x2284},
    {name: "nsuperior", value: 0x207F}, {name: "ntilde", value: 0x00F1}, {name: "nu", value: 0x03BD},
    {name: "numbersign", value: 0x0023}, {name: "o", value: 0x006F}, {name: "oacute", value: 0x00F3},
    {name: "obreve", value: 0x014F}, {name: "ocircumflex", value: 0x00F4}, {name: "odieresis", value: 0x00F6},
    {name: "oe", value: 0x0153}, {name: "ogonek", value: 0x02DB}, {name: "ograve", value: 0x00F2},
    {name: "ohorn", value: 0x01A1}, {name: "ohungarumlaut", value: 0x0151}, {name: "omacron", value: 0x014D},
    {name: "omega", value: 0x03C9}, {name: "omega1", value: 0x03D6}, {name: "omegatonos", value: 0x03CE},
    {name: "omicron", value: 0x03BF}, {name: "omicrontonos", value: 0x03CC}, {name: "one", value: 0x0031},
    {name: "onedotenleader", value: 0x2024}, {name: "oneeighth", value: 0x215B}, {name: "onehalf", value: 0x00BD},
    {name: "oneinferior", value: 0x2081}, {name: "onequarter", value: 0x00BC}, {name: "onesuperior", value: 0x00B9},
    {name: "onethird", value: 0x2153}, {name: "openbullet", value: 0x25E6}, {name: "ordfeminine", value: 0x00AA},
    {name: "ordmasculine", value: 0x00BA}, {name: "orthogonal", value: 0x221F}, {name: "oslash", value: 0x00F8},
    {name: "oslashacute", value: 0x01FF}, {name: "otilde", value: 0x00F5}, {name: "overline", value: 0x203E},
    {name: "p", value: 0x0070}, {name: "paragraph", value: 0x00B6}, {name: "parenleft", value: 0x0028},
    {name: "parenleftinferior", value: 0x208D}, {name: "parenleftsuperior", value: 0x207D},
    {name: "parenright", value: 0x0029}, {name: "parenrightinferior", value: 0x208E},
    {name: "parenrightsuperior", value: 0x207E}, {name: "partialdiff", value: 0x2202},
    {name: "percent", value: 0x0025}, {name: "period", value: 0x002E}, {name: "periodcentered", value: 0x00B7},
    {name: "perpendicular", value: 0x22A5}, {name: "perthousand", value: 0x2030}, {name: "peseta", value: 0x20A7},
    {name: "phi", value: 0x03C6}, {name: "phi1", value: 0x03D5}, {name: "pi", value: 0x03C0},
    {name: "plus", value: 0x002B}, {name: "plusminus", value: 0x00B1}, {name: "prescription", value: 0x211E},
    {name: "product", value: 0x220F}, {name: "propersubset", value: 0x2282}, {name: "propersuperset", value: 0x2283},
    {name: "proportional", value: 0x221D}, {name: "psi", value: 0x03C8}, {name: "q", value: 0x0071},
    {name: "question", value: 0x003F}, {name: "questiondown", value: 0x00BF}, {name: "quotedbl", value: 0x0022},
    {name: "quotedblbase", value: 0x201E}, {name: "quotedblleft", value: 0x201C},
    {name: "quotedblright", value: 0x201D}, {name: "quoteleft", value: 0x2018},
    {name: "quotereversed", value: 0x201B}, {name: "quoteright", value: 0x2019},
    {name: "quotesinglbase", value: 0x201A}, {name: "quotesingle", value: 0x0027}, {name: "r", value: 0x0072},
    {name: "racute", value: 0x0155}, {name: "radical", value: 0x221A}, {name: "rcaron", value: 0x0159},
    {name: "rcedilla", value: 0x0157}, {name: "rcommaaccent", value: 0x0157}, {name: "reflexsubset", value: 0x2286},
    {name: "reflexsuperset", value: 0x2287}, {name: "registered", value: 0x00AE},
    {name: "revlogicalnot", value: 0x2310}, {name: "rho", value: 0x03C1}, {name: "ring", value: 0x02DA},
    {name: "rtblock", value: 0x2590}, {name: "s", value: 0x0073}, {name: "sacute", value: 0x015B},
    {name: "scaron", value: 0x0161}, {name: "scedilla", value: 0x015F}, {name: "scircumflex", value: 0x015D},
    {name: "scommaaccent", value: 0x0219}, {name: "second", value: 0x2033}, {name: "section", value: 0x00A7},
    {name: "semicolon", value: 0x003B}, {name: "seven", value: 0x0037}, {name: "seveneighths", value: 0x215E},
    {name: "seveninferior", value: 0x2087}, {name: "sevensuperior", value: 0x2077}, {name: "shade", value: 0x2592},
    {name: "sigma", value: 0x03C3}, {name: "sigma1", value: 0x03C2}, {name: "similar", value: 0x223C},
    {name: "six", value: 0x0036}, {name: "sixinferior", value: 0x2086}, {name: "sixsuperior", value: 0x2076},
    {name: "slash", value: 0x002F}, {name: "smileface", value: 0x263A}, {name: "space", value: 0x0020},
    {name: "spade", value: 0x2660}, {name: "sterling", value: 0x00A3}, {name: "suchthat", value: 0x220B},
    {name: "summation", value: 0x2211}, {name: "sun", value: 0x263C}, {name: "t", value: 0x0074},
    {name: "tau", value: 0x03C4}, {name: "tbar", value: 0x0167}, {name: "tcaron", value: 0x0165},
    {name: "tcedilla", value: 0x0163}, {name: "tcommaaccent", value: 0x0163}, {name: "therefore", value: 0x2234},
    {name: "theta", value: 0x03B8}, {name: "theta1", value: 0x03D1}, {name: "thorn", value: 0x00FE},
    {name: "three", value: 0x0033}, {name: "threeeighths", value: 0x215C}, {name: "threeinferior", value: 0x2083},
    {name: "threequarters", value: 0x00BE}, {name: "threesuperior", value: 0x00B3}, {name: "tilde", value: 0x02DC},
    {name: "tildecomb", value: 0x0303}, {name: "tonos", value: 0x0384}, {name: "trademark", value: 0x2122},
    {name: "triagdn", value: 0x25BC}, {name: "triaglf", value: 0x25C4}, {name: "triagrt", value: 0x25BA},
    {name: "triagup", value: 0x25B2}, {name: "two", value: 0x0032}, {name: "twodotenleader", value: 0x2025},
    {name: "twoinferior", value: 0x2082}, {name: "twosuperior", value: 0x00B2}, {name: "twothirds", value: 0x2154},
    {name: "u", value: 0x0075}, {name: "uacute", value: 0x00FA}, {name: "ubreve", value: 0x016D},
    {name: "ucircumflex", value: 0x00FB}, {name: "udieresis", value: 0x00FC}, {name: "ugrave", value: 0x00F9},
    {name: "uhorn", value: 0x01B0}, {name: "uhungarumlaut", value: 0x0171}, {name: "umacron", value: 0x016B},
    {name: "underscore", value: 0x005F}, {name: "underscoredbl", value: 0x2017}, {name: "union", value: 0x222A},
    {name: "universal", value: 0x2200}, {name: "uogonek", value: 0x0173}, {name: "upblock", value: 0x2580},
    {name: "upsilon", value: 0x03C5}, {name: "upsilondieresis", value: 0x03CB},
    {name: "upsilondieresistonos", value: 0x03B0}, {name: "upsilontonos", value: 0x03CD},
    {name: "uring", value: 0x016F}, {name: "utilde", value: 0x0169}, {name: "v", value: 0x0076},
    {name: "w", value: 0x0077}, {name: "wacute", value: 0x1E83}, {name: "wcircumflex", value: 0x0175},
    {name: "wdieresis", value: 0x1E85}, {name: "weierstrass", value: 0x2118}, {name: "wgrave", value: 0x1E81},
    {name: "x", value: 0x0078}, {name: "xi", value: 0x03BE}, {name: "y", value: 0x0079},
    {name: "yacute", value: 0x00FD}, {name: "ycircumflex", value: 0x0177}, {name: "ydieresis", value: 0x00FF},
    {name: "yen", value: 0x00A5}, {name: "ygrave", value: 0x1EF3}, {name: "z", value: 0x007A},
    {name: "zacute", value: 0x017A}, {name: "zcaron", value: 0x017E}, {name: "zdotaccent", value: 0x017C},
    {name: "zero", value: 0x0030}, {name: "zeroinferior", value: 0x2080}, {name: "zerosuperior", value: 0x2070},
    {name: "zeta", value: 0x03B6}]

// Returns the character a glyph name stands for, or zero when the name is unknown.
//
// Knows the common names of the Adobe glyph list, such as `eacute` or `quotedblleft`, and the forms
// `uniXXXX` and `uXXXX` to `uXXXXXX`, which spell the character in hexadecimal.
//
// ```swag
// let character = TrueType.glyphNameRune("eacute")     // 'é'
// ```
public func glyphNameRune(name: string)->rune
{
    var first = 0_u64
    var end   = cast(u64, GlyphNameRunes.count)
    while first < end
    {
        let middle = first + (end - first) / 2
        let entry  = ref GlyphNameRunes[middle]
        let order  = Latin1.compare(name, entry.name)
        if order == 0
        {
            return cast(rune, entry.value)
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

    if name.count == 7 and name[0 to 2] == "uni"
    {
        return parseNameHex(name[3 until])
    }

    if name.count >= 5 and name.count <= 7 and name[0] == 'u'
    {
        return parseNameHex(name[1 until])
    }

    return 0
}

// Returns the name the Adobe glyph list gives to a character, or an empty name when it has none.
//
// [[TrueType.glyphNameRune]] reads the name back.
public func runeGlyphName(value: rune)->string
{
    for ref entry in GlyphNameRunes where entry.value == cast(u32, value)
    {
        return entry.name
    }

    return ""
}

private func parseNameHex(digits: string)->rune
{
    var result = 0_u32
    for c in cast([..] const u8, digits)
    {
        let value = Latin1.hexValue(c)
        if value == 0xFF
        {
            return 0
        }

        result = result * 16 + value
    }

    if result > 0x10FFFF or (result >= 0xD800 and result <= 0xDFFF)
    {
        return 0
    }

    return cast(rune, result)
}
