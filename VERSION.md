# VERSION.md — changelog

## [0.2.1] — 2026-11-28 — `make calibrate` avec l'opcode VECOP installé

### Corrigé
- `calibrate.sh` : la passe pur Go retirait `vecop_avx2.c/.h` de core/vm alors
  que `instructions_vecop.go` (opcode, cgo sans tag) les inclut, d'où « fatal
  error: vecop_avx2.h: No such file or directory ». Les fichiers C ne sont plus
  retirés que si aucun autre fichier Go de core/vm n'utilise cgo ; sinon ils
  restent et le precompile tourne sur son noyau Go (`contracts_vecop_run.go`,
  choisi par les tags sans `vecop_avx2`).
- `VecopLookupGas` : un N quelconque (chemin opcode, que le precompile refuse)
  est facturé comme la puissance de deux supérieure jusqu'à 1024, puis le
  multiple de 1024 supérieur. Avant, `TrailingZeros` facturait N = 600 comme
  N = 8. Test ajouté dans `contracts_vecop_spec_test.go`, miroir Python aligné.

### Noté
- Ancre mesurée sur le ThinkPad : ecrecover 22 079 ns, 1 gas = 7,36 ns, contre
  64 318 ns (21,44 ns) dans l'en-tête de l'ancienne table, qui venait
  vraisemblablement d'un build sans libsecp256k1. La table régénérée sera donc
  environ trois fois au-dessus de la table provisoire à temps de `Run` égal.

## [0.2.0] — 2026-11-27 — corrections du precompile VECOP et des vérifieurs Falcon

### Corrigé

**Consensus (noyau C/AVX2 contre noyau Go)**
- `vecop_simple` ne traitait ni PERMUTE ni DOT : les deux tombaient dans
  `kernel_barrett` et rendaient un MUL sur les nœuds AVX2, la bonne valeur sur
  les nœuds pur Go. Les deux opérations sont implémentées en C.
- Réduction modulaire exacte pour toute lane de 32 bits et tout module :
  quotient de Barrett calculé sur les 64 bits hauts exacts de x·mu, lanes
  réduites avant opération, `m = 1` traité à part (mu = 0 donnait x − 2).
  L'ancien Barrett divergeait du `%` de Go sur les entrées non réduites
  (MUL à grand module, SUB avec B > A + m).
- SUB défini comme différence entière réduite, `(A − B) mod m`, dans les deux
  noyaux. L'ancien Go calculait `(A + m − B) mod 2^64 mod m`.
- `inBit > log2 N` : Go mettait tout dans A (B = 0), C coupait en deux moitiés.
  Désormais rejeté.

**Sécurité mémoire**
- `fast_gather` lisait hors de l'entrée dès que N n'était pas multiple de
  2^(inBit+1), et écrivait hors du tampon A pour N > 512 (ASan : WRITE de
  1 024 octets, N = 600, inBit = 8). N doit être une puissance de deux et
  inBit ≤ log2 N ; `vecop_simple` revérifie et rend un code < 0.
- `aligned_alloc` vérifié. Points d'entrée C historiques
  (`vecop_precompile_avx2`, `vecop_where`, `fast_scatter`, `kernel_barrett`)
  et leurs enveloppes Go inutilisées retirés : un seul point d'entrée.

**Décodage**
- inBit lu sur 256 bits sans troncature (2^32 valait 0), préfixe de l'op flag
  et du paramètre contrôlés, `N ≤ 2^16`.

**Gas**
- Table recalibrée sur le `Run` complet (contrôles, décodage BE, gather, noyau,
  encodage) au pire cas, sur le plus lent des deux builds, au lieu du noyau AVX2
  seul. Table `[9][11]` indexée par log2 N (N = 1 … 1024), lookup déplacé dans
  `contracts_vecop.go`, extrapolation linéaire au-delà de 1024.
- Valeurs provisoires mesurées sur Xeon 2,1 GHz, ramenées à l'ancre i7-1370P par
  les noyaux REPEAT/RESHAPE inchangés ; `make calibrate` les régénère.

**Vérifieurs Solidity (`ZKNOX_falcon_NVMpy`, `ZKNOX_ethfalcon_NVMpy`)**
- Coefficients de s2 et de la clé ≥ q refusés (retour `false`) dans `verify`,
  `verifyCore`, `verifyPacked`, `verifyCorePacked` : c → c + q pour c ≤ 6144
  donnait une seconde signature valide.
- Points d'entrée packés : la clé est copiée après la NTT directe, qui
  utilisait son emplacement (B + 4192) comme brouillon. `verifyPacked`,
  `verifyCorePacked` et `halfMulPacked` rendaient faux sur les KAT ; les chiffres
  de gas publiés pour eux mesuraient ce chemin faux.
- « FIPS 205 » remplacé par « Falcon round-3 » (Falcon = FN-DSA, FIPS 206).

**Scripts**
- `rebuild_and_test.sh`, `test_reshapentt.sh` installent le noyau sous le nom
  que l'enveloppe cgo inclut (`vecop_avx2.c/.h`).
- `calibrate.sh`, `gen_default_gas.sh`, `gasview.sh` au format `[9][11]`.
- Copie du noyau dans `opcode/` (fichiers identiques), pour que l'opcode, mis
  de côté, ne garde pas le débordement.

### Ajouté
- `precompile/tests/contracts_vecop_spec_test.go` (validation, exactitude sur
  big.Int, PERMUTE/DOT par `Run`, forme de la table),
  `contracts_vecop_diff_test.go` (tag `vecop_avx2` : 20 000 cas C contre Go),
  `contracts_vecop_run_bench_test.go` (`BenchmarkVecopRun`, base de la
  calibration).
- `tools/gasbench/` : harnais py-evm avec les deux precompiles, sonde gasleft,
  `check_fixes.py` (non-régression des vérifieurs), fuzz différentiel Python/C,
  contrôle ASan.

### Mesuré (py-evm, règles Prague, table provisoire)

| | avant | après |
|---|---:|---:|
| `ZKNOX_falcon_NVMpy.verify`, KAT NIST 0 | 335 661 | **387 047** |
| dont table VECOP (87 appels) | 7 966 | 52 380 |
| NTT directe isolée (`gasNttFwdPacked`) | 17 888 | 39 823 |
| `ZKNOX_ethfalcon_NVMpy.verify`, moyenne 5 KAT | — | 383 308 |
| `ZKNOX_dilithium_NVMpy`, KAT ML-DSA-44 (runner) | 2 091 448 | 2 190 717 |
| `verifyPacked`, KAT NIST 0 | faux (rend 0) | 377 887 |

Tests : `go test` (pur Go et `-tags vecop_avx2`) verts, fuzz ASan/UBSan du noyau
C sur 4 000 formes valides et invalides jusqu'à N = 2^16 propre, `check_fixes.py`
vert (KAT Falcon NIST, 5 KAT ETHFALCON, KAT Dilithium, rejets des encodages non
canoniques, `halfMulPacked == halfMul`).
