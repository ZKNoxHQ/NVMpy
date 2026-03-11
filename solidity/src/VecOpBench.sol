// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title VecOpBench — Gas benchmarks for each VECOP precompile operation
contract VecOpBench {

    function _benchOp(uint256 opCode, uint256 modulus, uint256 N, uint256 inBit) internal view returns (uint256 gasUsed) {
        assembly {
            let totalLanes := mul(N, 2)
            let packedLen  := mul(totalLanes, 4)
            let inputLen   := add(160, packedLen)
            let buf := mload(0x40)
            mstore(0x40, add(buf, add(inputLen, packedLen)))

            // Header: opCode is uint256, stored right-aligned → flag[31] = opCode & 0xFF
            mstore(buf, opCode)
            mstore(add(buf, 32), modulus)
            mstore(add(buf, 64), inBit)
            mstore(add(buf, 96), inBit)
            mstore(add(buf, 128), 0)

            // Fill test data
            let data := add(buf, 160)
            for { let wi := 0 } lt(wi, shr(3, totalLanes)) { wi := add(wi, 1) } {
                let w := 0
                for { let j := 0 } lt(j, 8) { j := add(j, 1) } {
                    let idx := add(mul(wi, 8), j)
                    let v := mod(add(mul(idx, 37), 5), 12289)
                    w := or(w, shl(sub(224, mul(j, 32)), v))
                }
                mstore(add(data, shl(5, wi)), w)
            }

            let outPtr := add(buf, inputLen)
            let g0 := gas()
            if iszero(staticcall(gas(), 0x20, buf, inputLen, outPtr, packedLen)) { revert(0,0) }
            gasUsed := sub(g0, gas())
        }
    }

    // ADD = 0x2b = '+', SUB = 0x2d = '-', MUL = 0x2a = '*'
    function benchAdd256() external view returns (uint256) { return _benchOp(0x2b, 12289, 256, 8); }
    function benchAdd512() external view returns (uint256) { return _benchOp(0x2b, 12289, 512, 9); }
    function benchSub256() external view returns (uint256) { return _benchOp(0x2d, 12289, 256, 8); }
    function benchSub512() external view returns (uint256) { return _benchOp(0x2d, 12289, 512, 9); }
    function benchMul256() external view returns (uint256) { return _benchOp(0x2a, 12289, 256, 8); }
    function benchMul512() external view returns (uint256) { return _benchOp(0x2a, 12289, 512, 9); }

    // DOT = "dot-product" string at end of 32-byte flag
    function benchDot256() external view returns (uint256 gasUsed) {
        assembly {
            let N := 256
            let totalLanes := 512
            let packedLen := 2048
            let inputLen := 2208
            let buf := mload(0x40)
            mstore(0x40, add(buf, add(inputLen, packedLen)))

            // "dot-product" = 11 bytes, right-aligned in bytes32
            // ASCII: 64 6f 74 2d 70 72 6f 64 75 63 74
            mstore(buf, 0x000000000000000000000000000000000000000000646f742d70726f64756374)
            mstore(add(buf, 32), 12289)
            mstore(add(buf, 64), 8)
            mstore(add(buf, 96), 8)
            mstore(add(buf, 128), 0)

            let data := add(buf, 160)
            for { let wi := 0 } lt(wi, 64) { wi := add(wi, 1) } {
                let w := 0
                for { let j := 0 } lt(j, 8) { j := add(j, 1) } {
                    let v := mod(add(mul(add(mul(wi, 8), j), 37), 5), 12289)
                    w := or(w, shl(sub(224, mul(j, 32)), v))
                }
                mstore(add(data, shl(5, wi)), w)
            }

            let outPtr := add(buf, inputLen)
            let g0 := gas()
            if iszero(staticcall(gas(), 0x20, buf, inputLen, outPtr, packedLen)) { revert(0,0) }
            gasUsed := sub(g0, gas())
        }
    }

    // PERMUTE = 0x50 = 'P'
    function benchPermute256() external view returns (uint256 gasUsed) {
        assembly {
            let N := 256
            let packedLen := 2048
            let inputLen := 2208
            let buf := mload(0x40)
            mstore(0x40, add(buf, add(inputLen, packedLen)))

            mstore(buf, 0x50)
            mstore(add(buf, 32), 0)
            mstore(add(buf, 64), 8)
            mstore(add(buf, 96), 8)
            mstore(add(buf, 128), 0)

            let data := add(buf, 160)
            for { let wi := 0 } lt(wi, 32) { wi := add(wi, 1) } {
                let w := 0
                for { let j := 0 } lt(j, 8) { j := add(j, 1) } {
                    w := or(w, shl(sub(224, mul(j, 32)), sub(255, add(mul(wi, 8), j))))
                }
                mstore(add(data, shl(5, wi)), w)
            }
            for { let wi := 0 } lt(wi, 32) { wi := add(wi, 1) } {
                let w := 0
                for { let j := 0 } lt(j, 8) { j := add(j, 1) } {
                    w := or(w, shl(sub(224, mul(j, 32)), mul(add(mul(wi, 8), j), 7)))
                }
                mstore(add(data, shl(5, add(wi, 32))), w)
            }

            let outPtr := add(buf, inputLen)
            let g0 := gas()
            if iszero(staticcall(gas(), 0x20, buf, inputLen, outPtr, packedLen)) { revert(0,0) }
            gasUsed := sub(g0, gas())
        }
    }

    // WHERE = 0x57 = 'W'
    function benchWhere256() external view returns (uint256 gasUsed) {
        assembly {
            let packedLen := 2048
            let inputLen := 2208
            let buf := mload(0x40)
            mstore(0x40, add(buf, add(inputLen, packedLen)))

            mstore(buf, 0x57)
            mstore(add(buf, 32), 0x5555555555555555555555555555555555555555555555555555555555555555)
            mstore(add(buf, 64), 8)
            mstore(add(buf, 96), 8)
            mstore(add(buf, 128), 0)

            let data := add(buf, 160)
            for { let wi := 0 } lt(wi, 64) { wi := add(wi, 1) } {
                mstore(add(data, shl(5, wi)), mul(wi, 0x0000000100000001000000010000000100000001000000010000000100000001))
            }

            let outPtr := add(buf, inputLen)
            let g0 := gas()
            if iszero(staticcall(gas(), 0x20, buf, inputLen, outPtr, packedLen)) { revert(0,0) }
            gasUsed := sub(g0, gas())
        }
    }

    function benchWhere512() external view returns (uint256 gasUsed) {
        assembly {
            let packedLen := 4096
            let inputLen := 4256
            let buf := mload(0x40)
            mstore(0x40, add(buf, add(inputLen, packedLen)))

            mstore(buf, 0x57)
            mstore(add(buf, 32), 0x5555555555555555555555555555555555555555555555555555555555555555)
            mstore(add(buf, 64), 9)
            mstore(add(buf, 96), 9)
            mstore(add(buf, 128), 0)

            let data := add(buf, 160)
            for { let wi := 0 } lt(wi, 128) { wi := add(wi, 1) } {
                mstore(add(data, shl(5, wi)), mul(wi, 0x0000000100000001000000010000000100000001000000010000000100000001))
            }

            let outPtr := add(buf, inputLen)
            let g0 := gas()
            if iszero(staticcall(gas(), 0x20, buf, inputLen, outPtr, packedLen)) { revert(0,0) }
            gasUsed := sub(g0, gas())
        }
    }

    // REPEAT = 0x52 = 'R'
    function benchRepeat512K2() external view returns (uint256 gasUsed) {
        assembly {
            let packedLen := 4096
            let inputLen := 4256
            let buf := mload(0x40)
            mstore(0x40, add(buf, add(inputLen, packedLen)))

            mstore(buf, 0x52)
            mstore(add(buf, 32), 2)
            mstore(add(buf, 64), 9)
            mstore(add(buf, 96), 9)
            mstore(add(buf, 128), 0)

            mstore(add(buf, 160), 0x000005c700003001000000000000000000000000000000000000000000000000)

            let outPtr := add(buf, inputLen)
            let g0 := gas()
            if iszero(staticcall(gas(), 0x20, buf, inputLen, outPtr, packedLen)) { revert(0,0) }
            gasUsed := sub(g0, gas())
        }
    }

    function benchRepeat512K64() external view returns (uint256 gasUsed) {
        assembly {
            let packedLen := 4096
            let inputLen := 4256
            let buf := mload(0x40)
            mstore(0x40, add(buf, add(inputLen, packedLen)))

            mstore(buf, 0x52)
            mstore(add(buf, 32), 64)
            mstore(add(buf, 64), 9)
            mstore(add(buf, 96), 9)
            mstore(add(buf, 128), 0)

            let data := add(buf, 160)
            for { let wi := 0 } lt(wi, 8) { wi := add(wi, 1) } {
                mstore(add(data, shl(5, wi)), mul(add(wi, 1), 0x0000000100000001000000010000000100000001000000010000000100000001))
            }

            let outPtr := add(buf, inputLen)
            let g0 := gas()
            if iszero(staticcall(gas(), 0x20, buf, inputLen, outPtr, packedLen)) { revert(0,0) }
            gasUsed := sub(g0, gas())
        }
    }
}
