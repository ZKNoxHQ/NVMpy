//! VECOP gas cost table — Rust port of `vecop_gas_table.go`.
//!
//! AUTO-GENERATED upstream by `make calibrate` on the geth fork; this file is
//! a verbatim transcription. To recalibrate for ethrex, see
//! `docs/BENCHMARKING.md` for a Rust harness that replicates the
//! `calibrate_gas.py` workflow against the LEVM kernel.
//!
//! Reference (geth, AVX2 kernel on Intel i7-1370P):
//!   ecrecover = 64318 ns = 3000 gas  →  1 gas ≈ 21.44 ns
//!
//! Table rows: op (0=ADD..8=STACK)
//! Table cols: log2(N) - 2  →  index 0=N4, 1=N8, ..., 8=N1024
//!
//! Above N=1024 we linearly extrapolate from the N=1024 column.

const VECOP_GAS_PER_OP: [[u64; 10]; 9] = [
    [9, 8, 11, 12, 16, 35, 56, 95, 195, 0],  // ADD
    [9, 9, 10, 14, 18, 28, 48, 90, 189, 0],  // SUB
    [8, 9, 10, 14, 21, 37, 52, 106, 185, 0], // MUL
    [9, 9, 11, 12, 19, 27, 52, 88, 210, 0],  // DOT
    [9, 9, 10, 11, 15, 25, 33, 52, 115, 0],  // PERMUTE
    [6, 8, 14, 29, 47, 87, 170, 287, 580, 0], // WHERE
    [7, 9, 14, 27, 37, 60, 105, 198, 388, 0], // REPEAT
    [8, 9, 11, 17, 30, 60, 102, 194, 388, 0], // RESHAPE
    [7, 8, 9, 10, 14, 19, 32, 57, 120, 0],   // STACK
];

/// Look up the calibrated gas cost for `op` at vector length `n`.
///
/// Mirrors `VecopLookupGas` in the geth fork. Returns a sensible fallback
/// (50 + N) for unknown ops; the caller is expected to have validated `op`
/// via `decode_op` before reaching the actual kernel, but this guards the
/// `RequiredGas`-style path that can be called on malformed inputs.
pub fn vecop_lookup_gas(op: u8, n: usize) -> u64 {
    if op > 8 {
        return 50 + n as u64;
    }
    if (4..=1024).contains(&n) {
        // idx = log2(n) - 2: n=4→0, n=8→1, ..., n=1024→8
        let mut idx = 0usize;
        let mut v = n;
        while v > 4 {
            v >>= 1;
            idx += 1;
        }
        if idx < 9 {
            return VECOP_GAS_PER_OP[op as usize][idx];
        }
    }
    // Linear extrapolation above 1024
    VECOP_GAS_PER_OP[op as usize][8].saturating_mul(n as u64) / 1024
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn known_costs_match_geth_table() {
        // Spot-check a few cells against the geth table
        assert_eq!(vecop_lookup_gas(0, 4), 9);     // ADD N=4
        assert_eq!(vecop_lookup_gas(2, 512), 106); // MUL N=512
        assert_eq!(vecop_lookup_gas(8, 1024), 120); // STACK N=1024
    }

    #[test]
    fn extrapolation_above_1024() {
        // ADD N=2048 → 195 * 2048 / 1024 = 390
        assert_eq!(vecop_lookup_gas(0, 2048), 390);
    }

    #[test]
    fn invalid_op_fallback() {
        assert_eq!(vecop_lookup_gas(99, 16), 50 + 16);
    }
}
