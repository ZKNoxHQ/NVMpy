# VERSION.md — changelog

## [0.4.5] — 2026-11-30 — gas : chaque build contre son propre ecrecover

### Modifié
- `scripts/calibrate.sh` (ADR-011) : le noyau C/AVX2 est mesuré contre
  ecrecover sur libsecp256k1 (build cgo), le noyau Go pur contre ecrecover sur le
  secp256k1 Go pur de geth (build `CGO_ENABLED=0`) ;
  gas = ceil(3000 · max(t_C / t_ecrecover_C, t_Go / t_ecrecover_Go)). Jusqu'ici
  le build le plus lent (Go) était converti avec l'ecrecover en C. Le script
  affiche le build qui fixe chaque entrée, écrit l'ancrage dans
  `vecop_gas_table.go` et réécrit la table de l'EIP entre les marqueurs
  `gas-table` ; les messages d'erreur passent sur stderr (visibles aussi depuis
  une substitution de commande).
- `eips/eip-nvmpy.md` : définition du gas par paire de builds, formule, marqueurs
  autour de la table ; les chiffres de NTT et de vérifieurs restent ceux de la
  table du 2026-11-28 en attendant la recalibration.

Vérifié avec un faux `go` : les deux ecrecover, les fichiers C absents pendant
le build sans cgo puis remis, la table conforme à la formule, le chemin sans
AVX2, une erreur visible quand un benchmark échoue.

## [0.4.4] — 2026-11-30 — chiffres de la table calibrée

Documentation seule. La table de gas calibrée sur le Run v0.3.0 (i7-1370P,
1 gas = 7,26 ns) est dans le dépôt depuis 124de0d.

### Modifié
- `eips/eip-nvmpy.md` : table de gas calibrée à la place de la table provisoire
  v0.2.0 ; NTT Falcon-512 directe et inverse 22 318 / 22 333 gas (44 651 aller
  et retour, 19,9× la NTT Yul pure ; 23 907 en opcode, hors spécification) ;
  section des vérifieurs complets (Falcon-512 −16,2 %, Falcon-1024 −20,5 %,
  ML-DSA-44 −42,7 %, ML-DSA-65 −48,1 %, ML-DSA-87 −53,5 %) et coût de SHAKE.
- `pqverifiers/README.md` : résultats, segments, parts de SHAKE et Keccak
  bitslicé (232 453 en precompile, 204 589 en opcode, borne basse 76 560) avec
  la table calibrée, tels que mesurés par `run.sh` sur le ThinkPad.

## [0.4.3] — 2026-11-28 — `make calibrate` réparé

### Corrigé
- `scripts/calibrate.sh` s'arrêtait sans message après les mesures AVX2
  (« 297 AVX2 samples » puis `make: *** [Makefile:209: calibrate] Error 1`) :
  depuis la v0.3.0 plus aucun fichier Go de core/vm n'importe "C" une fois
  `contracts_vecop_ckernel.go` mis de côté, le `grep -l` qui les cherche rendait
  1 et, avec `set -euo pipefail`, l'affectation arrêtait le script. Le cas sans
  correspondance est maintenant le cas normal (`|| true`).
- Les `go test` de l'étape 3 écrivent dans un journal ; en cas d'échec, la fin
  du journal et la commande en cause sont affichées. Un nombre nul
  d'échantillons de benchmark est une erreur explicite.
- `contracts_vecop_diff_test.go` est mis de côté pendant la mesure en Go pur
  puis remis en place (il était supprimé).

Vérifié avec un faux `go` : l'ancien script s'arrête au même endroit que sur le
ThinkPad, le nouveau va jusqu'à la table, les fichiers C sont absents pendant
la mesure en Go pur et remis ensuite, un test en échec est signalé.

## [0.4.2] — 2026-11-28 — pqverifiers : prérequis vérifiés

### Corrigé
- `setup.sh` s'arrêtait sur une trace Python (`No module named 'polyntt'`) à la
  génération des KAT ML-DSA : il vérifie polyntt et pycryptodome avant de
  cloner et donne la commande d'installation ; les fichiers KAT sont écrits
  dans un fichier temporaire puis renommés, un échec ne laisse plus de fichier
  partiel que la relance prendrait pour complet.
- `run.sh` vérifie py-evm et eth_abi avant la partie harnais.

## [0.4.1] — 2026-11-28 — ML-DSA : UseHint et w1Encode sur VECOP

Aucun changement du code Go ni de la spécification. Contient aussi les fichiers
des zips 0.4.0 et 0.3.4.

### Modifié
- `pqverifiers` ML-DSA (ADR-010) : UseHint et w1Encode passent sur VECOP dans
  `dilithiumCore2Vecop{,65,87}` (SUB modulo γ2, ADD, WHERE par polynôme pour
  les indices, ADD modulo M, PERMUTE dans une table, sommes de groupes) ;
  `useHintPacked` amont et la conversion vers le format packé ne sont plus
  appelés ; la table PERMUTE de cette conversion sort de `_VD_TABLES`.

### Ajouté
- `gen/vusehint.py` : modèle sur le miroir VECOP, tables, vérification contre
  FIPS 204 (UseHint, w1Encode, cas limites autour des multiples de γ2).
- `test/nvmpy_core2.t.sol` (overlay ETHDILITHIUM) : w1 identique à
  `dilithiumCore2Calldata*` sur z et c de KAT avec des masques d'indices
  quelconques (fuzz).

### Mesuré (harnais py-evm, table provisoire v0.3.0, KAT NIST 0)

| Schéma | Amont | NVMpy 0.4.0 | NVMpy 0.4.1 | Écart vs amont |
|---|---:|---:|---:|---:|
| ML-DSA-44 | 997 652 | 625 951 | 572 654 | −42,6 % |
| ML-DSA-65 | 1 208 141 | 676 628 | 628 829 | −48,0 % |
| ML-DSA-87 | 1 652 850 | 838 341 | 770 590 | −53,4 % |

100 KAT NIST par niveau, ACVP 65 et 87 28/28. core2 ML-DSA-44 : 157 999 →
102 930.

## [0.4.0] — 2026-11-28 — vérifieurs Falcon et ML-DSA complets sur VECOP

Aucun changement du code Go ni de la spécification. Contient aussi les fichiers
du zip 0.3.4 (étape 8 de `rebuild_and_test.sh` contre ETHFALCON falcon8).

### Ajouté
- `pqverifiers/` (ADR-008) : Falcon-512 et Falcon-1024 (ETHFALCON 189c486),
  ML-DSA-44, 65 et 87 (ETHDILITHIUM d46aa70), où seule la chaîne NTT passe par
  VECOP ; overlay sur les dépôts amont clonés par `setup.sh`, générateurs et
  modèles sur le miroir VECOP (`gen/`, `regen.sh`), harnais py-evm (`bench/`),
  tests forge avec `VecopMock` (miroir Yul de VECOP).
- Keccak-f[1600] bitslicé sur VECOP, precompile et opcode
  (`gen/gen_keccak_vecop.py`, `bench/bench_keccak.py`) : mesure qui fonde
  l'ADR-009.

### Vérifié
- 100 KAT NIST par schéma acceptés par les deux versions ; ACVP ML-DSA-65 et
  87 : décisions identiques à l'amont ; signatures altérées rejetées.

### Mesuré (harnais py-evm, table provisoire v0.3.0, KAT NIST 0)

| Schéma | Amont | NVMpy (precompile) | Écart |
|---|---:|---:|---:|
| Falcon-512 | 646 615 | 542 519 | −16,1 % |
| Falcon-1024 | 1 185 671 | 943 202 | −20,4 % |
| ML-DSA-44 | 997 652 | 625 951 | −37,3 % |
| ML-DSA-65 | 1 208 141 | 676 628 | −44,0 % |
| ML-DSA-87 | 1 652 850 | 838 341 | −49,3 % |

Keccak-f[1600] : helper EVM 44 007 gas, VECOP bitslicé 240 301 (precompile) et
212 437 (opcode).

## [0.3.4] — 2026-11-28 — référence ETHFALCON SWAR dans rebuild_and_test

Aucun changement du code Go ni de la spécification.

### Changé
- `rebuild_and_test.sh`, étape 8 : les lignes « Pure Yul » mesuraient
  `FalconNTT_Yul.sol`, une ancienne NTT Yul scalaire de NVMpy. Remplacées par
  le calcul s1 = INTT(NTT(s2) ∘ h) depuis s2 et la clé compacts, des deux
  côtés : NVMpy (`FalconHalfMulBench`, même chaîne que
  `ZKNOX_falcon_NVMpy.halfMul`) et ETHFALCON falcon8 SWAR (`Falcon8Ref`). Le
  falcon8 ne sépare pas la NTT directe de l'inverse : la comparaison porte
  sur la chaîne entière. `FalconNTT_Yul` reste déployé pour la vérification
  croisée des NTT.
- Étape 7 : s1 de NVMpy égal à celui d'ETHFALCON falcon8 sur deux paires
  (s2, h) pseudo-aléatoires.

### Ajouté
- `solidity/ethfalcon_ref/` : projet foundry séparé, profil d'ETHFALCON
  (optimizer_runs 1e6, via-IR, solc 0.8.30), avec `ZKNOX_NTT_falcon8.sol`
  copié sans modification d'ETHFALCON exp/pq-verifier-gas 012e080 et
  l'enveloppe `Falcon8Ref.sol`.
- `solidity/src/falcon/FalconHalfMulBench.sol`.

### Mesuré (harnais py-evm, table provisoire v0.3.0)

| s1 = INTT(NTT(s2) ∘ h), `gasHalfMul` | Gas |
|---|---:|
| NVMpy (VECOP) | 72 588 |
| ETHFALCON falcon8 SWAR (012e080) | 157 938 |

## [0.3.3] — 2026-11-28 — tests de rebuild_and_test et test_opcode réparés

Delta sur la 0.3.0 (les zips 0.3.1 et 0.3.2, qui la reprenaient en entier,
n'ont pas été appliqués). Code Go et spécification inchangés : une table
calibrée sur le Run 0.3.0 reste valable, le zip ne la contient pas.

### Corrigé
- `rebuild_and_test.sh`, étape 7 : comparait `FalconNTT_Packed.nttForward` à
  `FalconNTT_Yul.nttFwdVecop`, fonction qui n'existe plus : échec à chaque
  lancement. Remplacé par une vérification croisée contre la NTT Yul pure
  (`nttFwdYul` / `nttInvYul`) : mêmes évaluations, ordre de sortie différent
  (bit-reversed côté Yul, disposition des lanes VECOP côté Packed). L'ordre est
  lu sur NTT(X), dont les 512 valeurs sont distinctes, puis vérifié sur un
  second polynôme ; l'inverse est comparé sur un vecteur du domaine NTT
  (`scripts/ntt_crosscheck.py`). Même correction dans `run_packed.sh`
  (`scripts/` et `solidity/`).
- `VecOpBench.sol` : DOT, PERMUTE, WHERE et REPEAT passaient 64 octets de
  trop (2208 au lieu de 2144 pour N = 256, 4256 au lieu de 4192 pour N = 512),
  rejetés depuis la 0.2.0 : « err » dans le tableau de l'étape 8. Les benchs
  REPEAT dilatent la mémoire d'entrée avant la mesure, comme les autres.
- `FalconNTT_{Fwd,Inv}_Opcode.yul` : `nttForward` / `nttInverse` écrivaient le
  tableau ABI à `mload(0x40)` = 0 (pas de pointeur de mémoire libre en Yul
  pur), par-dessus les données lues : seuls les 8 premiers coefficients
  sortaient justes. Tampon de retour placé après la zone de travail. Les
  fonctions `gas*` et `*Hash` n'étaient pas touchées.
- `calibrate.sh` : si l'opcode est déjà intégré dans `core/vm`, son handler
  est rafraîchi avant les benchmarks (un ancien `instructions_vecop.go` avec
  cgo empêchait de sortir les fichiers C pour la passe pur Go).
- `rebuild_and_test.sh` installe aussi `vecop_gas_table.go` (sans opcode, la
  table de `core/vm` restait celle de la dernière calibration).
- `test_opcode.sh` : le gas de la NTT s'affichait « ? ». cast annote les
  valeurs ≥ 10 000 (`12174 [1.217e4]`) ; seul le premier champ est lu, comme
  dans `rebuild_and_test.sh`.

### Ajouté
- `test_opcode.sh`, étape 6 : hachés de la NTT directe et inverse égaux à ceux
  du precompile (FalconNTT_Fwd / FalconNTT_Inv), aller-retour par l'ABI.
- `tools/gasbench/nvmevm_opcode.py` (VECOP en opcode 0x4c dans le harnais) et
  `opcode_ntt.py` : NTT de l'opcode égale bit à bit à celle du precompile, et
  gas des deux chemins.

### Mesuré (table provisoire v0.3.0)

Sur le nœud geth de référence, `rebuild_and_test.sh` donne au gas près les
valeurs du harnais py-evm (VecOpBench ADD/SUB/MUL 466/811, 476/833, 464/818 ;
NTT Packed 22 489 / 22 504, contre 43 166 / 43 181 avec la table v0.2.1).
Opcode : harnais seulement, le nœud affichait « ? ».

| NTT-512 | precompile (FalconNTT_Fwd/Inv) | opcode 0x4c (Yul) |
|---|---:|---:|
| directe | 22 489 | 12 174 |
| inverse | 22 504 | 12 078 |

## [0.3.0] — 2026-11-28 — exécution en une passe (precompile et opcode), opcode en place

Spécification inchangée (format d'entrée, règles de validité, sémantique,
structure de la table de gas). Seules les valeurs de la table bougent.

### Optimisé
- `Run` ne décode plus les lanes : `vecOpParseHeader` valide l'en-tête, puis
  `vecOpExecBE` fait une seule passe sur les lanes big-endian lues en place.
  Une allocation par appel (la sortie) au lieu de 5.
- Go (`vecOpExecBEGo`, dans `contracts_vecop.go`) : Barrett sur 64 bits
  (`bits.Mul64`), une réduction par lane sans branche dépendante des données
  (ADD `red(a+b)`, SUB `red(a + bias − b)` avec bias = m·⌈2^32/m⌉, MUL
  `red(a·b)`), lecture de deux lanes par mot de 64 bits, boucles par
  inBit, index de REPEAT/RESHAPE/STACK par décalages (N, K et block sont des
  puissances de deux), DOT sur une somme exacte de 128 bits réduite une fois.
- C (`vecop_run_be`) : lecture big-endian par `vpshufb`, gather par chargements
  vectoriels et permutations, une réduction par résultat pour ADD et SUB, deux
  pour MUL et DOT (trois et trois avant), les 9 opérations en C, WHERE compris.
- Opcode : plus de cgo dans `instructions_vecop.go`. Les lanes sont lues dans
  la mémoire EVM sans copie (`GetPtr`) et le résultat écrit directement dans
  la mémoire, par un tampon seulement si la sortie recouvre l'entrée. Même
  `vecOpExecBE` que le precompile.

### Corrigé (opcode)
- L'expansion mémoire n'était pas facturée : `gasVecop` ignorait la taille
  demandée. Gas = expansion mémoire + `VecopLookupGas`.
- Code d'erreur du noyau ignoré : sortie à zéro et 0 empilé.
- op, inBit et mod tronqués (op = 2^64 + 2 exécutait MUL) : mêmes règles de
  validité que le precompile, 1 empilé et mémoire intacte sinon.
- WHERE : le masque est le mot `mod` de 32 octets (il partait tronqué à 32 bits
  vers un noyau sans WHERE).
- `memoryVecop` tronquait les offsets ≥ 2^64 et dilatait la mémoire pour une
  longueur nulle ; il suit maintenant `calcMemSize64`.
- `-march=native` supprimé (plus de cgo dans l'opcode).
- STACK à N = 1 : décalage indéfini en C évité (C[0] = A[0]).

### Intégration
- `opcode/precompile_fast.{c,h}` supprimés : l'opcode utilise le noyau du
  precompile. `integrate_vecop.sh` installe le cœur VECOP partagé
  (`contracts_vecop.go`, run, table, et le noyau C si AVX2) ; `test_opcode.sh`
  compile geth avec `-tags $VECOP_GO_TAGS` et lance les tests de l'opcode.
- `contracts_vecop_ckernel.go` redevient sans tag de build : un `make geth`
  sans tag compile encore le fichier C installé (le noyau Go est alors utilisé).

### Mesuré (sandbox, même conversion que la table provisoire v0.2.0)

| N = 512, pire cas | Run Go v0.2 | Run Go v0.3 | Run AVX2 v0.2 | Run AVX2 v0.3 | gas v0.2 | gas v0.3 |
|---|---:|---:|---:|---:|---:|---:|
| ADD | 6 718 ns | 1 780 ns | 3 966 ns | 1 290 ns | 679 | 180 |
| SUB | 9 895 | 1 994 | 3 994 | 1 010 | 1 000 | 202 |
| MUL | 6 430 | 1 847 | 4 256 | 1 610 | 650 | 187 |
| DOT | 8 025 | 2 343 | 3 712 | 1 619 | 811 | 237 |
| PERMUTE | 5 401 | 2 788 | 3 303 | 1 452 | 546 | 282 |
| WHERE | 6 040 | 2 271 | 6 167 | 1 425 | 624 | 230 |
| REPEAT | 5 929 | 1 913 | 4 731 | 1 032 | 600 | 194 |
| RESHAPE | 6 654 | 2 383 | 4 185 | 1 408 | 673 | 241 |
| STACK | 9 744 | 3 057 | 5 806 | 1 974 | 985 | 309 |

Opcode, N = 512, build AVX2 : MUL 3 989 → 1 074 ns, SUB 3 977 → 663, ADD
4 237 → 590, STACK 2 776 → 1 745.

Vérifieurs (py-evm, table provisoire v0.3) : `ZKNOX_falcon_NVMpy.verify`
387 047 → **350 084** (table VECOP 52 380 → 15 417), `verifyPacked` 377 887 →
340 924, NTT directe (`gasNttFwdPacked`) 39 823 → **21 573**,
`ZKNOX_ethfalcon_NVMpy` 383 308 → 346 345, Dilithium 2 190 717 → 2 108 057.

Tests : `go test` vert sur les trois builds (pur Go, AVX2, sans tag avec le
fichier C présent), dont 30 000 cas `vecOpExecBE` / `vecOpExecBEGo` contre la
référence, N jusqu'à 2^16, et 8 000 cas d'opcode (en place, sorties qui
recouvrent l'entrée, opérandes invalides, gas mémoire) sur `memory.go` et
`stack.go` de geth v1.16.7 ; fuzz ASan/UBSan de `vecop_run_be` contre
`vecop_simple` (6 000 formes) propre ; `check_fixes.py` vert.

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
