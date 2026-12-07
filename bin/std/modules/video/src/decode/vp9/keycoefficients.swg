//! Format: VP9 intra 4x4 through 32x32 residuals.
//! Role: Decodes coefficient tokens in transform scan order and reconstructs their signed values.
//
#global namespace Vp9
#global internal

using Core.Math

struct KeyCoefficientProbs
{
    values: [4] CoefficientProbabilities
}

func keyCoefficientProbs(updates: *const KeyProbabilityUpdates)->KeyCoefficientProbs
{
    const Defaults = [KeyCoefficientDefaults4, KeyCoefficientDefaults8, KeyCoefficientDefaults16, KeyCoefficientDefaults32]
    var result: KeyCoefficientProbs
    for size in min(3_u32, updates.transformMode) + 1
    {
        for plane in 2_u64
        {
            for band in 6_u64
            {
                for context in band ? 6_u64 : 3_u64
                {
                    for node in 3_u64
                    {
                        let probability = Defaults[size][plane, band, context, node]
                        result.values[size][plane, band, context, node] = applyProbabilityUpdate(probability,
                                                                                                 updates.coefficient[size, plane, 0, band, context, node])
                    }
                }
            }
        }
    }

    return result
}

// Reads a magnitude of five or more: its category, then the bits the category carries.
//
// These are the rare tokens, so the reader's fields make one round trip here and the common
// path in [[readTransformCoefficients]] stays small.
#[Swag.NoInline]
private func readLargeMagnitude(reader: *RangeReader, pareto: [*] const u8, energy: [*] u8)->s32 fail
{
    const Minimum = [5_s32, 7, 11, 19, 35, 67]
    const Bits    = [1_u32, 2, 3, 4, 5, 14]
    const Extra: [6, 14] u8 = [[159, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
                               [165, 145, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
                               [173, 148, 140, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
                               [176, 155, 140, 135, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
                               [180, 157, 141, 134, 130, 0, 0, 0, 0, 0, 0, 0, 0, 0],
                               [254, 254, 254, 252, 249, 243, 230, 196, 177, 153, 140, 133, 130, 129]]

    var code      = reader.code
    var range     = reader.range
    var extraBits = reader.extraBits
    var bit: bool

    var category: u32
    try reader.decide(pareto[3])
    if not bit
    {
        energy[0] = 4
        try reader.decide(pareto[4])
        category = cast(u32, bit)
    }
    else
    {
        energy[0] = 5
        try reader.decide(pareto[5])
        if bit
        {
            try reader.decide(pareto[7])
            category = 4 + cast(u32, bit)
        }
        else
        {
            try reader.decide(pareto[6])
            category = 2 + cast(u32, bit)
        }
    }

    var value: s32
    for index in Bits[category]
    {
        try reader.decide(Extra[category, index])
        value = (value << 1) | cast(s32, bit)
    }

    reader.code      = code
    reader.range     = range
    reader.extraBits = extraBits
    return Minimum[category] + value
}

// Each scan entry stores the raster position and its two energy neighbors.
private const KeyScan16 = #run
{
    const Positions: [3, 256] u8 = [
        [0, 16, 1, 32, 17, 2, 48, 33, 18, 3, 64, 34, 49, 19, 65, 80,
         50, 4, 35, 66, 20, 81, 96, 51, 5, 36, 82, 97, 67, 112, 21, 52,
         98, 37, 83, 113, 6, 68, 128, 53, 22, 99, 114, 84, 7, 129, 38, 69,
         100, 115, 144, 130, 85, 54, 23, 8, 145, 39, 70, 116, 101, 131, 160, 146,
         55, 86, 24, 71, 132, 117, 161, 40, 9, 102, 147, 176, 162, 87, 56, 25,
         133, 118, 177, 148, 72, 103, 41, 163, 10, 192, 178, 88, 57, 134, 149, 119,
         26, 164, 73, 104, 193, 42, 179, 208, 11, 135, 89, 165, 120, 150, 58, 194,
         180, 27, 74, 209, 105, 151, 136, 43, 90, 224, 166, 195, 181, 121, 210, 59,
         12, 152, 106, 167, 196, 75, 137, 225, 211, 240, 182, 122, 91, 28, 197, 13,
         226, 168, 183, 153, 44, 212, 138, 107, 241, 60, 29, 123, 198, 184, 227, 169,
         242, 76, 213, 154, 45, 92, 14, 199, 139, 61, 228, 214, 170, 185, 243, 108,
         77, 155, 30, 15, 200, 229, 124, 215, 244, 93, 46, 186, 171, 201, 109, 140,
         230, 62, 216, 245, 31, 125, 78, 156, 231, 47, 187, 202, 217, 94, 246, 141,
         63, 232, 172, 110, 247, 157, 79, 218, 203, 126, 233, 188, 248, 95, 173, 142,
         219, 111, 249, 234, 158, 127, 189, 204, 250, 235, 143, 174, 220, 205, 159, 251,
         190, 221, 175, 236, 237, 191, 206, 252, 222, 253, 207, 238, 223, 254, 239, 255],
        [0, 1, 2, 16, 3, 17, 4, 18, 32, 5, 33, 19, 6, 34, 48, 20,
         49, 7, 35, 21, 50, 64, 8, 36, 65, 22, 51, 37, 80, 9, 66, 52,
         23, 38, 81, 67, 10, 53, 24, 82, 68, 96, 39, 11, 54, 83, 97, 69,
         25, 98, 84, 40, 112, 55, 12, 70, 99, 113, 85, 26, 41, 56, 114, 100,
         13, 71, 128, 86, 27, 115, 101, 129, 42, 57, 72, 116, 14, 87, 130, 102,
         144, 73, 131, 117, 28, 58, 15, 88, 43, 145, 103, 132, 146, 118, 74, 160,
         89, 133, 104, 29, 59, 147, 119, 44, 161, 148, 90, 105, 134, 162, 120, 176,
         75, 135, 149, 30, 60, 163, 177, 45, 121, 91, 106, 164, 178, 150, 192, 136,
         165, 179, 31, 151, 193, 76, 122, 61, 137, 194, 107, 152, 180, 208, 46, 166,
         167, 195, 92, 181, 138, 209, 123, 153, 224, 196, 77, 168, 210, 182, 240, 108,
         197, 62, 154, 225, 183, 169, 211, 47, 139, 93, 184, 226, 212, 241, 198, 170,
         124, 155, 199, 78, 213, 185, 109, 227, 200, 63, 228, 242, 140, 214, 171, 186,
         156, 229, 243, 125, 94, 201, 244, 215, 216, 230, 141, 187, 202, 79, 172, 110,
         157, 245, 217, 231, 95, 246, 232, 126, 203, 247, 233, 173, 218, 142, 111, 158,
         188, 248, 127, 234, 219, 249, 189, 204, 143, 174, 159, 250, 235, 205, 220, 175,
         190, 251, 221, 191, 206, 236, 207, 237, 252, 222, 253, 223, 238, 239, 254, 255],
        [0, 16, 32, 48, 1, 64, 17, 80, 33, 96, 49, 2, 65, 112, 18, 81,
         34, 128, 50, 97, 3, 66, 144, 19, 113, 35, 82, 160, 98, 51, 129, 4,
         67, 176, 20, 114, 145, 83, 36, 99, 130, 52, 192, 5, 161, 68, 115, 21,
         146, 84, 208, 177, 37, 131, 100, 53, 162, 224, 69, 6, 116, 193, 147, 85,
         22, 240, 132, 38, 178, 101, 163, 54, 209, 117, 70, 7, 148, 194, 86, 179,
         225, 23, 133, 39, 164, 8, 102, 210, 241, 55, 195, 118, 149, 71, 180, 24,
         87, 226, 134, 165, 211, 40, 103, 56, 72, 150, 196, 242, 119, 9, 181, 227,
         88, 166, 25, 135, 41, 104, 212, 57, 151, 197, 120, 73, 243, 182, 136, 167,
         213, 89, 10, 228, 105, 152, 198, 26, 42, 121, 183, 244, 168, 58, 137, 229,
         74, 214, 90, 153, 199, 184, 11, 106, 245, 27, 122, 230, 169, 43, 215, 59,
         200, 138, 185, 246, 75, 12, 91, 154, 216, 231, 107, 28, 44, 201, 123, 170,
         60, 247, 232, 76, 139, 13, 92, 217, 186, 248, 155, 108, 29, 124, 45, 202,
         233, 171, 61, 14, 77, 140, 15, 249, 93, 30, 187, 156, 218, 46, 109, 125,
         62, 172, 78, 203, 31, 141, 234, 94, 47, 188, 63, 157, 110, 250, 219, 79,
         126, 204, 173, 142, 95, 189, 111, 235, 158, 220, 251, 127, 174, 143, 205, 236,
         159, 190, 221, 252, 175, 206, 237, 191, 253, 222, 238, 207, 254, 223, 239, 255]]
    var result: [3, 256, 3] u8
    for order in 3_u32
    {
        for index in 256_u32
        {
            let position = Positions[order, index]
            let above    = position >= 16 ? position - 16 : (position ? position - 1 : 0_u8)
            let left     = position & 15 ? position - 1 : above
            result[order, index, 0] = position
            result[order, index, 1] = order == 1 ? left : above
            result[order, index, 2] = order == 2 ? above : left
        }
    }

    return result
}

// The inverse transform need only process rows represented by the scan prefix.
private const KeyScan16Rows = #run
{
    var result: [3, 256] u8
    for order in 3_u32
    {
        var rows: u8
        for index in 256_u32
        {
            let position = KeyScan16[order, index, 0]
            rows = max(rows, (position >> 4) + 1)
            result[order, index] = rows
        }
    }

    return result
}

#[Swag.Inline]
func keyCoefficientRows16(scan, endOfBlock: u32)->u32 => KeyScan16Rows[scan, endOfBlock - 1]

// The 32x32 DCT uses the default scan with 16-bit raster indices.
private const KeyScan32 = #run
{
    const Positions: [1024] u16 = [
        0, 32, 1, 64, 33, 2, 96, 65, 34, 128, 3, 97, 66, 160, 129, 35,
        98, 4, 67, 130, 161, 192, 36, 99, 224, 5, 162, 193, 68, 131, 37, 100,
        225, 194, 256, 163, 69, 132, 6, 226, 257, 288, 195, 101, 164, 38, 258, 7,
        227, 289, 133, 320, 70, 196, 165, 290, 259, 228, 39, 321, 102, 352, 8, 197,
        71, 134, 322, 291, 260, 353, 384, 229, 166, 103, 40, 354, 323, 292, 135, 385,
        198, 261, 72, 9, 416, 167, 386, 355, 230, 324, 104, 293, 41, 417, 199, 136,
        262, 387, 448, 325, 356, 10, 73, 418, 231, 168, 449, 294, 388, 105, 419, 263,
        42, 200, 357, 450, 137, 480, 74, 326, 232, 11, 389, 169, 295, 420, 106, 451,
        481, 358, 264, 327, 201, 43, 138, 512, 482, 390, 296, 233, 170, 421, 75, 452,
        359, 12, 513, 265, 483, 328, 107, 202, 514, 544, 422, 391, 453, 139, 44, 234,
        484, 297, 360, 171, 76, 515, 545, 266, 329, 454, 13, 423, 203, 108, 546, 485,
        576, 298, 235, 140, 361, 330, 172, 547, 45, 455, 267, 577, 486, 77, 204, 362,
        608, 14, 299, 578, 109, 236, 487, 609, 331, 141, 579, 46, 15, 173, 610, 363,
        78, 205, 16, 110, 237, 611, 142, 47, 174, 79, 206, 17, 111, 238, 48, 143,
        80, 175, 112, 207, 49, 18, 239, 81, 113, 19, 50, 82, 114, 51, 83, 115,
        640, 516, 392, 268, 144, 20, 672, 641, 548, 517, 424, 393, 300, 269, 176, 145,
        52, 21, 704, 673, 642, 580, 549, 518, 456, 425, 394, 332, 301, 270, 208, 177,
        146, 84, 53, 22, 736, 705, 674, 643, 612, 581, 550, 519, 488, 457, 426, 395,
        364, 333, 302, 271, 240, 209, 178, 147, 116, 85, 54, 23, 737, 706, 675, 613,
        582, 551, 489, 458, 427, 365, 334, 303, 241, 210, 179, 117, 86, 55, 738, 707,
        614, 583, 490, 459, 366, 335, 242, 211, 118, 87, 739, 615, 491, 367, 243, 119,
        768, 644, 520, 396, 272, 148, 24, 800, 769, 676, 645, 552, 521, 428, 397, 304,
        273, 180, 149, 56, 25, 832, 801, 770, 708, 677, 646, 584, 553, 522, 460, 429,
        398, 336, 305, 274, 212, 181, 150, 88, 57, 26, 864, 833, 802, 771, 740, 709,
        678, 647, 616, 585, 554, 523, 492, 461, 430, 399, 368, 337, 306, 275, 244, 213,
        182, 151, 120, 89, 58, 27, 865, 834, 803, 741, 710, 679, 617, 586, 555, 493,
        462, 431, 369, 338, 307, 245, 214, 183, 121, 90, 59, 866, 835, 742, 711, 618,
        587, 494, 463, 370, 339, 246, 215, 122, 91, 867, 743, 619, 495, 371, 247, 123,
        896, 772, 648, 524, 400, 276, 152, 28, 928, 897, 804, 773, 680, 649, 556, 525,
        432, 401, 308, 277, 184, 153, 60, 29, 960, 929, 898, 836, 805, 774, 712, 681,
        650, 588, 557, 526, 464, 433, 402, 340, 309, 278, 216, 185, 154, 92, 61, 30,
        992, 961, 930, 899, 868, 837, 806, 775, 744, 713, 682, 651, 620, 589, 558, 527,
        496, 465, 434, 403, 372, 341, 310, 279, 248, 217, 186, 155, 124, 93, 62, 31,
        993, 962, 931, 869, 838, 807, 745, 714, 683, 621, 590, 559, 497, 466, 435, 373,
        342, 311, 249, 218, 187, 125, 94, 63, 994, 963, 870, 839, 746, 715, 622, 591,
        498, 467, 374, 343, 250, 219, 126, 95, 995, 871, 747, 623, 499, 375, 251, 127,
        900, 776, 652, 528, 404, 280, 156, 932, 901, 808, 777, 684, 653, 560, 529, 436,
        405, 312, 281, 188, 157, 964, 933, 902, 840, 809, 778, 716, 685, 654, 592, 561,
        530, 468, 437, 406, 344, 313, 282, 220, 189, 158, 996, 965, 934, 903, 872, 841,
        810, 779, 748, 717, 686, 655, 624, 593, 562, 531, 500, 469, 438, 407, 376, 345,
        314, 283, 252, 221, 190, 159, 997, 966, 935, 873, 842, 811, 749, 718, 687, 625,
        594, 563, 501, 470, 439, 377, 346, 315, 253, 222, 191, 998, 967, 874, 843, 750,
        719, 626, 595, 502, 471, 378, 347, 254, 223, 999, 875, 751, 627, 503, 379, 255,
        904, 780, 656, 532, 408, 284, 936, 905, 812, 781, 688, 657, 564, 533, 440, 409,
        316, 285, 968, 937, 906, 844, 813, 782, 720, 689, 658, 596, 565, 534, 472, 441,
        410, 348, 317, 286, 1000, 969, 938, 907, 876, 845, 814, 783, 752, 721, 690, 659,
        628, 597, 566, 535, 504, 473, 442, 411, 380, 349, 318, 287, 1001, 970, 939, 877,
        846, 815, 753, 722, 691, 629, 598, 567, 505, 474, 443, 381, 350, 319, 1002, 971,
        878, 847, 754, 723, 630, 599, 506, 475, 382, 351, 1003, 879, 755, 631, 507, 383,
        908, 784, 660, 536, 412, 940, 909, 816, 785, 692, 661, 568, 537, 444, 413, 972,
        941, 910, 848, 817, 786, 724, 693, 662, 600, 569, 538, 476, 445, 414, 1004, 973,
        942, 911, 880, 849, 818, 787, 756, 725, 694, 663, 632, 601, 570, 539, 508, 477,
        446, 415, 1005, 974, 943, 881, 850, 819, 757, 726, 695, 633, 602, 571, 509, 478,
        447, 1006, 975, 882, 851, 758, 727, 634, 603, 510, 479, 1007, 883, 759, 635, 511,
        912, 788, 664, 540, 944, 913, 820, 789, 696, 665, 572, 541, 976, 945, 914, 852,
        821, 790, 728, 697, 666, 604, 573, 542, 1008, 977, 946, 915, 884, 853, 822, 791,
        760, 729, 698, 667, 636, 605, 574, 543, 1009, 978, 947, 885, 854, 823, 761, 730,
        699, 637, 606, 575, 1010, 979, 886, 855, 762, 731, 638, 607, 1011, 887, 763, 639,
        916, 792, 668, 948, 917, 824, 793, 700, 669, 980, 949, 918, 856, 825, 794, 732,
        701, 670, 1012, 981, 950, 919, 888, 857, 826, 795, 764, 733, 702, 671, 1013, 982,
        951, 889, 858, 827, 765, 734, 703, 1014, 983, 890, 859, 766, 735, 1015, 891, 767,
        920, 796, 952, 921, 828, 797, 984, 953, 922, 860, 829, 798, 1016, 985, 954, 923,
        892, 861, 830, 799, 1017, 986, 955, 893, 862, 831, 1018, 987, 894, 863, 1019, 895,
        924, 956, 925, 988, 957, 926, 1020, 989, 958, 927, 1021, 990, 959, 1022, 991, 1023]
    var result: [1024, 4] u16
    var rows:   u16
    for index in 1024_u32
    {
        let position = Positions[index]
        let above    = position >= 32 ? position - 32 : (position ? position - 1 : 0_u16)
        let left     = position & 31 ? position - 1 : above
        rows = max(rows, (position >> 5) + 1)
        result[index, 0] = position
        result[index, 1] = above
        result[index, 2] = left
        result[index, 3] = rows
    }

    return result
}

// Rows outside the scan prefix are zero and need no horizontal transform.
#[Swag.Inline]
func keyCoefficientRows32(endOfBlock: u32)->u32 => KeyScan32[endOfBlock - 1, 3]

// The offset of each scan position's band in one plane of the probabilities: a band holds
// six contexts of three nodes. Larger transforms use the bands of the 4x4 one at their first
// positions, and band 5 from position 21 onward.
private const BandNodes = 6 * 3
private const KeyLargeBandOffsets = #run
{
    const Leading = [0_u8, 1, 1, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4]
    var result: [1024] u8
    for index in result.count
    {
        result[index] = cast(u8, BandNodes) * (index < Leading.count ? Leading[index] : 5_u8)
    }

    return result
}

func readTransformCoefficients!{Size: u32}(reader: *RangeReader, probabilities: *const CoefficientProbabilities, chroma: bool, scan: u32, initialContext: u32, coefficients: [*] s32)->u32 fail
{
    const BandOffsets4 = [0_u8, 18, 18, 36, 36, 36, 54, 54, 54, 54, 72, 72, 72, 90, 90, 90]

    // Each entry contains the raster position followed by the two energy neighbors.
    const Scan4: [3, 16, 3] u8 = [
        [[0, 0, 0], [4, 0, 0], [1, 0, 0], [5, 1, 4],
         [8, 4, 4], [2, 1, 1], [12, 8, 8], [9, 5, 8],
         [3, 2, 2], [6, 2, 5], [13, 9, 12], [10, 6, 9],
         [7, 3, 6], [14, 10, 13], [11, 7, 10], [15, 11, 14]],
        [[0, 0, 0], [1, 0, 0], [4, 0, 0], [2, 1, 1],
         [5, 4, 4], [3, 2, 2], [6, 5, 5], [8, 4, 4],
         [9, 8, 8], [7, 6, 6], [12, 8, 8], [10, 9, 9],
         [13, 12, 12], [11, 10, 10], [14, 13, 13], [15, 14, 14]],
        [[0, 0, 0], [4, 0, 0], [8, 4, 4], [1, 0, 0],
         [12, 8, 8], [5, 1, 1], [9, 5, 5], [2, 1, 1],
         [13, 9, 9], [6, 2, 2], [10, 6, 6], [3, 2, 2],
         [7, 3, 3], [14, 10, 10], [11, 7, 7], [15, 11, 11]]]
    const Scan8: [3, 64, 3] u8 = [
        [[0, 0, 0], [8, 0, 0], [1, 0, 0], [16, 8, 8],
         [9, 1, 8], [2, 1, 1], [17, 9, 16], [24, 16, 16],
         [10, 2, 9], [3, 2, 2], [18, 10, 17], [25, 17, 24],
         [32, 24, 24], [11, 3, 10], [4, 3, 3], [26, 18, 25],
         [33, 25, 32], [19, 11, 18], [40, 32, 32], [12, 4, 11],
         [34, 26, 33], [27, 19, 26], [5, 4, 4], [41, 33, 40],
         [20, 12, 19], [48, 40, 40], [13, 5, 12], [35, 27, 34],
         [42, 34, 41], [28, 20, 27], [21, 13, 20], [6, 5, 5],
         [49, 41, 48], [56, 48, 48], [36, 28, 35], [43, 35, 42],
         [29, 21, 28], [7, 6, 6], [14, 6, 13], [50, 42, 49],
         [57, 49, 56], [44, 36, 43], [22, 14, 21], [37, 29, 36],
         [15, 7, 14], [51, 43, 50], [58, 50, 57], [30, 22, 29],
         [45, 37, 44], [23, 15, 22], [52, 44, 51], [59, 51, 58],
         [38, 30, 37], [31, 23, 30], [60, 52, 59], [53, 45, 52],
         [46, 38, 45], [39, 31, 38], [61, 53, 60], [54, 46, 53],
         [47, 39, 46], [62, 54, 61], [55, 47, 54], [63, 55, 62]],
        [[0, 0, 0], [1, 0, 0], [2, 1, 1], [8, 0, 0],
         [9, 8, 8], [3, 2, 2], [16, 8, 8], [10, 9, 9],
         [4, 3, 3], [17, 16, 16], [11, 10, 10], [24, 16, 16],
         [5, 4, 4], [18, 17, 17], [25, 24, 24], [12, 11, 11],
         [19, 18, 18], [26, 25, 25], [32, 24, 24], [6, 5, 5],
         [13, 12, 12], [20, 19, 19], [33, 32, 32], [27, 26, 26],
         [7, 6, 6], [34, 33, 33], [40, 32, 32], [21, 20, 20],
         [28, 27, 27], [41, 40, 40], [14, 13, 13], [35, 34, 34],
         [48, 40, 40], [42, 41, 41], [29, 28, 28], [36, 35, 35],
         [49, 48, 48], [22, 21, 21], [43, 42, 42], [15, 14, 14],
         [56, 48, 48], [37, 36, 36], [50, 49, 49], [44, 43, 43],
         [30, 29, 29], [57, 56, 56], [23, 22, 22], [51, 50, 50],
         [58, 57, 57], [45, 44, 44], [38, 37, 37], [52, 51, 51],
         [31, 30, 30], [59, 58, 58], [53, 52, 52], [46, 45, 45],
         [60, 59, 59], [39, 38, 38], [61, 60, 60], [47, 46, 46],
         [54, 53, 53], [55, 54, 54], [62, 61, 61], [63, 62, 62]],
        [[0, 0, 0], [8, 0, 0], [16, 8, 8], [1, 0, 0],
         [24, 16, 16], [9, 1, 1], [32, 24, 24], [17, 9, 9],
         [2, 1, 1], [40, 32, 32], [25, 17, 17], [10, 2, 2],
         [33, 25, 25], [18, 10, 10], [48, 40, 40], [3, 2, 2],
         [26, 18, 18], [41, 33, 33], [11, 3, 3], [56, 48, 48],
         [19, 11, 11], [34, 26, 26], [4, 3, 3], [49, 41, 41],
         [27, 19, 19], [42, 34, 34], [12, 4, 4], [35, 27, 27],
         [20, 12, 12], [57, 49, 49], [50, 42, 42], [28, 20, 20],
         [5, 4, 4], [43, 35, 35], [13, 5, 5], [36, 28, 28],
         [58, 50, 50], [51, 43, 43], [21, 13, 13], [44, 36, 36],
         [6, 5, 5], [29, 21, 21], [59, 51, 51], [37, 29, 29],
         [14, 6, 6], [52, 44, 44], [22, 14, 14], [7, 6, 6],
         [45, 37, 37], [60, 52, 52], [30, 22, 22], [15, 7, 7],
         [38, 30, 30], [53, 45, 45], [23, 15, 15], [46, 38, 38],
         [31, 23, 23], [61, 53, 53], [39, 31, 31], [54, 46, 46],
         [47, 39, 39], [62, 54, 54], [55, 47, 47], [63, 55, 55]]]
    const Count     = Size * Size
    const EntrySize = Size == 32 ? 8_u32 : 3_u32
    let positions = Size == 4 ? cast([*] const u8, Scan4.buffer) :
                    (Size == 8 ? cast([*] const u8, Scan8.buffer) :
                     (Size == 16 ? cast([*] const u8, KeyScan16.buffer) : cast([*] const u8, KeyScan32.buffer)))
    let scanTable = positions + scan * Count * EntrySize
    let bands     = Size == 4 ? BandOffsets4.buffer : KeyLargeBandOffsets.buffer
    Swag.assert(initialContext <= 2)
    let planeNodes = cast([*] const u8, probabilities) + (chroma ? 6 * BandNodes : 0)

    var energy: [Count] u8

    var code      = reader.code
    var range     = reader.range
    var extraBits = reader.extraBits
    var bit: bool

    var index        = 0_u32
    var afterNonzero = true
    while index < Count
    {
        let entry = scanTable + EntrySize * index
        var position, above, left: u32
        #static if Size == 32
        {
            let wide = cast([*] const u16, entry)
            position = wide[0]
            above    = wide[1]
            left     = wide[2]
        }
        else
        {
            position = entry[0]
            above    = entry[1]
            left     = entry[2]
        }

        let context = index ? (1 + cast(u32, energy[above]) + energy[left]) >> 1 : initialContext
        let nodes   = planeNodes + bands[index] + 3 * context
        if afterNonzero
        {
            try reader.decide(nodes[0])
            if not bit
            {
                break
            }
        }

        try reader.decide(nodes[1])
        if not bit
        {
            // VP9 omits EOB decisions between consecutive ZERO tokens.
            afterNonzero = false
            index        += 1
            continue
        }

        afterNonzero     = true
        energy[position] = 1
        var magnitude = 1_s32
        let pivot     = nodes[2]
        try reader.decide(pivot)
        if bit
        {
            let pareto = cast([*] const u8, CoefficientParetoProbs.buffer) + 8 * (cast(u32, pivot) - 1)
            try reader.decide(pareto[0])
            if bit
            {
                reader.code      = code
                reader.range     = range
                reader.extraBits = extraBits
                magnitude        = try readLargeMagnitude(reader, pareto, ref energy[position])
                code             = reader.code
                range            = reader.range
                extraBits        = reader.extraBits
            }
            else
            {
                try reader.decide(pareto[1])
                if bit
                {
                    energy[position] = 3
                    try reader.decide(pareto[2])
                    magnitude = 3 + cast(s32, bit)
                }
                else
                {
                    energy[position] = 2
                    magnitude        = 2
                }
            }
        }

        try reader.decideHalf()
        coefficients[position] = bit ? -magnitude : magnitude
        index += 1
    }

    reader.code      = code
    reader.range     = range
    reader.extraBits = extraBits
    return index
}

// Every lane holds one independent transform along the four input vectors.
#[Swag.Inline]
private func inverseWalshPass4(rows: *[4] Simd.U32x4)
{
    let a          = cast #bit(Simd.S32x4, (deref rows)[0])
    let b          = cast #bit(Simd.S32x4, (deref rows)[1])
    let c          = cast #bit(Simd.S32x4, (deref rows)[2])
    let d          = cast #bit(Simd.S32x4, (deref rows)[3])
    let sum        = a + b
    let difference = c - d
    let middle     = (sum - difference) >> 1
    let low        = middle - d
    let high       = middle - b
    (deref rows)[0] = cast #bit(Simd.U32x4, sum - low)
    (deref rows)[1] = cast #bit(Simd.U32x4, low)
    (deref rows)[2] = cast #bit(Simd.U32x4, high)
    (deref rows)[3] = cast #bit(Simd.U32x4, difference + high)
}

#[Swag.Inline]
private func addPrediction4(residual: Simd.U32x4, pixels: [*] const u8)->Simd.S32x4
{
    let bytes = cast #bit(Simd.U8x16, Simd.splat(cast([*] const u32, pixels)[0]))
    let wide  = Simd.widenLow(Simd.widenLow(bytes))
    return cast #bit(Simd.S32x4, residual) + cast #bit(Simd.S32x4, wide)
}

func addLosslessResidual4(dst: [*] u8, stride: u32, coefficients: [*] const s32, endOfBlock: u32)
{
    // At quantizer zero the dequantization factor cancels the inverse transform's prescale.
    if endOfBlock == 1
    {
        let half = coefficients[0] >> 1
        let dc   = [coefficients[0] - half, half, half, half]
        for column in 4_u32
        {
            let bottom = dc[column] >> 1
            dst[column] = cast(u8, clamp(cast(s32, dst[column]) + dc[column] - bottom, 0, 255))
            for row in 1_u32 until 4
            {
                let offset = row * stride + column
                dst[offset] = cast(u8, clamp(cast(s32, dst[offset]) + bottom, 0, 255))
            }
        }

        return
    }

    var rows = [cast #bit(Simd.U32x4, Simd.load(coefficients)), cast #bit(Simd.U32x4, Simd.load(coefficients + 4)),
                cast #bit(Simd.U32x4, Simd.load(coefficients + 8)), cast #bit(Simd.U32x4, Simd.load(coefficients + 12))]

    // The integer rounding makes the horizontal and vertical pass order significant.
    Simd.transpose4x4(ref rows)
    inverseWalshPass4(ref rows)
    Simd.transpose4x4(ref rows)
    inverseWalshPass4(ref rows)

    let line0  = addPrediction4(rows[0], dst)
    let line1  = addPrediction4(rows[1], dst + stride)
    let line2  = addPrediction4(rows[2], dst + stride * 2)
    let line3  = addPrediction4(rows[3], dst + stride * 3)
    let packed = cast #bit(Simd.U32x4, Simd.packUnsigned(Simd.packSigned(line0, line1), Simd.packSigned(line2, line3)))
    cast([*] u32, dst)[0] = packed[0]
    cast([*] u32, dst + stride)[0]     = packed[1]
    cast([*] u32, dst + stride * 2)[0] = packed[2]
    cast([*] u32, dst + stride * 3)[0] = packed[3]
}
