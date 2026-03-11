// SPDX-License-Identifier: MIT
// Copyright (C) 2025-2026 - ZKNOX
pragma solidity ^0.8.25;

/// @title FalconNTT_Yul — Pure Yul baseline + packed VECOP (same zetas as FalconNTT.sol)
contract FalconNTT_Yul {
    uint256 constant n = 512;
    uint256 constant q = 12289;
    uint256 constant nm1modq = 12265;
    uint256 constant LOGN = 9;

    // Same zetas as FalconNTT.sol: zetas[k] = psi^{bitrev(k,9)} mod q, packed uint32 BE
    bytes constant ZETAS_PACKED = hex"00000001000005c7000020360000141a000010260000199900002d2f00000519000016e400000c7b000004bc0000299300000e25000026100000225100000dd600001c8f00002aba00002301000016910000139f0000193d00001660000011ef00000bbe00002549000002330000246200000a4100002c4c000012d500000a4f00002f750000073d000002d60000120300002b680000109f00000ad00000066300000b9300001ce10000093e00002416000023ee00002fb000002c1900001f2100002220000012c500002bdb000008f600002546000012ee000023c2000021810000243b00000c8100001c2300002ad300000492000026f2000003bb00002ceb00002094000023210000095c0000116400001b0300000b150000008200001eff00002c4800000ea40000197a00002cc6000013cb0000276c00002f8b0000265500001f4b00000689000014d300001c8400002a9c000026240000105100002201000001e0000024e7000003fe00002ff80000169f00002de10000265d00002eae00002f7000001a5b000021cc00000d8300000aab000020a5000018ea00001ce70000292200000e7b000021930000143b00000d360000016300001087000009f40000235800002d2800000cd9000028240000232d000024c0000013e4000027d8000019860000121800001124000004ec0000014e0000097a000005940000296100000d480000095f00001447000023c100002439000000f300000bb80000029f00000dcb00002e2500000f9100001cd80000277f000029f900001a4a00002e5d0000235200000a7e00000b9900000f8a0000224b00001b2d000024d0000009420000203100002738000024bd00002b8000000c720000151f000027b30000065e00000cc70000202800002968000022dd0000113e00000b1f0000278300001114000025250000144b00001ce200002a350000270000001c4f00000fd5000025ac00002f900000133700000876000020b600002f61000023b400001eac000000030000059200001dd3000029100000067f000021cd0000134a00000a90000014ab0000149d0000049000002b4a000023510000085f00002bd800002e6d000012250000100000002e14000015440000094d00002a9f00000778000010f100002e4e00001370000029ba00002c960000213d00002c170000139300001f45000013e00000267c000021c3000024560000187b00000976000017970000088b00000a0600002a610000214e000024070000001b00001c250000066000001cec000003f90000102f00001d9700002f0f00002a000000218900000a7600001c6600002de000000ef900000ec200002e7b00000305000013ed00002bd6000026a0000001ba000024a1000019bf0000016200001d0400001394000009b100000415000024d60000283e0000295b0000221400002d7300001bab000015990000238200002fc9000018080000135400000190000006c00000191b000017f800001ada00000e3b00002ab20000153b000004e600002c340000281000000f9e0000287f000020da00002e2d0000206d00002e830000013c00001b2600001546000017cd00000e7e00001e8e000012b500001d74000015a100000ecd000000930000155000001ea000002be700001e490000154500000f1400002586000004a600002117000017e600001725000003fa0000224700000411000007b5000015c600002b030000092800000feb000014c3000010e4000013340000278800002df700001c2a000023430000188900002c8c00001c70000007a400002c1600000dcc00002f1000002fc70000045100002f73000016310000226c0000229300000b1c000003cf00001074000021ef000017b4000001a50000201100000e1000000cbf00001df1000017bd000012ae000019030000242c000015da00001f8c00002e090000025d000027030000155c000003f200000313000022670000147900002499000023ca00001fb8000013c100001da700000d7500001d550000080100001cd100002ad8000000c0000001af000029d6000009c90000171200002f6a000027b20000208c000024ea0000190f000002a50000185a00000d0800002fcd0000239b0000052b00000ace00000c4e0000052700002033000002c500001f710000220f00002cbe000018500000039a00002e480000201200000422000007a600001f1f000027e300002ba900000040000021b900002d56000026660000196b0000061e00000b840000263a000018e200001eb000000efa000014890000292e000023ce000024130000156e0000057c00002ebc0000047a00002c4d00000e90000020300000189b00000487000017d3000001270000168600002d750000214f00000b67000020510000201400000d0100001f370000257d000000a8000029c7000007aa000013f2000018b8000014b10000181a00000f740000055000002b5100001bc10000260600001817000024bf0000070d000007a200000803000017fe0000098f00000f7b00002dc10000229700002238000024a5000000da000026c8000028ce0000242b00001013000014d500002812000016f4000008e90000009c000025320000208000000f97000001c5000018ed00002e5f00002145000012a600001acc000012810000050d000027f8000014f90000237f00001e740000015e000005e8000028ea00001afa000005d1000009c40000062f000018cb00002b1200002fd0000018e6000005cb00000bc10000069d000002d3000000ae00000ab20000191500000a5f0000199a0000284a00000ead0000249400002ea600001d6f000028bf000001aa00000cf3";

    // ===============================================================
    //  PURE YUL NTT (baseline, unchanged from ZKNOX_NTT_falcon.sol)
    // ===============================================================

    function _nttFwd_yul(uint256[] memory a) internal pure returns (uint256[] memory) {
        uint256[32] memory psirev = [
            uint256(0x16e40c7b04bc29930e25261022510dd61fdb166802d22ae80fcb1be72a3a0001),
            0x5471c8f1970230116c4139f1e1216602549244324622dce2c4c25c00a4f1d2c,
            0x270b2bdb222012c50e8023c2254612ee2ad313de0bc623802ceb2c462b6f090f,
            0x2d2b1dfe28c42f752531299e1f622b68093e24161ce1246e2c191f212fb00c13,
            0x27d81c1d0cd40b410ca902d9232807dd06a00594014e097a19861218112404ec,
            0x18ea1ce720a525561a5b00910d830e351f7a260d2e9e0d36218629221bc62193,
            0x2624056522011fb01c841b2e10b629780220169f0153265d000903fe01e024e7,
            0x1b030b1500821eff095c116423210f6d1c360895007609ac1687033b215d2c48,
            0x2bec0b2b26501394164224a112fd01620ec22108030501862bd61c1401ba0961,
            0x2de0139b0e78258b1fd2126a00f206012a61214e2407001b1c2506601cec03f9,
            0x268b186a277625fb0bab17860e3e267c2c96213d29ba1c911f4513e0139303ea,
            0x77805622e4e1f10094d1abd200101ed0cb02b4a149d04901ddc2e6d085f2bd8,
            0x2910067f1dd32a6f0a9014ab134a0e3411552ffe0c4d2f611cca2f900f4b0876,
            0x5cc1ce22525144b0a550fd527001c4f1114087e1ec324e2233a0fd906990d24,
            0x2031273824bd2b800c72151f27b3065e0db614d40b3126bf2468207725832352,
            0x1dc0dcb13290f910608277f01a41a4a00f30bc8029f244923c11bba22b926a2,
            0x118d237f27f814f9150728ea015e05e818cb29d22a30263d05cb171b04ef0031,
            0x129207422e57230e0b6d015b2154284a02d300ae069d24400a5f199a1915254f,
            0x28f424bf27fe07a2267217fe02400f7b22380d6a00da0b5c28ce093910130bd6,
            0x50d1d801d5b15352e3c171401a20ebc14d5281216f408e9009c253220800f97,
            0x20302171048717662c4d2b872a850145249a214f0fed2051028c168617d30127,
            0x14b1181a0f7405502b511bc126061817063a28571c0f17490a842f5910ca0d01,
            0x2cbe1850220f1090052723b302c50fce081e045810e207a601b9039a2bdf2012,
            0x1b780efa18e21eb01a932413292e23ce263a247d169629e32fc10e4802ab099b,
            0x2800133005292f41228c12ac125a13c10313226703f21aa523ca1fb824991b88,
            0x27b2009724ea0f75171226382e52062b0c662fcd2533052b22f9185a190f02a5,
            0x10742c320d6e24e52bb0008e19d00d9518892c8c1c7007a42c160dcc2f102fc7,
            0x1df117bd0cbf21f117b40e1220112e5c2da408fe01f81f8c16fe12ae1a27242c,
            0x2be71e4915450f14258604a6211717e621342f6e1ab11161128d1a601d4c1e8e,
            0x2c0717252bf022471a3b07b526d92b0314c3201613341f1d2df70879234313d7,
            0x294101901808135421c61ada191b17f82fc90c7f14561a6807c306a60ded028e,
            0x2b1b03cd1ac62ab207820f27206328102e83013c206d01d417cd0e7e154614db
        ];
        uint256 t = n; uint256 m = 1;
        assembly ("memory-safe") {
            let base := add(a, 32)
            for {} lt(m, n) {} {
                t := shr(1, t)
                let t_bytes := shl(5, t)
                for { let i := 0 } lt(i, m) { i := add(i, 1) } {
                    let mi := add(m, i)
                    let S := mload(add(psirev, shl(5, shr(4, mi))))
                    S := and(shr(shl(4, and(mi, 0xf)), S), 0xffff)
                    let ptr := add(base, shl(6, mul(i, t)))
                    let ptr_end := add(ptr, t_bytes)
                    for {} lt(ptr, ptr_end) { ptr := add(ptr, 32) } {
                        let U := mload(ptr)
                        let ptr_t := add(ptr, t_bytes)
                        let V := mulmod(mload(ptr_t), S, q)
                        mstore(ptr_t, addmod(U, sub(q, V), q))
                        mstore(ptr, addmod(U, V, q))
                    }
                }
                m := shl(1, m)
            }
        }
        return a;
    }

    function _nttInv_yul(uint256[] memory a) internal pure returns (uint256[] memory) {
        uint256[32] memory psirev = [
            uint256(0x222b0db009f121dc066e2b452386191d05192d2f19991026141a203605c70001),
            0x12d525b20a4103b502330b9f0bbe0ab819a111ef1c62193d0d00169113722aba,
            0x23ee005110e003e80b9313200beb26c30499109f06630ad0008c073d120302d6,
            0x26f2049203bb03160c81243b1c23052e1d130abb0c3f21811d3c0de1042608f6,
            0x3b90ea42cc6197a26552f8b276c13cb20940ce01e9d26a511022f7f24ec14fe,
            0xb1a2e212c032ff809a42eae19622de106891f4b14d3137d10510e002a9c09dd,
            0xe6e143b06df0e7b22cb016309f4108721cc227e2f7015a60aab0f5c131a1717,
            0x2b151edd1de9167b26872eb32a6d296128240cd92d28235824c0232d13e40829,
            0x95f0d4814470c400bb82d6224392f0e15b72e5d088229f920701cd822362e25,
            0xcaf0a7e0f8a0b99094224d01b2d224b29a3084e1ae2238f04810b4408c90fd0,
            0x22dd296820280cc70b1f113e27831eed13b20901202c25ac1bb60adc131f2a35,
            0x278b20b60071133700a023b400031eac21cd1cb71b5625710592122e298206f1,
            0x42927a2019412252b711b6404b723512e141000154426b410f101b32a9f2889,
            0x2c171c6e1c2110bc137006470ec4036b098521c3187b24560a06088b17970976,
            0x2c08131529a113dc2fe60bfa0eb305a02a002f0f1d97102f0a7621891c660221,
            0x26a02e4713ed042b2e7b2cfc0ef9213f2e9f1d040b6019bf1c6d09b124d60415,
            0x1b261abb218318342e2d0f942ec5017e07f10f9e20da287f054f153b2c3404e6,
            0x2d732214295b283e15991bab23820038180916e615270e3b1cad17f92e7106c0,
            0x1c2a0cbe2788020a10e41ccd0feb1b3e04fe0928284c15c60dba041118dc03fa,
            0x117312b515a11d741ea0155000930ecd181b0eea2b5b0a7b20ed1abc11b8041a,
            0xbd515da1d53190310752e092703025d01a50ff021ef184d0e10234218441210,
            0x3a00f1223503eb285d139103751778226c16312f7304510b1c229303cf1f8d,
            0x2d5c16f217a70d082ad60ace0034239b29d601af09c918ef208c0b172f6a084f,
            0x14790b6810490c37155c2c0f0d9a2cee1c401da71d550d7500c02ad81cd10801,
            0x26662d5621b90040061e196b0b8409c70c3306d30bee156e1151171f21071489,
            0xfef04222c672e48285b1f1f2ba927e320332d3c0c4e2ada1f710df217b10343,
            0x23001f3700a8257d18b813f207aa29c717ea09fb144004b02ab1208d17e71b50,
            0x2eda182e197b2d750fb020140eb20b672ebc057c047a03b4189b2b7a0e900fd1,
            0x206a0f810acf2f652718190d07ef1b2c21452e5f18ed01c51acc12a612812af4,
            0x242b1fee26c8073324a52f2722970dc920862dc11803098f285f08030b42070d,
            0xab216ec166725a20bc129642f532d2e07b70ead2ea624940cf301aa28bf1d6f,
            0x2fd02b1218e62a3609c405d1062f17362a192ea307171afa1b0808090c821e74
        ];
        uint256 t = 1; uint256 m = n;
        assembly ("memory-safe") {
            let base := add(a, 32)
            for {} gt(m, 1) {} {
                let h := shr(1, m)
                let t_bytes := shl(5, t)
                let stride := shl(1, t_bytes)
                let group_ptr := base
                for { let i := 0 } lt(i, h) { i := add(i, 1) } {
                    let hi := add(h, i)
                    let S := mload(add(psirev, shl(5, shr(4, hi))))
                    S := and(shr(shl(4, and(hi, 0xf)), S), 0xffff)
                    let ptr := group_ptr
                    let ptr_end := add(ptr, t_bytes)
                    for {} lt(ptr, ptr_end) { ptr := add(ptr, 32) } {
                        let U := mload(ptr)
                        let ptr_t := add(ptr, t_bytes)
                        let V := mload(ptr_t)
                        mstore(ptr_t, mulmod(addmod(U, sub(q, V), q), S, q))
                        mstore(ptr, addmod(U, V, q))
                    }
                    group_ptr := add(group_ptr, stride)
                }
                t := shl(1, t)
                m := shr(1, m)
            }
            let ptr := base
            let ptr_end := add(base, shl(5, n))
            for {} lt(ptr, ptr_end) { ptr := add(ptr, 32) } {
                mstore(ptr, mulmod(mload(ptr), nm1modq, q))
            }
        }
        return a;
    }

    function _vecmul_yul(uint256[] memory a, uint256[] memory b) internal pure returns (uint256[] memory res) {
        res = new uint256[](n);
        assembly ("memory-safe") {
            let aP := add(a, 32)
            let bP := add(b, 32)
            let rP := add(res, 32)
            let eP := add(rP, shl(5, n))
            for {} lt(rP, eP) {} {
                mstore(rP, mulmod(mload(aP), mload(bP), q))
                aP := add(aP, 32)
                bP := add(bP, 32)
                rP := add(rP, 32)
            }
        }
    }

    // ===============================================================
    //  PACKED VECOP NTT — same zetas & indexing as FalconNTT.sol
    //  zetas[k] read from ZETAS_PACKED (2048 bytes, uint32 BE)
    //  Forward: zetas[base + group], base = 1 << layer
    //  Inverse: zetas[kTop - group], kTop = (1 << (9-s)) - 1
    // ===============================================================

    /// @dev Read zetas[k] from packed bytes in memory at zetasPtr
    ///      k-th uint32 is at byte offset k*4, which is in word k/8 at position k%8
    // Inline pattern: and(shr(sub(224, shl(5, and(k, 7))), mload(add(zp, shl(5, shr(3, k))))), 0xffffffff)

    function _nttFwd_vecop(uint256[] memory a) internal view returns (uint256[] memory result) {
        result = new uint256[](n);
        bytes memory zRaw = ZETAS_PACKED;

        assembly ("memory-safe") {
            mstore(0x00, add(zRaw, 32))  // zp spilled to scratch

            // Memory layout: data(2048) | vecBuf(2208) | tmp(2048) | out(2048)
            let data := mload(0x40)
            mstore(0x40, add(data, 8352))

            // Pack uint256[] → packed uint32
            {
                let src := add(a, 32)
                for { let i := 0 } lt(i, 64) { i := add(i, 1) } {
                    let b := mul(i, 256)
                    let w := shl(224, and(mload(add(src, b)), 0xffffffff))
                    w := or(w, shl(192, and(mload(add(src, add(b, 32))), 0xffffffff)))
                    w := or(w, shl(160, and(mload(add(src, add(b, 64))), 0xffffffff)))
                    w := or(w, shl(128, and(mload(add(src, add(b, 96))), 0xffffffff)))
                    w := or(w, shl(96,  and(mload(add(src, add(b, 128))), 0xffffffff)))
                    w := or(w, shl(64,  and(mload(add(src, add(b, 160))), 0xffffffff)))
                    w := or(w, shl(32,  and(mload(add(src, add(b, 192))), 0xffffffff)))
                    w := or(w,          and(mload(add(src, add(b, 224))), 0xffffffff))
                    mstore(add(data, shl(5, i)), w)
                }
            }

            // Fixed header
            mstore(add(data, 2080), q) // vecBuf+32

            for { let layer := 0 } lt(layer, 9) { layer := add(layer, 1) } {
                let s := sub(8, layer)
                let base_idx := shl(layer, 1) // 1 << layer

                // === Prepare MUL: zetas[bit_s=0] + data[bit_s=1] ===
                mstore(add(data, 2048), 0x2a) // '*'
                mstore(add(data, 2112), s)     // inBit
                mstore(add(data, 2144), s)     // outBit
                mstore(add(data, 2176), 1)     // outSide

                for { let wi := 0 } lt(wi, 64) { wi := add(wi, 1) } {
                    let off := shl(5, wi)
                    let fi := shl(3, wi)  // first element index in this word

                    // Build word: for each of 8 positions, pick twiddle or data
                    let wrd := 0
                    for { let j := 0 } lt(j, 8) { j := add(j, 1) } {
                        let idx := add(fi, j)
                        let sh := sub(224, shl(5, j))
                        switch and(idx, shl(s, 1))
                        case 0 {
                            // Twiddle: zetas[base_idx + (idx >> (s+1))]
                            let k := add(base_idx, shr(add(s, 1), idx))
                            let zval := and(shr(sub(224, shl(5, and(k, 7))), mload(add(mload(0x00), shl(5, shr(3, k))))), 0xffffffff)
                            wrd := or(wrd, shl(sh, zval))
                        }
                        default {
                            // Data element
                            let dw := mload(add(data, off))
                            wrd := or(wrd, and(shl(sh, 0xffffffff), dw))
                        }
                    }
                    mstore(add(add(data, 2208), off), wrd)
                }

                // VECOP MUL → out (data+6304)
                if iszero(staticcall(gas(), 0x20, add(data, 2048), 2208, add(data, 6304), 2048)) { revert(0,0) }

                // === Merge data[side0] + mulOut[side1] for ADD/SUB ===
                for { let wi := 0 } lt(wi, 64) { wi := add(wi, 1) } {
                    let off := shl(5, wi)
                    let fi := shl(3, wi)
                    let dw := mload(add(data, off))
                    let ow := mload(add(add(data, 6304), off))
                    let wrd := 0
                    for { let j := 0 } lt(j, 8) { j := add(j, 1) } {
                        let sh := sub(224, shl(5, j))
                        let mask := shl(sh, 0xffffffff)
                        switch and(add(fi, j), shl(s, 1))
                        case 0 { wrd := or(wrd, and(dw, mask)) }
                        default { wrd := or(wrd, and(ow, mask)) }
                    }
                    mstore(add(add(data, 2208), off), wrd)
                }

                // VECOP ADD → tmp (data+4256)
                mstore(add(data, 2048), 0x2b) // '+'
                mstore(add(data, 2176), 0)     // outSide=0
                if iszero(staticcall(gas(), 0x20, add(data, 2048), 2208, add(data, 4256), 2048)) { revert(0,0) }

                // VECOP SUB → out (data+6304)
                mstore(add(data, 2048), 0x2d) // '-'
                mstore(add(data, 2176), 1)     // outSide=1
                if iszero(staticcall(gas(), 0x20, add(data, 2048), 2208, add(data, 6304), 2048)) { revert(0,0) }

                // === Merge ADD[side0] + SUB[side1] → data ===
                for { let wi := 0 } lt(wi, 64) { wi := add(wi, 1) } {
                    let off := shl(5, wi)
                    let fi := shl(3, wi)
                    let aw := mload(add(add(data, 4256), off))
                    let sw := mload(add(add(data, 6304), off))
                    let wrd := 0
                    for { let j := 0 } lt(j, 8) { j := add(j, 1) } {
                        let sh := sub(224, shl(5, j))
                        let mask := shl(sh, 0xffffffff)
                        switch and(add(fi, j), shl(s, 1))
                        case 0 { wrd := or(wrd, and(aw, mask)) }
                        default { wrd := or(wrd, and(sw, mask)) }
                    }
                    mstore(add(data, off), wrd)
                }
            }

            // Unpack
            {
                let dst := add(result, 32)
                for { let i := 0 } lt(i, 64) { i := add(i, 1) } {
                    let w := mload(add(data, shl(5, i)))
                    let b := mul(i, 256)
                    mstore(add(dst, b),              and(shr(224, w), 0xffffffff))
                    mstore(add(dst, add(b, 32)),     and(shr(192, w), 0xffffffff))
                    mstore(add(dst, add(b, 64)),     and(shr(160, w), 0xffffffff))
                    mstore(add(dst, add(b, 96)),     and(shr(128, w), 0xffffffff))
                    mstore(add(dst, add(b, 128)),    and(shr(96, w), 0xffffffff))
                    mstore(add(dst, add(b, 160)),    and(shr(64, w), 0xffffffff))
                    mstore(add(dst, add(b, 192)),    and(shr(32, w), 0xffffffff))
                    mstore(add(dst, add(b, 224)),    and(w, 0xffffffff))
                }
            }
        }
    }

    function _nttInv_vecop(uint256[] memory a) internal view returns (uint256[] memory result) {
        result = new uint256[](n);
        bytes memory zRaw = ZETAS_PACKED;

        assembly ("memory-safe") {
            mstore(0x00, add(zRaw, 32))  // zp spilled to scratch

            let data := mload(0x40)
            mstore(0x40, add(data, 8352))

            // Pack
            {
                let src := add(a, 32)
                for { let i := 0 } lt(i, 64) { i := add(i, 1) } {
                    let b := mul(i, 256)
                    let w := shl(224, and(mload(add(src, b)), 0xffffffff))
                    w := or(w, shl(192, and(mload(add(src, add(b, 32))), 0xffffffff)))
                    w := or(w, shl(160, and(mload(add(src, add(b, 64))), 0xffffffff)))
                    w := or(w, shl(128, and(mload(add(src, add(b, 96))), 0xffffffff)))
                    w := or(w, shl(96,  and(mload(add(src, add(b, 128))), 0xffffffff)))
                    w := or(w, shl(64,  and(mload(add(src, add(b, 160))), 0xffffffff)))
                    w := or(w, shl(32,  and(mload(add(src, add(b, 192))), 0xffffffff)))
                    w := or(w,          and(mload(add(src, add(b, 224))), 0xffffffff))
                    mstore(add(data, shl(5, i)), w)
                }
            }

            mstore(add(data, 2080), q)

            for { let s := 0 } lt(s, 9) { s := add(s, 1) } {
                // Copy data → vecData for ADD/SUB input
                for { let wi := 0 } lt(wi, 64) { wi := add(wi, 1) } {
                    mstore(add(add(data, 2208), shl(5, wi)), mload(add(data, shl(5, wi))))
                }

                // ADD → tmp (data+4256)
                mstore(add(data, 2048), 0x2b)
                mstore(add(data, 2112), s)
                mstore(add(data, 2144), s)
                mstore(add(data, 2176), 0)
                if iszero(staticcall(gas(), 0x20, add(data, 2048), 2208, add(data, 4256), 2048)) { revert(0,0) }

                // SUB → out (data+6304)
                mstore(add(data, 2048), 0x2d)
                mstore(add(data, 2176), 1)
                if iszero(staticcall(gas(), 0x20, add(data, 2048), 2208, add(data, 6304), 2048)) { revert(0,0) }

                // === Prepare MUL: neg_zetas[side0] + subOut[side1] ===
                let kTop := sub(shl(sub(9, s), 1), 1)

                mstore(add(data, 2048), 0x2a) // '*'
                mstore(add(data, 2176), 1)

                for { let wi := 0 } lt(wi, 64) { wi := add(wi, 1) } {
                    let off := shl(5, wi)
                    let fi := shl(3, wi)
                    let sw := mload(add(add(data, 6304), off)) // subOut
                    let wrd := 0
                    for { let j := 0 } lt(j, 8) { j := add(j, 1) } {
                        let idx := add(fi, j)
                        let sh := sub(224, shl(5, j))
                        let mask := shl(sh, 0xffffffff)
                        switch and(idx, shl(s, 1))
                        case 0 {
                            let k := sub(kTop, shr(add(s, 1), idx))
                            let zval := and(shr(sub(224, shl(5, and(k, 7))), mload(add(mload(0x00), shl(5, shr(3, k))))), 0xffffffff)
                            let negz := sub(q, zval)
                            wrd := or(wrd, shl(sh, negz))
                        }
                        default {
                            wrd := or(wrd, and(sw, mask))
                        }
                    }
                    mstore(add(add(data, 2208), off), wrd)
                }

                // VECOP MUL → out (data+6304)
                if iszero(staticcall(gas(), 0x20, add(data, 2048), 2208, add(data, 6304), 2048)) { revert(0,0) }

                // === Merge ADD[side0] + MUL[side1] → data ===
                for { let wi := 0 } lt(wi, 64) { wi := add(wi, 1) } {
                    let off := shl(5, wi)
                    let fi := shl(3, wi)
                    let aw := mload(add(add(data, 4256), off))
                    let mw := mload(add(add(data, 6304), off))
                    let wrd := 0
                    for { let j := 0 } lt(j, 8) { j := add(j, 1) } {
                        let sh := sub(224, shl(5, j))
                        let mask := shl(sh, 0xffffffff)
                        switch and(add(fi, j), shl(s, 1))
                        case 0 { wrd := or(wrd, and(aw, mask)) }
                        default { wrd := or(wrd, and(mw, mask)) }
                    }
                    mstore(add(data, off), wrd)
                }
            }

            // Scale by n^{-1}
            for { let wi := 0 } lt(wi, 64) { wi := add(wi, 1) } {
                let off := shl(5, wi)
                let word := mload(add(data, off))
                let nw := 0
                for { let j := 0 } lt(j, 8) { j := add(j, 1) } {
                    let sh := sub(224, shl(5, j))
                    nw := or(nw, shl(sh, mulmod(and(shr(sh, word), 0xffffffff), nm1modq, q)))
                }
                mstore(add(data, off), nw)
            }

            // Unpack
            {
                let dst := add(result, 32)
                for { let i := 0 } lt(i, 64) { i := add(i, 1) } {
                    let w := mload(add(data, shl(5, i)))
                    let b := mul(i, 256)
                    mstore(add(dst, b),              and(shr(224, w), 0xffffffff))
                    mstore(add(dst, add(b, 32)),     and(shr(192, w), 0xffffffff))
                    mstore(add(dst, add(b, 64)),     and(shr(160, w), 0xffffffff))
                    mstore(add(dst, add(b, 96)),     and(shr(128, w), 0xffffffff))
                    mstore(add(dst, add(b, 128)),    and(shr(96, w), 0xffffffff))
                    mstore(add(dst, add(b, 160)),    and(shr(64, w), 0xffffffff))
                    mstore(add(dst, add(b, 192)),    and(shr(32, w), 0xffffffff))
                    mstore(add(dst, add(b, 224)),    and(w, 0xffffffff))
                }
            }
        }
    }

    // ===============================================================
    //  PUBLIC API
    // ===============================================================
    function nttFwdYul(uint256[] memory a) external pure returns (uint256[] memory) { return _nttFwd_yul(a); }
    function nttInvYul(uint256[] memory a) external pure returns (uint256[] memory) { return _nttInv_yul(a); }
    function nttFwdVecop(uint256[] memory a) external view returns (uint256[] memory) { return _nttFwd_vecop(a); }
    function nttInvVecop(uint256[] memory a) external view returns (uint256[] memory) { return _nttInv_vecop(a); }

    // ===============================================================
    //  GAS MEASUREMENT
    // ===============================================================
    function _makeTestPoly() internal pure returns (uint256[] memory a) {
        a = new uint256[](n);
        for (uint256 i = 0; i < n; i++) a[i] = (i * 37 + 5) % q;
    }
    function gasNttFwdYul() external view returns (uint256 g) {
        uint256[] memory a = _makeTestPoly(); uint256 g0 = gasleft(); _nttFwd_yul(a); g = g0 - gasleft();
    }
    function gasNttInvYul() external view returns (uint256 g) {
        uint256[] memory a = _makeTestPoly(); a = _nttFwd_yul(a); uint256 g0 = gasleft(); _nttInv_yul(a); g = g0 - gasleft();
    }
    function gasNttFwdVecop() external view returns (uint256 g) {
        uint256[] memory a = _makeTestPoly(); uint256 g0 = gasleft(); _nttFwd_vecop(a); g = g0 - gasleft();
    }
    function gasNttInvVecop() external view returns (uint256 g) {
        uint256[] memory a = _makeTestPoly(); a = _nttFwd_yul(a); uint256 g0 = gasleft(); _nttInv_vecop(a); g = g0 - gasleft();
    }

    // ===============================================================
    //  TESTS
    // ===============================================================
    function testRoundtripYul() external pure returns (bool) {
        uint256[] memory a = _makeTestPoly();
        uint256[] memory c = new uint256[](n);
        for (uint256 i = 0; i < n; i++) c[i] = a[i];
        a = _nttFwd_yul(a); a = _nttInv_yul(a);
        for (uint256 i = 0; i < n; i++) require(a[i] == c[i], "yul rt");
        return true;
    }
    function testRoundtripVecop() external view returns (bool) {
        uint256[] memory a = _makeTestPoly();
        uint256[] memory c = new uint256[](n);
        for (uint256 i = 0; i < n; i++) c[i] = a[i];
        a = _nttFwd_vecop(a); a = _nttInv_vecop(a);
        for (uint256 i = 0; i < n; i++) require(a[i] == c[i], "vecop rt");
        return true;
    }
    function testConvolution() external pure returns (bool) {
        uint256[] memory a = new uint256[](n);
        uint256[] memory b = new uint256[](n);
        a[0] = 1; a[1] = 2; a[2] = 3; b[0] = 4; b[1] = 5;
        a = _nttFwd_yul(a); b = _nttFwd_yul(b); a = _vecmul_yul(a, b); a = _nttInv_yul(a);
        require(a[0] == 4, "c0"); require(a[1] == 13, "c1"); require(a[2] == 22, "c2"); require(a[3] == 15, "c3");
        for (uint256 i = 4; i < n; i++) require(a[i] == 0, "ct");
        return true;
    }
    function runAllTests() external view returns (string memory) {
        this.testRoundtripYul(); this.testRoundtripVecop(); this.testConvolution();
        return "ALL PASSED";
    }
}
