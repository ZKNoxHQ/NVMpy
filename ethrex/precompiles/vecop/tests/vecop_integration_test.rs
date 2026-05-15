//! Integration test for the VECOP precompile.
//!
//! This goes through the public `execute_precompile` dispatcher (not the
//! `vecop()` function directly), so it exercises the registration in
//! `PRECOMPILES`, the address routing, and the fork-gating logic.
//!
//! Run with:
//!     cargo test -p ethrex-levm --test vecop_integration_test

use bytes::Bytes;
use ethrex_common::{H160, types::Fork};
use ethrex_levm::precompiles::{execute_precompile, is_precompile};
use ethrex_levm::vm::VMType;

const VECOP_ADDRESS: H160 = H160([
    0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
    0x00, 0x00, 0x00, 0x20,
]);

/// Build VECOP calldata: 96-byte header + 8*N bytes of lanes.
fn build_calldata(op: u8, modulus: u32, in_bit: u32, lanes: &[u32]) -> Bytes {
    let mut buf = Vec::with_capacity(96 + lanes.len() * 4);

    // header[0..32]: op flag in last byte
    buf.extend_from_slice(&[0u8; 31]);
    buf.push(op);
    // header[32..64]: modulus (32-byte big-endian uint, value fits in u32)
    buf.extend_from_slice(&[0u8; 28]);
    buf.extend_from_slice(&modulus.to_be_bytes());
    // header[64..96]: in_bit (same encoding)
    buf.extend_from_slice(&[0u8; 28]);
    buf.extend_from_slice(&in_bit.to_be_bytes());
    // lanes
    for v in lanes {
        buf.extend_from_slice(&v.to_be_bytes());
    }
    buf.into()
}

fn decode_output(out: &Bytes) -> Vec<u32> {
    out.chunks_exact(4)
        .map(|c| u32::from_be_bytes([c[0], c[1], c[2], c[3]]))
        .collect()
}

#[test]
fn vecop_is_registered_at_0x20_from_osaka() {
    assert!(is_precompile(&VECOP_ADDRESS, Fork::Osaka, VMType::L1));
}

#[test]
fn vecop_not_active_pre_osaka() {
    // It should be off on Prague (one fork before Osaka in ethrex's Fork enum).
    assert!(!is_precompile(&VECOP_ADDRESS, Fork::Prague, VMType::L1));
}

#[test]
fn vecop_add_through_dispatcher() {
    // A=[1,2,3,4], B=[10,20,30,40], inBit=2 → C=[11,22,33,44]
    let calldata = build_calldata(b'+', 0, 2, &[1, 2, 3, 4, 10, 20, 30, 40]);
    let mut gas = 1_000_000u64;
    let out = execute_precompile(VECOP_ADDRESS, &calldata, &mut gas, Fork::Osaka, None)
        .expect("vecop add should succeed");
    assert_eq!(decode_output(&out), vec![11, 22, 33, 44]);
    // Gas was charged.
    assert!(gas < 1_000_000);
}

#[test]
fn vecop_mul_mod_falcon_q() {
    // Falcon prime q = 12289. Pairwise multiplication.
    let calldata = build_calldata(b'*', 12289, 2, &[5, 10, 100, 1000, 7, 11, 13, 17]);
    let mut gas = 1_000_000u64;
    let out = execute_precompile(VECOP_ADDRESS, &calldata, &mut gas, Fork::Osaka, None)
        .expect("vecop mul should succeed");
    let result = decode_output(&out);
    assert_eq!(result[0], (5 * 7) % 12289);
    assert_eq!(result[1], (10 * 11) % 12289);
    assert_eq!(result[2], (100 * 13) % 12289);
    assert_eq!(result[3], (1000 * 17) % 12289);
}

#[test]
fn vecop_malformed_charges_floor_gas() {
    // Truncated input — should error but still charge the 50 gas floor.
    let calldata = Bytes::from(vec![0u8; 50]);
    let mut gas = 1_000_000u64;
    let _ = execute_precompile(VECOP_ADDRESS, &calldata, &mut gas, Fork::Osaka, None);
    assert_eq!(gas, 1_000_000 - 50, "malformed input must charge 50 gas floor");
}
