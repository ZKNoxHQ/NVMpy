# gasbench : mesure de gas et contrôles du precompile NVMpy sans nœud geth

py-evm (règles Prague) avec les deux precompiles NVMpy branchés en Python :
VECOP (0x20) recopie `precompile/contracts_vecop.go` (règles de validité et
noyau Go de la v0.2.0) et lit la table `precompile/vecop_gas_table.go` à
l'import ; SHAKE-256 (0x21) recopie `shake/contracts_shake.go` (60 + 12 par mot
d'entrée et de sortie). Le gas facturé par un precompile est celui de sa table,
le reste est l'EVM : le résultat ne dépend pas de la machine. Contrôle du
harnais : sur `ZKNOX_falcon8.verify` (ETHFALCON exp/pq-verifier-gas, 012e080)
py-evm donne 633 194 contre 635 694 dans le gas report de forge, écart = accès
froid au compte (2 500).

## Prérequis

```
pip install py-evm eth-abi    # py-evm 0.12.x ; eth-abi pour scripts/extract_kat.py
forge, cast, solc 0.8.30      # foundry
gcc avec -mavx2               # diff_kernels.py, gather_overflow.c
```

## Compilation des contrats

```
cd solidity
forge build src/falcon_nist src/ethfalcon src/probe
# Dilithium : dépendance InterfaceVerifier absente des sous-modules
git clone --depth 1 https://github.com/ZKNoxHQ/InterfaceVerifier lib/InterfaceVerifier
forge build --remappings "InterfaceVerifier/=lib/InterfaceVerifier/src/" \
            --remappings "sstore2/=lib/sstore2/contracts/" src/dilithium_nist src/dilithium
cd ..
python3 scripts/extract_kat.py solidity/test/ZKNOX_dilithium_NVMpy.t.sol /tmp/dkat
cd tools/gasbench
```

## Scripts

| Script | Contenu |
|---|---|
| `check_fixes.py` | non-régression v0.2.0 : KAT acceptés, encodages non canoniques rejetés, packés corrects, gas |
| `bench_verify.py` | verify NIST et fonctions `gas*` du contrat, appels VECOP par opération |
| `probe_verify.py` | verify découpé par `gasleft()` (contrat `Probe_falcon_NVMpy`) |
| `malleability.py` | s2 non canonique (c -> c + q) : 0 attendu depuis la v0.2.0 |
| `diff_kernels.py` | fuzz différentiel miroir Go contre noyau C/AVX2, rejets des formes invalides |
| `gather_overflow.c` | contrôle ASan des formes qui débordaient avant la v0.2.0 |
| `opcode_ntt.py` | NTT Falcon par l'opcode 0x4c (`nvmevm_opcode.py`) contre la NTT du precompile : sorties et gas |

Résultats au 2026-11-28 (v0.3.0, table provisoire) :

```
ZKNOX_falcon_NVMpy.verify       350 084  (87 appels VECOP, table 15 417)
ZKNOX_falcon_NVMpy.verifyPacked 340 924
ZKNOX_ethfalcon_NVMpy.verify    346 345  (moyenne 5 KAT)
ZKNOX_dilithium_NVMpy           2 108 057 (378 appels VECOP, table 35 424)
NTT directe isolée               21 573
NTT-512 FalconNTT_Fwd/Inv        22 489 / 22 504 (precompile)
NTT-512 opcode 0x4c (Yul)        12 174 / 12 078
```

`opcode_ntt.py` compile les deux fichiers de `opcode/solidity/` avec solc
(`--solc` pour un autre binaire).
