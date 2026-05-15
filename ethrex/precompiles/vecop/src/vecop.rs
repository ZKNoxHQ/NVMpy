//! VECOP precompile (NVMpy) — pure-Rust implementation.
//!
//! Address: 0x20
//! Active since: Osaka (configurable via genesis)
//!
//! This is the Rust port of `contracts_vecop.go` from the NVMpy geth fork.
//! Identical input contract, identical 9-operation semantics. Kernel is the
//! direct equivalent of `vecOpKernelGo` (the geth pure-Go fallback path),
//! not the AVX2 kernel — that lands in step 2 behind a feature flag.
//!
//! Input layout:
//!   - Header: 96 bytes = [opFlag(32) | modulus/parameter(32) | inIndexBit(32)]
//!   - Data:   8*N bytes = 2*N big-endian uint32 lanes
//!   - Output: 4*N bytes = N big-endian uint32 lanes
//!   - N derivation: N = (input_length - 96) / 8
//!
//! Op flags (low byte of header[0..32]):
//!   '+' ADD  '-' SUB  '*' MUL  '.' DOT
//!   'P' PERMUTE  'W' WHERE  'R' REPEAT  'H' RESHAPE  'T' STACK

use bytes::Bytes;
use ethrex_common::types::Fork;

use crate::errors::{PrecompileError, VMError};
use crate::precompiles::increase_precompile_consumed_gas;
use crate::vecop_gas::vecop_lookup_gas;

// ---------- Op codes (kept identical to contracts_vecop.go) ----------

const OP_ADD: u8 = 0;
const OP_SUB: u8 = 1;
const OP_MUL: u8 = 2;
const OP_DOT: u8 = 3;
const OP_PERMUTE: u8 = 4;
const OP_WHERE: u8 = 5;
const OP_REPEAT: u8 = 6;
const OP_RESHAPE: u8 = 7;
const OP_STACK: u8 = 8;

const HEADER_LEN: usize = 96;
const MIN_LANES: usize = 2;        // need >=2 lanes (N >= 1) to be a valid payload
const MIN_N_GAS: usize = 4;        // gas table starts at N=4

/// Decode the op byte (header[31]) into an internal opcode.
#[inline]
fn decode_op(b: u8) -> Result<u8, PrecompileError> {
    match b {
        b'+' => Ok(OP_ADD),
        b'-' => Ok(OP_SUB),
        b'*' => Ok(OP_MUL),
        b'.' => Ok(OP_DOT),
        b'P' => Ok(OP_PERMUTE),
        b'W' => Ok(OP_WHERE),
        b'R' => Ok(OP_REPEAT),
        b'H' => Ok(OP_RESHAPE),
        b'T' => Ok(OP_STACK),
        _ => Err(PrecompileError::ParsingInputError),
    }
}

/// Parsed VECOP input.
struct Parsed<'a> {
    op: u8,
    modulus: u32,
    in_bit: u32,
    lanes: Vec<u32>,    // 2*N big-endian uint32, already decoded
    n: usize,
    mask: Option<&'a [u8]>,  // 32-byte mask for WHERE, else None
}

/// Parse the 96-byte header + 8*N data section.
///
/// Returns `Err(ParsingInputError)` on any malformed input (matches the
/// geth behavior of returning an error from `vecOpParseInput`, which the
/// EVM caller translates to a precompile revert).
#[expect(clippy::indexing_slicing, reason = "bounds checked at function entry")]
fn parse_input(calldata: &Bytes) -> Result<Parsed<'_>, PrecompileError> {
    let bytes = calldata.as_ref();
    if bytes.len() < HEADER_LEN {
        return Err(PrecompileError::ParsingInputError);
    }

    let op = decode_op(bytes[31])?;

    // inIndexBit comes from header[64..96] (32 bytes big-endian, but we only
    // accept values fitting in u32 — anything larger is malformed).
    let in_bit = {
        let slice = &bytes[64..96];
        // Reject any non-zero byte in the high 28 bytes (i.e. value > u32::MAX).
        for &b in &slice[..28] {
            if b != 0 {
                return Err(PrecompileError::ParsingInputError);
            }
        }
        u32::from_be_bytes([slice[28], slice[29], slice[30], slice[31]])
    };

    // WHERE uses header[32..64] as a 32-byte mask, all other ops use it as
    // a uint32 modulus (with the same overflow check as inBit).
    let (modulus, mask) = if op == OP_WHERE {
        (0u32, Some(&bytes[32..64]))
    } else {
        let slice = &bytes[32..64];
        for &b in &slice[..28] {
            if b != 0 {
                return Err(PrecompileError::ParsingInputError);
            }
        }
        let m = u32::from_be_bytes([slice[28], slice[29], slice[30], slice[31]]);
        if op == OP_PERMUTE && m != 0 {
            return Err(PrecompileError::ParsingInputError);
        }
        (m, None)
    };

    let lane_data = &bytes[HEADER_LEN..];
    if !lane_data.len().is_multiple_of(4) {
        return Err(PrecompileError::ParsingInputError);
    }
    let total = lane_data.len() / 4;
    if total < MIN_LANES || !total.is_multiple_of(2) {
        return Err(PrecompileError::ParsingInputError);
    }
    let n = total / 2;

    let mut lanes = Vec::with_capacity(total);
    for i in 0..total {
        let off = i * 4;
        lanes.push(u32::from_be_bytes([
            lane_data[off],
            lane_data[off + 1],
            lane_data[off + 2],
            lane_data[off + 3],
        ]));
    }

    Ok(Parsed { op, modulus, in_bit, lanes, n, mask })
}

/// Re-encode an N-element output as big-endian bytes (4*N).
fn encode_be(out: &[u32]) -> Bytes {
    let mut buf = Vec::with_capacity(out.len() * 4);
    for v in out {
        buf.extend_from_slice(&v.to_be_bytes());
    }
    buf.into()
}

// ---------- Pure-Rust kernel (port of vecOpKernelGo) ----------

/// Split the 2N input into A[N] and B[N] using bit `in_bit` of the index.
#[inline]
fn gather(input: &[u32], n: usize, in_bit: u32) -> (Vec<u32>, Vec<u32>) {
    let total = 2 * n;
    let mut a = Vec::with_capacity(n);
    let mut b = Vec::with_capacity(n);
    for (i, v) in input.iter().take(total).enumerate() {
        if (i >> in_bit) & 1 == 0 {
            if a.len() < n { a.push(*v); }
        } else if b.len() < n {
            b.push(*v);
        }
    }
    (a, b)
}

#[expect(clippy::indexing_slicing, reason = "indices bounded by N")]
fn kernel_general(input: &[u32], n: usize, in_bit: u32, op: u8, modulus: u32) -> Vec<u32> {
    let (a, b) = gather(input, n, in_bit);
    let has_mod = modulus != 0;
    let m = modulus as u64;
    let mut c = vec![0u32; n];

    match op {
        OP_REPEAT => {
            let mut k = modulus as usize;
            if !(1..=n).contains(&k) { k = n; }
            for j in 0..n {
                c[j] = a[(j * k) / n];
            }
        }
        OP_RESHAPE => {
            let mut k = modulus as usize;
            if !(2..=n).contains(&k) || !n.is_multiple_of(k) { k = n; }
            let cols = n / k;
            for j in 0..n {
                c[j] = a[(j % k) * cols + (j / k)];
            }
        }
        OP_STACK => {
            let mut k = (modulus & 0xFFFF) as usize;
            let mut block = (modulus >> 16) as usize;
            if k < 2 || block < 1 || !n.is_multiple_of(k * block) {
                k = 2;
                block = 1;
            }
            let part_sz = n / k;
            for j in 0..n {
                let bb = j % block;
                let k_idx = (j / block) % k;
                let g_idx = j / (k * block);
                c[j] = a[k_idx * part_sz + g_idx * block + bb];
            }
        }
        OP_PERMUTE => {
            for j in 0..n {
                let idx = a[j] as usize;
                if idx < n { c[j] = b[idx]; }
            }
        }
        OP_DOT => {
            let mut acc: u64 = 0;
            for j in 0..n {
                acc = acc.wrapping_add((a[j] as u64).wrapping_mul(b[j] as u64));
                if has_mod { acc %= m; }
            }
            c[0] = if has_mod { (acc % m) as u32 } else { acc as u32 };
        }
        _ => {
            // ADD / SUB / MUL — per-lane
            for j in 0..n {
                let r = match op {
                    OP_ADD => {
                        let mut x = (a[j] as u64).wrapping_add(b[j] as u64);
                        if has_mod { x %= m; }
                        x
                    }
                    OP_SUB => {
                        if has_mod {
                            let mut x = (a[j] as u64).wrapping_add(m).wrapping_sub(b[j] as u64);
                            x %= m;
                            x
                        } else {
                            (a[j].wrapping_sub(b[j])) as u64
                        }
                    }
                    OP_MUL => {
                        let mut x = (a[j] as u64).wrapping_mul(b[j] as u64);
                        if has_mod { x %= m; }
                        x
                    }
                    _ => unreachable!("decode_op restricts op to known values"),
                };
                c[j] = r as u32;
            }
        }
    }
    c
}

#[expect(clippy::indexing_slicing, reason = "mask is exactly 32 bytes; j bounded by N")]
fn kernel_where(input: &[u32], n: usize, in_bit: u32, mask: &[u8]) -> Vec<u32> {
    let (a, b) = gather(input, n, in_bit);
    let mut c = vec![0u32; n];
    for j in 0..n {
        let byte_idx = (j % 256) / 8;
        let bit_idx = 7 - (j % 8);
        let bit = (mask[byte_idx] >> bit_idx) & 1;
        c[j] = if bit == 1 { b[j] } else { a[j] };
    }
    c
}

// ---------- Public entry point ----------

/// VECOP precompile entry point (signature matches the rest of `precompiles.rs`).
///
/// Workflow:
///   1. Parse the input (96-byte header + 2N lanes).
///   2. Look up gas cost from the calibrated table (table covers ADD..STACK,
///      N in [4, 1024], with linear extrapolation above 1024). If parse
///      fails, charge the fallback `50` cost as a malformed-input penalty.
///   3. Consume gas, run the appropriate kernel, big-endian-encode the output.
pub fn vecop(
    calldata: &Bytes,
    gas_remaining: &mut u64,
    _fork: Fork,
) -> Result<Bytes, VMError> {
    // Compute gas BEFORE full validation so a malformed input still gets
    // charged the floor (mirrors geth's RequiredGas behaviour of returning 50
    // when input doesn't pass the basic shape check).
    let parsed = match parse_input(calldata) {
        Ok(p) => p,
        Err(e) => {
            increase_precompile_consumed_gas(50, gas_remaining)?;
            return Err(e.into());
        }
    };

    let gas_cost = if parsed.n < MIN_N_GAS {
        50
    } else {
        vecop_lookup_gas(parsed.op, parsed.n)
    };
    increase_precompile_consumed_gas(gas_cost, gas_remaining)?;

    let out = if parsed.op == OP_WHERE {
        // SAFETY: parser guarantees mask is Some when op == WHERE.
        let m = parsed.mask.ok_or(PrecompileError::ParsingInputError)?;
        kernel_where(&parsed.lanes, parsed.n, parsed.in_bit, m)
    } else {
        kernel_general(&parsed.lanes, parsed.n, parsed.in_bit, parsed.op, parsed.modulus)
    };

    Ok(encode_be(&out))
}

// ---------- Unit tests ----------

#[cfg(test)]
mod tests {
    use super::*;

    /// Build the canonical 96-byte header.
    fn header(op_byte: u8, modulus_or_mask: &[u8; 32], in_bit: u32) -> Vec<u8> {
        let mut h = vec![0u8; 96];
        h[31] = op_byte;
        h[32..64].copy_from_slice(modulus_or_mask);
        h[92..96].copy_from_slice(&in_bit.to_be_bytes());
        h
    }

    fn lanes_be(lanes: &[u32]) -> Vec<u8> {
        let mut out = Vec::with_capacity(lanes.len() * 4);
        for v in lanes { out.extend_from_slice(&v.to_be_bytes()); }
        out
    }

    fn modulus_be(m: u32) -> [u8; 32] {
        let mut buf = [0u8; 32];
        buf[28..32].copy_from_slice(&m.to_be_bytes());
        buf
    }

    fn run(op: u8, mod_or_mask: &[u8; 32], in_bit: u32, lanes: &[u32]) -> Vec<u32> {
        let mut buf = header(op, mod_or_mask, in_bit);
        buf.extend_from_slice(&lanes_be(lanes));
        let calldata = Bytes::from(buf);
        let mut gas = 1_000_000u64;
        let out = vecop(&calldata, &mut gas, Fork::Osaka).expect("vecop ok");
        // decode output
        let mut decoded = Vec::with_capacity(out.len() / 4);
        for chunk in out.chunks_exact(4) {
            decoded.push(u32::from_be_bytes([chunk[0], chunk[1], chunk[2], chunk[3]]));
        }
        decoded
    }

    #[test]
    fn add_no_mod_n4() {
        // in = [A0,A1,A2,A3, B0,B1,B2,B3] with inBit=2 (high bit of i selects A vs B)
        // A=[1,2,3,4], B=[10,20,30,40], expected C = [11,22,33,44]
        let out = run(b'+', &modulus_be(0), 2, &[1, 2, 3, 4, 10, 20, 30, 40]);
        assert_eq!(out, vec![11, 22, 33, 44]);
    }

    #[test]
    fn mul_mod_q12289_n4() {
        // Falcon modulus q=12289, simple multiplicand check
        let out = run(b'*', &modulus_be(12289), 2, &[5, 10, 100, 1000, 7, 11, 13, 17]);
        assert_eq!(out[0], (5 * 7) % 12289);
        assert_eq!(out[1], (10 * 11) % 12289);
        assert_eq!(out[2], (100 * 13) % 12289);
        assert_eq!(out[3], (1000 * 17) % 12289);
    }

    #[test]
    fn sub_mod_wraps() {
        // 1 - 5 mod 7 should give 3
        let out = run(b'-', &modulus_be(7), 2, &[1, 0, 0, 0, 5, 0, 0, 0]);
        assert_eq!(out[0], 3);
    }

    #[test]
    fn dot_mod() {
        // <[1,2,3,4], [5,6,7,8]> mod 100 = (5+12+21+32)=70
        let out = run(b'.', &modulus_be(100), 2, &[1, 2, 3, 4, 5, 6, 7, 8]);
        assert_eq!(out[0], 70);
    }

    #[test]
    fn malformed_input_too_short() {
        let calldata = Bytes::from(vec![0u8; 50]);
        let mut gas = 1_000_000u64;
        let err = vecop(&calldata, &mut gas, Fork::Osaka).unwrap_err();
        // The 50 gas floor should have been charged.
        assert_eq!(gas, 1_000_000 - 50);
        // The error type is whatever ParsingInputError converts to.
        let _ = err;
    }

    #[test]
    fn unknown_op_rejected() {
        // 'Z' is not a valid op flag
        let mut buf = header(b'Z', &modulus_be(0), 0);
        buf.extend_from_slice(&lanes_be(&[1, 2]));
        let calldata = Bytes::from(buf);
        let mut gas = 1_000_000u64;
        assert!(vecop(&calldata, &mut gas, Fork::Osaka).is_err());
    }
}
