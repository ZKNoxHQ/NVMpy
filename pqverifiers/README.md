# pqverifiers : vérifieurs Falcon et ML-DSA complets sur VECOP

Les vérifieurs Solidity de ZKNOX (ETHFALCON, ETHDILITHIUM), dans leur dernière version, où
la NTT passe par VECOP (precompile 0x20), avec pour ML-DSA UseHint et l'encodage de w1.
Tout le reste est le code amont, inchangé : SHAKE (helper Keccak-f[1600] externe),
décodages, SampleInBall, hash-to-point, norme. Mêmes API et mêmes formats de clé et de
signature que les vérifieurs amont ; les deux versions sont mesurées sur les mêmes vecteurs.

| Schéma | Amont | Commit | Vérifieur amont | Variante NVMpy |
|---|---|---|---|---|
| Falcon-512 | ETHFALCON exp/falcon1024 | 189c486 | `ZKNOX_falcon8` | `ZKNOX_falcon8_nvmpy` |
| Falcon-1024 | ETHFALCON exp/falcon1024 | 189c486 | `ZKNOX_falcon1024` | `ZKNOX_falcon1024_nvmpy` |
| ML-DSA-44 | ETHDILITHIUM mldsa87 | d46aa70 | `ZKNOX_dilithium` | `ZKNOX_dilithium_nvmpy` |
| ML-DSA-65 | ETHDILITHIUM mldsa87 | d46aa70 | `ZKNOX_dilithium65` | `ZKNOX_dilithium65_nvmpy` |
| ML-DSA-87 | ETHDILITHIUM mldsa87 | d46aa70 | `ZKNOX_dilithium87` | `ZKNOX_dilithium87_nvmpy` |

## Reproduire

Prérequis : forge, git, Python avec py-evm et eth_abi (ceux de `tools/gasbench`, vérifiés
par `run.sh`) ; les clés ML-DSA des KAT sont produites par le `pythonref` d'ETHDILITHIUM, qui
demande polyntt et pycryptodome (vérifiés par `setup.sh`) :

```bash
python3 -m pip install 'polyntt @ git+https://github.com/ZKNoxHQ/NTT.git@main#subdirectory=assets/pythonref/' pycryptodome
```

```bash
cd ~/Desktop/github/work_NVMpy/pqverifiers
./setup.sh      # clones aux commits épinglés dans build/, overlay, KAT ML-DSA, forge build (~10 min)
./run.sh        # forge (VecopMock) puis harnais py-evm ; QUICK=1 ./run.sh pour forge seul
gen/regen.sh    # régénère les sources générées et vérifie qu'elles sont identiques
```

Correction : forge, avec `VecopMock` (miroir Yul de VECOP, `vm.etch` en 0x20), 100 KAT NIST
pour Falcon-512 et Falcon-1024, 10 KAT par niveau ML-DSA en forge et les 100 sur le harnais
py-evm, plus les vecteurs ACVP sigVer/sigGen d'ETHDILITHIUM pour 65 et 87 (28/28 décisions
conformes par niveau, comme l'amont). Signatures altérées (z, indices, c~, message)
rejetées par les deux versions. w1 de core2 identique octet par octet à celui de l'amont sur
z et c de KAT avec des masques d'indices quelconques (1/2 à 1/16 des bits, fuzz forge), et
modèle UseHint/w1Encode contre FIPS 204 sur le miroir VECOP (`gen/vusehint.py`).

Gas : harnais py-evm de `tools/gasbench` (Prague, VECOP au gas de
`precompile/vecop_gas_table.go`, identique au nœud geth au gas près), `gasleft()` autour de
l'appel externe comme les benchs forge des dépôts amont. La table du dépôt fait foi : une
table recalibrée (`make calibrate`) change les chiffres NVMpy sans autre action.

## Résultats (KAT NIST 0 et moyenne des KAT 0 à 9)

Table de gas calibrée le 2026-11-28 (`make calibrate`, i7-1370P du ThinkPad P14s Gen 4 de
référence, ecrecover 21 782 ns = 3000 gas), mesures de `run.sh` sur cette machine.

| Schéma | Amont KAT0 | NVMpy KAT0 | Écart | Amont moy. | NVMpy moy. | Appels VECOP | Gas table VECOP |
|---|---:|---:|---:|---:|---:|---:|---:|
| Falcon-512 | 646 615 | 542 062 | −16,2 % | 667 519 | 562 997 | 95 | 17 009 |
| Falcon-1024 | 1 185 671 | 942 377 | −20,5 % | 1 209 696 | 966 435 | 109 | 36 447 |
| ML-DSA-44 | 997 652 | 571 653 | −42,7 % | 1 050 376 | 622 283 | 149 | 38 445 |
| ML-DSA-65 | 1 208 141 | 626 568 | −48,1 % | 1 259 640 | 677 021 | 127 | 71 635 |
| ML-DSA-87 | 1 652 850 | 768 159 | −53,5 % | 1 703 028 | 818 218 | 139 | 75 081 |

Opcode 0x4c (estimation) : les vérifieurs sont en Solidity, où `verbatim` n'existe pas ; la
variante opcode est estimée par le coût d'appel mesuré sur le Keccak bitsliced ci-dessous,
même code dans les deux modes : 116 gas de moins par appel (STATICCALL et en-tête), la
table est la même.

| Schéma | NVMpy opcode (estim.) | Écart vs amont |
|---|---:|---:|
| Falcon-512 | 531 042 | −17,9 % |
| Falcon-1024 | 929 733 | −21,6 % |
| ML-DSA-44 | 554 369 | −44,4 % |
| ML-DSA-65 | 611 836 | −49,4 % |
| ML-DSA-87 | 752 035 | −54,5 % |

Ce qui porte le gain :
- Falcon : la chaîne s1 = INTT(NTT(s2) ∘ h), dépaquetage de la clé compacte (constante CRT
  0x25510001) et conversion de sortie au format falcon8 compris, passe de 157 829 à 53 106
  gas (Falcon-512).
- ML-DSA : NTT par lots entrelacés (lane = c·m + p), produit matrice-vecteur et c·t1 en
  MUL/ADD vectoriels, puis UseHint et w1Encode : core2 de ML-DSA-44 passe de 529 597 à
  101 929 gas (les trois NTT VECOP : 56 999). UseHint + w1Encode amont (`useHintPacked`,
  SWAR 4 coefficients par mot) coûtait 45 765 gas sans indice et 77 355 avec un indice sur un
  quart des coefficients (`bench/probe_parts.py`) ; sa version VECOP remplace aussi la
  conversion vers le format packé.
- UseHint sur VECOP (`gen/vusehint.py`) : u = ⌈r/γ2⌉ = 2·a1 + [r0 > 0] par SUB modulo γ2
  puis ADD (s = r + ((−r) mod γ2) = γ2·u) ; l'indice (s + K) mod M vaut c·u + 2f + h car
  γ2 ≡ c (mod M) (44 : c = 10, M = 1013 ; 65/87 : c = 16, M = 1259), avec h l'indice de
  FIPS 204 (WHERE par polynôme sur le masque) et f la position du coefficient dans son
  groupe ; un PERMUTE dans une table de 888 ou 528 lanes donne directement la valeur de w1
  placée à ses bits, et des ADD (inBit 0) somment les groupes de 8 coefficients de 4 bits
  (65/87 : octets de w1 dans l'ordre) ou de 4 coefficients de 6 bits (44 : lanes
  [00 b0 b1 b2] compactées en EVM). 10 appels VECOP pour ML-DSA-44, 13 et 15 pour 65 et 87.

## SHAKE

Part du helper Keccak-f[1600] amont dans une vérification (KAT 0, gas consommé dans le
helper) :

| Schéma | Gas Keccak | Appels | Part amont | Part NVMpy |
|---|---:|---:|---:|---:|
| Falcon-512 | 359 703 | 9 | 55,6 % | 66,4 % |
| Falcon-1024 | 679 439 | 17 | 57,3 % | 72,1 % |
| ML-DSA-44 | 375 830 | 3 | 37,7 % | 65,7 % |
| ML-DSA-65 | 375 833 | 3 | 31,1 % | 60,0 % |
| ML-DSA-87 | 458 585 | 3 | 27,7 % | 59,7 % |

Après la NTT, SHAKE est le premier poste. VECOP n'a pas d'opération bit à bit : la seule
écriture possible de Keccak-f est bitslicée, un bit d'état par lane u32, XOR = ADD et AND = MUL
modulo 2^32 (la parité est conservée, rien n'est réduit dans la permutation), ρ∘π = PERMUTE,
les décalages en x de χ et la diffusion de θ en MCOPY. `gen/gen_keccak_vecop.py` génère cette
permutation (objet Yul, precompile et opcode), vérifiée contre une Keccak-f de référence.

| Keccak-f[1600], une permutation | Gas | vs helper |
|---|---:|---:|
| Helper EVM amont `f1600_170` (STATICCALL compris) | 44 007 | 1 |
| VECOP precompile, 24 tours | 232 453 | 5,3× |
| VECOP opcode, 24 tours | 204 589 | 4,6× |
| Borne basse VECOP, table seule (PERMUTE + MUL + 2 ADD à N = 2048 par tour) | 76 560 | 1,7× |

Conversion d'état en plus pour la version VECOP : 26 704 (étalement), 28 485 (regroupement),
12 618 (mémoire et table de PERMUTE). Un tour coûte au minimum un PERMUTE, un MUL et deux ADD
sur 1600 lanes, soit N = 2048 et 3 190 gas de table : même sans surcoût d'appel ni conversion,
la permutation VECOP coûte 1,7 fois le helper EVM. SHAKE n'est donc pas accéléré par VECOP
avec la spécification et la table actuelles.

## Contenu

- `overlay/ethfalcon/src/nvmpy/` : `ZKNOX_NTT_falcon{8,1024}_vecop.sol` (générés),
  `ZKNOX_falcon8_nvmpy.sol`, `ZKNOX_falcon1024_nvmpy.sol`, `GasBench.sol`, `ProductProbe512.sol`.
  Falcon-1024 lit ses tables dans un contrat de données (24 561 octets, codehash vérifié au
  constructeur) pour rester sous EIP-170.
- `overlay/ethfalcon/test/` : `VecopMock.sol`, tests KAT/produit/altération, extraction des
  vecteurs du harnais (`nvmpy_dump512*.t.sol`), `vecop_tables1024.hex`.
- `overlay/ethdilithium/src/nvmpy/` : `ZKNOX_NTT_dilithium_vecop.sol` (généré, core2 des
  trois niveaux avec UseHint et w1Encode, tables `_VD_UH44` et `_VD_UH6587`), `ZKNOX_dilithium{,65,87}_nvmpy.sol` (copies des contrats amont où seul
  l'appel à `dilithiumCore2Calldata*` est remplacé), sondes de segments.
- `overlay/ethdilithium/test/` : `VecopMock.sol`, `nvmpy_mldsa.t.sol` (KAT, altérations),
  `nvmpy_core2.t.sol` (w1 contre core2 amont, masques d'indices quelconques) ;
  `foundry.nvmpy.toml` est ajouté au `foundry.toml` amont (profil `nvmpy` : Prague, limite de
  gas pour le mock).
- `gen/` : modèles sur le miroir VECOP (`vntt.py`, `vnttb.py`, `vusehint.py`), générateurs Solidity,
  générateur Keccak, `gen_kat_mldsa.py` (clés au format calldata depuis les .rsp NIST),
  `regen.sh`.
- `bench/` : harnais (`pqbench.py`, `_paths.py`), benchs, `kat512.txt` (100 KAT Falcon-512
  au format du harnais), fuzz du mock contre le miroir.
