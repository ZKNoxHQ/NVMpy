// SPDX-License-Identifier: MIT
// Copyright (C) 2026 - ZKNOX
pragma solidity ^0.8.25;

/// @title VecopMock — VECOP (precompile 0x20, NVMpy v0.2.0 semantics) in EVM code
/// @notice For forge tests only: etched at address 0x20 (vm.etch) so that the
///         NVMpy verifiers run under forge. Same validity rules and results as
///         precompile/contracts_vecop.go; any invalid input reverts (the
///         precompile call fails). Its gas is NOT the precompile's: gas figures
///         come from tools/gasbench (py-evm with the gas table).
///         Input: op flag word (byte 31 in "+-*.PWRHT", bytes 0..30 zero),
///         modulus/parameter word, inBit word, then 2N big-endian uint32 lanes;
///         output: N big-endian uint32 lanes.
contract VecopMock {
    fallback(bytes calldata) external returns (bytes memory) {
        assembly {
            let len := calldatasize()
            if lt(len, 96) { revert(0, 0) }
            let lb := sub(len, 96)
            if mod(lb, 8) { revert(0, 0) }
            let n := div(lb, 8)
            if or(iszero(n), or(gt(n, 65536), and(n, sub(n, 1)))) { revert(0, 0) }
            let logn := 0
            for { } lt(shl(logn, 1), n) { } { logn := add(logn, 1) }

            let w0 := calldataload(0)
            if shr(8, w0) { revert(0, 0) }
            let op := 9
            switch w0
            case 0x2b { op := 0 }
            case 0x2d { op := 1 }
            case 0x2a { op := 2 }
            case 0x2e { op := 3 }
            case 0x50 { op := 4 }
            case 0x57 { op := 5 }
            case 0x52 { op := 6 }
            case 0x48 { op := 7 }
            case 0x54 { op := 8 }
            if eq(op, 9) { revert(0, 0) }
            let m := calldataload(32)
            if iszero(eq(op, 5)) {
                if shr(32, m) { revert(0, 0) }
                if and(eq(op, 4), iszero(iszero(m))) { revert(0, 0) }
            }
            let ib := calldataload(64)
            if gt(ib, logn) { revert(0, 0) }

            // A at 0x00 + 32 j, B after it, C after B (memory, one word per lane)
            let pa := 0
            let pb := shl(5, n)
            let pcc := shl(6, n)
            let lo := sub(shl(ib, 1), 1)
            for { let j := 0 } lt(j, n) { j := add(j, 1) } {
                let pos := or(shl(add(ib, 1), shr(ib, j)), and(j, lo))
                mstore(add(pa, shl(5, j)), shr(224, calldataload(add(96, shl(2, pos)))))
                mstore(add(pb, shl(5, j)), shr(224, calldataload(add(96, shl(2, add(pos, shl(ib, 1)))))))
            }
            let mm := m
            if iszero(mm) { mm := 0x100000000 }
            switch op
            case 0 {
                for { let j := 0 } lt(j, n) { j := add(j, 1) } {
                    mstore(add(pcc, shl(5, j)), addmod(mload(add(pa, shl(5, j))), mload(add(pb, shl(5, j))), mm))
                }
            }
            case 1 {
                for { let j := 0 } lt(j, n) { j := add(j, 1) } {
                    let a := mod(mload(add(pa, shl(5, j))), mm)
                    let b := mod(mload(add(pb, shl(5, j))), mm)
                    mstore(add(pcc, shl(5, j)), mod(add(a, sub(mm, b)), mm))
                }
            }
            case 2 {
                for { let j := 0 } lt(j, n) { j := add(j, 1) } {
                    mstore(add(pcc, shl(5, j)), mulmod(mload(add(pa, shl(5, j))), mload(add(pb, shl(5, j))), mm))
                }
            }
            case 3 {
                let s := 0
                for { let j := 0 } lt(j, n) { j := add(j, 1) } {
                    s := add(s, mul(mload(add(pa, shl(5, j))), mload(add(pb, shl(5, j)))))
                    mstore(add(pcc, shl(5, j)), 0)
                }
                mstore(pcc, mod(s, mm))
            }
            case 4 {
                for { let j := 0 } lt(j, n) { j := add(j, 1) } {
                    let k := mload(add(pa, shl(5, j)))
                    let v := 0
                    if lt(k, n) { v := mload(add(pb, shl(5, k))) }
                    mstore(add(pcc, shl(5, j)), v)
                }
            }
            case 5 {
                for { let j := 0 } lt(j, n) { j := add(j, 1) } {
                    let r := and(j, 255)
                    let bit := and(shr(sub(255, r), m), 1)
                    let v := mload(add(pa, shl(5, j)))
                    if bit { v := mload(add(pb, shl(5, j))) }
                    mstore(add(pcc, shl(5, j)), v)
                }
            }
            case 6 {
                let k := m
                if or(iszero(k), gt(k, n)) { k := n }
                for { let j := 0 } lt(j, n) { j := add(j, 1) } {
                    mstore(add(pcc, shl(5, j)), mload(add(pa, shl(5, div(mul(j, k), n)))))
                }
            }
            case 7 {
                let k := m
                if or(or(lt(k, 2), gt(k, n)), mod(n, k)) { k := n }
                let cols := div(n, k)
                for { let j := 0 } lt(j, n) { j := add(j, 1) } {
                    mstore(add(pcc, shl(5, j)), mload(add(pa, shl(5, add(mul(mod(j, k), cols), div(j, k))))))
                }
            }
            default {
                let k := and(m, 0xffff)
                let blk := shr(16, m)
                if or(or(lt(k, 2), iszero(blk)), mod(n, mul(k, blk))) {
                    k := 2
                    blk := 1
                }
                let part := div(n, k)
                for { let j := 0 } lt(j, n) { j := add(j, 1) } {
                    let src := add(add(mul(mod(div(j, blk), k), part), mul(div(j, mul(k, blk)), blk)), mod(j, blk))
                    mstore(add(pcc, shl(5, j)), mload(add(pa, shl(5, src))))
                }
            }
            // pack C as big-endian uint32 lanes at the start of memory
            for { let j := 0 } lt(j, n) { j := add(j, 1) } {
                mstore(shl(2, j), shl(224, mload(add(pcc, shl(5, j)))))
            }
            return(0, shl(2, n))
        }
    }
}
