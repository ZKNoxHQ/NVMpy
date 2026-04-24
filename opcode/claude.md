# VECOP — Synthèse technique

## Contexte

Ce répertoire (`opcode/`) contient le travail d'intégration de **VECOP** comme opcode natif de l'EVM, dans le cadre du projet **NVMpy** (EIP en cours de développement chez ZKNOX).

VECOP est une opération vectorielle sur des tableaux de `uint32` avec réduction modulaire optionnelle (Barrett). Elle est conçue pour accélérer les primitives cryptographiques post-quantiques sur l'EVM — en particulier la NTT (Number Theoretic Transform) utilisée dans Falcon-512 (EIP-8052).

---

## Motivation : opcode plutôt que precompile

Un precompile classique (ex. `staticcall` vers `0x20`) implique une **copie des données** en calldata et returndata à chaque appel. Pour une NTT Falcon-512, cela représente ~27 appels × 2048 bytes copiés dans chaque sens = ~110 KB de copies par NTT.

Un **opcode natif** reçoit directement des **pointeurs mémoire EVM** (`inOffset`, `outOffset`) sur la stack. Le kernel AVX2 opère in-place sur la mémoire de l'EVM, sans aucune copie. C'est l'avantage fondamental qui motive ce choix d'implémentation.

---

## Ce qui a été réalisé

### 1. Kernel C/AVX2 (`precompile_fast.c`)

Implémentation du kernel C/AVX2 :
- Réduction Barrett vectorisée sur 4×uint64 via intrinsics AVX2
- Fast-path identité (inBit = log₂N) : zéro allocation, lecture directe
- Fast-path gather/scatter par blocs (bit ≥ 3) : `memcpy` d'éléments contigus
- Fast-path AVX2 shuffle (bit 0/1/2) : `vperm` + `extract/blend`
- Allocation stack pour N ≤ 512 (élimine le `malloc` sur le chemin NTT)

**ABI opcode** (6 arguments entiers, 1 retour de status) :
```
inOffset | inLen | outOffset | inBit | op | modulus
```
Le handler Go (`instructions_vecop.go`) dispatche vers `vecop_simple()`,
qui prend 6 paramètres. La fonction C legacy `vecop_precompile_avx2()`
(8 paramètres avec outBit/outSide) est conservée pour rétrocompat mais
n'est plus utilisée sur le chemin actif.

**Modèle de gas** : `8 + N` (N = nombre de paires d'éléments uint32).

### 2. Intégration Geth (`integrate_vecop.sh`)

Script d'intégration automatisée (7 étapes + étape 0 de nettoyage) qui patche un dépôt `go-ethereum` pour enregistrer VECOP comme opcode `0x4c` :

- `opcodes.go` — déclaration de la constante `VECOP = 0x4c`
- `jump_table.go` — entrée `instructionSet[VECOP]` dans toutes les règles EVM (Frontier → Prague)
- `params/protocol_params.go` — constantes de gas `VecopGasBase` et `VecopGasPerElement`
- `core/vm/vecop_avx2.go` — wrapper CGO appelant `vecop_precompile_avx2()`
- `precompile_fast.c/.h` copiés dans `core/vm/`

Le script est **idempotent** : l'étape 0 supprime toute intégration précédente avant de réappliquer.

### 3. Couche Solidity (`../solidity/`)

Trois contrats consommateurs qui invoquent VECOP via un **stub contract** (technique choisie faute de support de `verbatim` en inline assembly Solidity) :

**Architecture des contrats :**
```
VecOpBase.sol          — stub (33 bytes) + _pack/_unpack/_vecop  (base partagée)
├── VecOpTest_Opcode   — 5 tests unitaires + validate() + benchSingle()
└── FalconNTT_Opcode   — NTT forward/inverse Falcon-512 (logique pure)
    └── FalconNTT_Tests — 6 tests NTT + gasNttForward() + gasNttInverse()
```

**Technique du stub** : un contrat de 33 bytes de bytecode est déployé au `constructor()`. Son runtime lit 8 × uint256 depuis la calldata, les pousse sur la stack, exécute `0x4c` (VECOP), et retourne le status sur 32 bytes. Le contrat principal l'invoque par `delegatecall`, qui exécute VECOP dans **son propre contexte mémoire** — les données ne sont jamais copiées.

**Encodage des données** : little-endian uint32 (layout natif x86 pour le kernel AVX2). Les helpers `_pack`/`_unpack` de `VecOpBase` effectuent le `bswap32` nécessaire pour convertir depuis le big-endian Solidity.

### 4. Harness de test (`../solidity/run_solidity_tests.sh`)

Script de test end-to-end qui :
1. Démarre un node `geth --dev` éphémère (port 8555)
2. Compile les contrats avec `forge build --via-ir`
3. Déploie via `eth_sendTransaction` (JSON-RPC direct) avec gas EIP-1559 minimal (1 wei)
4. Calcule les adresses de déploiement de façon déterministe : `keccak256(rlp([sender, nonce]))[12:]`
5. Exécute les 11 fonctions de test via `cast send`
6. Mesure et affiche le gas des opérations NTT

---

## État actuel

Le stack complet est intégré et scripté. La prochaine étape est de vérifier que les tests passent sur un node geth compilé avec l'opcode, ce qui validera le pipeline complet :

```
precompile_fast.c (AVX2) → Geth opcode 0x4c → delegatecall stub → Solidity NTT
```

---

## Fichiers

| Fichier | Rôle |
|---|---|
| `precompile_fast.c` | Kernel AVX2 Barrett (opération vectorielle) |
| `precompile_fast.h` | Header C |
| `integrate_vecop.sh` | Patch automatisé de go-ethereum |
| `test_vecop.sh` | Tests bas-niveau de l'opcode (Go/EVM direct) |
| `../solidity/src/VecOpBase.sol` | Base partagée : stub + pack/unpack |
| `../solidity/src/VecOpTest_Opcode.sol` | Tests VecOp |
| `../solidity/src/FalconNTT_Opcode.sol` | NTT Falcon-512 |
| `../solidity/src/FalconNTT_Tests.sol` | Tests et benchmarks NTT |
| `../solidity/run_solidity_tests.sh` | Harness de test complet |
