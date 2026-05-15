//! SHAKE-256 precompile (NVMpy) — Rust implementation.
//!
//! Address: 0x21
//! Active since: Osaka (same fork as VECOP — both go live together).
//!
//! This is the Rust port of `contracts_shake.go` from the NVMpy geth fork.
//! Uses the workspace `sha3` crate (already a dependency of ethrex-levm),
//! which provides an asm-optimized Keccak-f[1600] on x86_64 via the
//! `keccak` crate backend. No FFI needed — performance should be within
//! striking distance of the geth `golang.org/x/crypto/sha3` path.
//!
//! Input ABI:
//!   - Header: 64 bytes = [mode(32) | outLen(32)]  (both big-endian uint256)
//!   - Data:   raw bytes appended to header
//!   - Output: outLen bytes of SHAKE-256 XOF
//!
//! Constraints:
//!   - mode MUST be 256 (only SHAKE-256 supported; SHAKE-128 path reserved
//!     for the future). Anything else → ParsingInputError.
//!   - outLen MUST be in (0, 65536].
//!
//! Gas cost:
//!   `SHAKE_BASE_GAS + (input_words + output_words) * SHAKE_WORD_GAS`
//!   where input_words = ceil(data_len / 32), output_words = ceil(outLen / 32).
//!   Same formula as the geth fork; recalibration deferred to step 3.

use bytes::Bytes;
use ethrex_common::types::Fork;
use sha3::{Shake256, digest::{Update, ExtendableOutput, XofReader}};

use crate::errors::{PrecompileError, VMError};
use crate::precompiles::increase_precompile_consumed_gas;

const SHAKE_BASE_GAS: u64 = 60;
const SHAKE_WORD_GAS: u64 = 12;
const SHAKE_MAX_OUT: usize = 65536;
const HEADER_LEN: usize = 64;
const REQUIRED_MODE: u64 = 256;

/// Read the low 8 bytes of a 32-byte big-endian field; reject if the upper
/// 24 bytes are non-zero (the value wouldn't fit in u64).
#[inline]
fn parse_u64_be(field: &[u8]) -> Result<u64, PrecompileError> {
    debug_assert_eq!(field.len(), 32);
    // Reject overflow: any non-zero byte in the high 24 bytes is invalid.
    if field[..24].iter().any(|&b| b != 0) {
        return Err(PrecompileError::ParsingInputError);
    }
    let low8: [u8; 8] = field[24..32]
        .try_into()
        .map_err(|_| PrecompileError::ParsingInputError)?;
    Ok(u64::from_be_bytes(low8))
}

/// SHAKE-256 precompile entry point (signature matches other precompiles).
pub fn shake(
    calldata: &Bytes,
    gas_remaining: &mut u64,
    _fork: Fork,
) -> Result<Bytes, VMError> {
    // Floor gas for malformed input — mirrors VECOP's malformed-input behavior.
    if calldata.len() < HEADER_LEN {
        increase_precompile_consumed_gas(SHAKE_BASE_GAS, gas_remaining)?;
        return Err(PrecompileError::ParsingInputError.into());
    }

    let mode = parse_u64_be(&calldata[0..32])?;
    let out_len_u64 = parse_u64_be(&calldata[32..64])?;

    if mode != REQUIRED_MODE {
        increase_precompile_consumed_gas(SHAKE_BASE_GAS, gas_remaining)?;
        return Err(PrecompileError::ParsingInputError.into());
    }
    if out_len_u64 == 0 || out_len_u64 > SHAKE_MAX_OUT as u64 {
        increase_precompile_consumed_gas(SHAKE_BASE_GAS, gas_remaining)?;
        return Err(PrecompileError::ParsingInputError.into());
    }
    let out_len = out_len_u64 as usize;

    // Compute gas cost.
    let data_len_u64 = (calldata.len() - HEADER_LEN) as u64;
    let input_words = data_len_u64.div_ceil(32);
    let output_words = out_len_u64.div_ceil(32);
    let gas_cost = SHAKE_BASE_GAS
        .saturating_add(input_words.saturating_add(output_words).saturating_mul(SHAKE_WORD_GAS));
    increase_precompile_consumed_gas(gas_cost, gas_remaining)?;

    // Compute SHAKE-256 XOF.
    let data = &calldata[HEADER_LEN..];
    let mut hasher = Shake256::default();
    hasher.update(data);
    let mut output = vec![0u8; out_len];
    hasher.finalize_xof().read(&mut output);
    Ok(Bytes::from(output))
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Build calldata for a SHAKE-256 call.
    fn build(mode: u64, out_len: u64, data: &[u8]) -> Bytes {
        let mut buf = Vec::with_capacity(HEADER_LEN + data.len());
        // mode: 32-byte big-endian
        buf.extend_from_slice(&[0u8; 24]);
        buf.extend_from_slice(&mode.to_be_bytes());
        // outLen: 32-byte big-endian
        buf.extend_from_slice(&[0u8; 24]);
        buf.extend_from_slice(&out_len.to_be_bytes());
        buf.extend_from_slice(data);
        Bytes::from(buf)
    }

    fn hex(b: &Bytes) -> String {
        b.iter().map(|x| format!("{:02x}", x)).collect()
    }

    /// SHAKE-256("") first 32 bytes — NIST FIPS 202 reference vector.
    #[test]
    fn shake256_empty_32() {
        let cd = build(256, 32, &[]);
        let mut gas = 1_000_000;
        let out = shake(&cd, &mut gas, Fork::Osaka).expect("ok");
        assert_eq!(
            hex(&out),
            "46b9dd2b0ba88d13233b3feb743eeb243fcd52ea62b81b82b50c27646ed5762f"
        );
    }

    /// SHAKE-256("abc") first 32 bytes — NIST FIPS 202.
    #[test]
    fn shake256_abc_32() {
        let cd = build(256, 32, b"abc");
        let mut gas = 1_000_000;
        let out = shake(&cd, &mut gas, Fork::Osaka).expect("ok");
        assert_eq!(
            hex(&out),
            "483366601360a8771c6863080cc4114d8db44530f8f1e1ee4f94ea37e78b5739"
        );
    }

    /// SHAKE-256 of NIST 448-bit message.
    #[test]
    fn shake256_nist_448bit() {
        let msg = b"abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq";
        let cd = build(256, 32, msg);
        let mut gas = 1_000_000;
        let out = shake(&cd, &mut gas, Fork::Osaka).expect("ok");
        assert_eq!(
            hex(&out),
            "4d8c2dd2435a0128eefbb8c36f6f87133a7911e18d979ee1ae6be5d4fd2e3329"
        );
    }

    /// SHAKE-256 of NIST 896-bit message.
    #[test]
    fn shake256_nist_896bit() {
        let msg = b"abcdefghbcdefghicdefghijdefghijkefghijklfghijklmghijklmnhijklmnoijklmnopjklmnopqklmnopqrlmnopqrsmnopqrstnopqrstu";
        let cd = build(256, 32, msg);
        let mut gas = 1_000_000;
        let out = shake(&cd, &mut gas, Fork::Osaka).expect("ok");
        assert_eq!(
            hex(&out),
            "98be04516c04cc73593fef3ed0352ea9f6443942d6950e29a372a681c3deaf45"
        );
    }

    /// XOF prefix consistency: SHAKE-256(x, 32) must equal first 32 bytes of
    /// SHAKE-256(x, 1024). This is the property Falcon-NIST relies on.
    #[test]
    fn shake256_xof_prefix_consistency() {
        let data = b"test";
        let out32  = shake(&build(256, 32, data),   &mut 1_000_000, Fork::Osaka).expect("ok");
        let out1024 = shake(&build(256, 1024, data), &mut 1_000_000, Fork::Osaka).expect("ok");
        assert_eq!(out1024.len(), 1024);
        assert_eq!(&out32[..], &out1024[..32]);
    }

    /// Extended-output cross-check: 64-byte SHAKE-256("") starts with the
    /// empty-message digest and continues with the documented continuation.
    #[test]
    fn shake256_empty_64_extended() {
        let cd = build(256, 64, &[]);
        let mut gas = 1_000_000;
        let out = shake(&cd, &mut gas, Fork::Osaka).expect("ok");
        let h = hex(&out);
        assert_eq!(&h[..64],
            "46b9dd2b0ba88d13233b3feb743eeb243fcd52ea62b81b82b50c27646ed5762f");
        assert_eq!(&h[64..],
            "d75dc4ddd8c0f200cb05019d67b592f6fc821c49479ab48640292eacb3b7c4be");
    }

    /// Gas accounting: 64-byte input + 32-byte output → 60 + (2+1)*12 = 96.
    #[test]
    fn gas_accounting_64_in_32_out() {
        let cd = build(256, 32, &[0u8; 64]);
        let mut gas = 1_000_000u64;
        let _ = shake(&cd, &mut gas, Fork::Osaka).expect("ok");
        assert_eq!(1_000_000 - gas, 96);
    }

    /// Reject mode != 256.
    #[test]
    fn rejects_mode_128() {
        // SHAKE-128 isn't supported yet by this precompile (matches geth).
        let cd = build(128, 32, &[]);
        let mut gas = 1_000_000u64;
        assert!(shake(&cd, &mut gas, Fork::Osaka).is_err());
        assert_eq!(1_000_000 - gas, SHAKE_BASE_GAS);
    }

    /// Reject out_len = 0.
    #[test]
    fn rejects_zero_out_len() {
        let cd = build(256, 0, &[]);
        let mut gas = 1_000_000u64;
        assert!(shake(&cd, &mut gas, Fork::Osaka).is_err());
    }

    /// Reject out_len > MAX.
    #[test]
    fn rejects_oversized_out_len() {
        let cd = build(256, (SHAKE_MAX_OUT + 1) as u64, &[]);
        let mut gas = 1_000_000u64;
        assert!(shake(&cd, &mut gas, Fork::Osaka).is_err());
    }

    /// Reject malformed input (less than 64-byte header).
    #[test]
    fn rejects_short_input() {
        let cd = Bytes::from(vec![0u8; 32]);
        let mut gas = 1_000_000u64;
        assert!(shake(&cd, &mut gas, Fork::Osaka).is_err());
        assert_eq!(1_000_000 - gas, SHAKE_BASE_GAS);
    }
}
