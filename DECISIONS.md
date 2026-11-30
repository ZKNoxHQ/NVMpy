# DECISIONS.md — ADR

## ADR-001 — Domaine d'entrée du precompile VECOP fixé par la spécification

**Statut** : accepté (v0.2.0)

**Contexte**
Le noyau Go et le noyau C/AVX2 donnaient des résultats différents dès que
`inBit > log2 N`, et le gather C sortait de ses tampons quand N n'était pas
multiple de 2^(inBit+1). inBit était tronqué à 32 bits. Aucun vérifieur ne
sort de ce domaine : sur les KAT Falcon NIST, ETHFALCON et Dilithium, tous les
appels ont N puissance de deux et inBit ≤ log2 N.

**Décision**
Une entrée est valide si et seulement si N = (len − 96)/8 est une puissance de
deux, 1 ≤ N ≤ 2^16, inBit ≤ log2 N lu sur 256 bits, les 31 premiers octets de
l'op flag sont nuls, le paramètre tient sur 32 bits (sauf WHERE) et vaut 0 pour
PERMUTE. Sinon l'appel échoue et consomme le gas fourni.

**Conséquences**
Le gather ne lit et n'écrit que dans ses blocs, par construction et par la
revérification côté C. La table de gas est indexée exactement par log2 N.
Un appelant qui voudrait un N quelconque doit compléter à la puissance de deux
supérieure.

## ADR-002 — Arithmétique exacte sur lanes non réduites

**Statut** : accepté (v0.2.0)

**Contexte**
Le Barrett AVX2 supposait des entrées réduites ; le Go calculait `%` sur 64
bits. Deux options : exiger des lanes < m (rejet sinon, contrôle O(N)) ou
définir le résultat pour toute lane.

**Décision**
ADD, SUB, MUL, DOT rendent le résidu exact dans [0, m) de l'opération entière,
pour toute lane de 32 bits ; SUB est la différence entière `A − B` réduite ;
m = 0 réduit modulo 2^32 ; m = 1 rend 0. Côté C : lanes réduites d'abord
(x < 2^32 ≤ 2^32·m), produit de résidus < m² < 2^32·m, quotient de Barrett sur
les 64 bits hauts exacts de x·mu (erreur ≤ 1), une soustraction conditionnelle.

**Conséquences**
Pas de condition cachée sur les données. Le coût d'une réduction de plus par
lane côté C est absorbé par le surcoût par appel (décodage, gather, encodage),
qui domine.

## ADR-003 — Gas = Run complet, pire cas, build le plus lent

**Statut** : accepté (v0.2.0), valeurs provisoires

**Contexte**
L'ancienne table mesurait le seul noyau AVX2 sur des entrées favorables
(86 gas pour MUL à N = 512). Un nœud paie aussi la vérification, le décodage
de 2N lanes, le gather et l'encodage, et un nœud sans AVX2 exécute le Go.
Mesuré : le `Run` complet coûte de 2 à 17 fois l’ancienne entrée.

**Décision**
Entrée (op, log2 N) = ceil(t · 3000 / t_ecrecover), t = médiane de
`BenchmarkVecopRun` au pire cas (inBit 0, lanes non réduites, m = 2^32 − 5,
STACK chemin général) sur le plus lent des builds Go et AVX2, rendue croissante
en N. Au-delà de 1024 : extrapolation linéaire.

**Conséquences**
La NTT Falcon passe de ~17,9 k à ~39,8 k gas par transformée et le produit par
VECOP (~80 k) ne fait plus mieux que la NTT SWAR en EVM pur d'ETHFALCON (~76 k
pour le produit complet). Le gain de VECOP sur la NTT suppose désormais de
regrouper les opérations dans un seul appel, ou d'accélérer le `Run` Go
(décodage et gather fusionnés, réduction sans division), qui fixe le prix.

## ADR-004 — Un seul point d'entrée C

**Statut** : accepté (v0.2.0)

**Contexte**
`vecop_precompile_avx2` et `vecop_where` (API à outBit/scatter) restaient
compilés dans le binaire du nœud sans être appelés par `Run`, avec le même
gather non protégé.

**Décision**
Ne garder que `vecop_simple`, qui revérifie la forme et rend un code d'erreur.
WHERE reste en Go sur les deux builds.

**Conséquences**
Surface de code consensus réduite. Les bancs qui appelaient l'ancienne API
sont retirés ou réécrits.

## ADR-005 — Encodages canoniques dans les vérifieurs Falcon

**Statut** : accepté (v0.2.0)

**Contexte**
Les vérifieurs acceptaient des coefficients de s2 ≥ q : pour c ≤ 6144,
remplacer c par c + q laisse la norme centrée et le produit inchangés.
ETHFALCON rejette ces encodages depuis l'audit du 2026-11-16.

**Décision**
Les quatre points d'entrée `verify*` de `ZKNOX_falcon_NVMpy` et
`ZKNOX_ethfalcon_NVMpy` rendent `false` si un coefficient de s2 ou de la clé
n'est pas < q (contrôle SWAR sur 32 mots compacts ou 64 mots packés), comme
ETHFALCON.

**Conséquences**
Un seul encodage valide par signature, ce dont dépendent les protections
contre le rejeu indexées sur le hash de la signature. Coût : quelques milliers
de gas par vérification.

## ADR-006 — Une exécution en une passe partagée par le precompile et l'opcode

**Statut** : accepté (v0.3.0)

**Contexte**
Depuis l'ADR-003, le gas suit le temps du `Run` complet sur le build le plus
lent. Mesuré : décodage des lanes, gather et encodage prenaient environ 70 %
du temps d'un MUL à N = 512 en pur Go, avec 5 allocations ; l'arithmétique,
moins de 1 µs. L'opcode refaisait le même travail (copie de la mémoire, échange
d'octets en Go, cgo, recopie). La spécification ne change pas.

**Décision**
Une fonction `vecOpExecBE(lanes, out, ...)` lit les lanes big-endian en place,
calcule et écrit la sortie en une passe : `vecOpExecBEGo` sur le build pur Go,
`vecop_run_be` en C avec `-tags vecop_avx2`. `Run` l'appelle sur l'entrée de
l'appel, l'opcode sur la mémoire EVM (sortie directe sans recouvrement, tampon
sinon). L'opcode n'a plus de cgo ni de noyau C à lui. `vecOpKernelGo` reste la
référence simple des tests.

**Conséquences**
Table divisée par 1,7 à 5 selon l'opération (NTT Falcon : ~27 k → ~8 k de
table). L'arithmétique devient sans branche dépendante des données, donc le
pire cas de calibration coïncide avec le cas courant. L'opcode coûte la même
table que le precompile alors qu'il fait moins de travail (pas de copie) ; une
table propre à l'opcode demanderait une modification de spécification.

## ADR-007 — Opérandes de l'opcode validés comme le precompile, mémoire facturée

**Statut** : accepté (v0.3.0)

**Contexte**
`opVecop` tronquait op, inBit et mod, ignorait le code d'erreur du noyau et
ne facturait pas l'expansion mémoire ; WHERE recevait un masque tronqué.

**Décision**
Mêmes règles de validité que le precompile (ADR-001) : opérande invalide →
1 empilé, mémoire intacte. WHERE prend le mot `mod` de 32 octets comme masque,
comme le mot de 32 octets de l'entrée du precompile. Gas = expansion mémoire
(`memoryGasCost`) + `VecopLookupGas`, tailles par `calcMemSize64`.

**Conséquences**
L'opcode suit sa propre convention d'erreur (0/1 empilé) avec les règles du
precompile. À noter pour un rebase sur geth ≥ v1.17 : les fonctions de gas y
renvoient `GasCosts`.

## ADR-008 — Vérifieurs complets : overlay sur les dépôts amont à des commits épinglés

**Statut** : accepté (v0.4.0)

**Contexte**
L'impact de VECOP se mesure sur une vérification entière, pas sur une NTT
isolée : SHAKE, décodages et contrôles pèsent plus que la NTT une fois celle-ci
accélérée. Les vérifieurs de référence sont ceux d'ETHFALCON et d'ETHDILITHIUM,
qui évoluent ; recopier leurs sources dans NVMpy figerait une version sans le
dire.

**Décision**
`pqverifiers/` ne contient que l'overlay NVMpy (sources `src/nvmpy/`, tests,
profil foundry), les générateurs et le harnais. `setup.sh` clone ETHFALCON
189c486 (exp/falcon1024) et ETHDILITHIUM d46aa70 (mldsa87), copie l'overlay et
construit. Les variantes NVMpy remplacent uniquement la chaîne NTT (Falcon :
s1 = INTT(NTT(s2) ∘ h) ; ML-DSA : core2) et gardent l'API, les formats de clé et
de signature et tout le reste du code amont. Correction en forge avec
`VecopMock` ; gas sur le harnais py-evm, qui lit la table du dépôt.

**Conséquences**
Les chiffres suivent la table (`make calibrate`) sans retouche. Un
changement amont demande de déplacer le commit épinglé et de relancer
`gen/regen.sh` et `run.sh`. Les vérifieurs NVMpy ne sont mesurés qu'en
precompile : en Solidity, `verbatim` n'existe pas, la variante opcode est
estimée par le coût d'appel mesuré (116 gas par appel).

## ADR-009 — SHAKE reste sur le helper EVM

**Statut** : accepté (v0.4.0)

**Contexte**
Une fois la NTT passée sur VECOP, Keccak-f[1600] représente 55 à 72 % du gas
des vérifieurs. VECOP n'a pas d'opération bit à bit ; la seule écriture de
Keccak-f est bitslicée (un bit par lane, XOR = ADD, AND = MUL modulo 2^32).

**Décision**
SHAKE reste sur le helper Keccak-f amont. La permutation bitslicée est gardée
comme mesure (`gen/gen_keccak_vecop.py`, `bench/bench_keccak.py`), pas
utilisée par les vérifieurs.

**Conséquences**
Mesuré : 240 301 gas par permutation en precompile, 212 437 en opcode, contre
44 007 pour le helper. Borne basse par tour, table seule : un PERMUTE, un MUL
et deux ADD sur 2048 lanes, 3 454 gas, soit 82 896 par permutation (1,9 fois le
helper). Accélérer SHAKE demanderait une opération ou un precompile hors de la
spécification actuelle de VECOP.

## ADR-010 — UseHint et w1Encode de ML-DSA sur VECOP

**Statut** : accepté (v0.4.1) ; amende l'ADR-008 : pour ML-DSA, la variante
NVMpy remplace aussi UseHint et l'encodage de w1.

**Contexte**
Une fois la NTT sur VECOP, core2 de ML-DSA-44 restait à 157 999 gas, dont
45 765 (sans indice) pour `useHintPacked` amont, en SWAR, plus la conversion des
lanes VECOP vers son format packé. UseHint demande une division par γ2 et des
comparaisons ; VECOP n'a ni l'une ni les autres.

**Décision**
u = ⌈r/γ2⌉ = 2·a1 + [r0 > 0] se calcule exactement : SUB modulo γ2 donne
(−r) mod γ2, ADD donne s = γ2·u. Avec γ2 ≡ c (mod M), l'ADD modulo M de s et de
K = 2f + h donne l'indice c·u + 2f + h (h : indice FIPS 204, posé par un WHERE
par polynôme sur le masque, bits inversés en EVM pour l'ordre de WHERE ; f :
position du coefficient dans son groupe). Un PERMUTE dans une table donne la
valeur de w1 déjà placée à ses bits, des ADD à inBit 0 somment les groupes.
ML-DSA-44 : c = 10, M = 1013, table de 888 lanes, groupes de 4 coefficients
(3 octets, compactés en EVM). ML-DSA-65/87 : c = 16, M = 1259, table de 528
lanes, groupes de 8 coefficients (4 octets, sortie directe). Spécification de
VECOP inchangée.

**Conséquences**
core2 ML-DSA-44 : 157 999 → 102 930. Vérification : −53 297 (44), −47 799 (65),
−67 751 (87) ; 6 à 7 appels VECOP de plus. Code : 22 980 octets pour la
variante 44 (1 596 sous EIP-170), 20 933 (65), 20 627 (87). c et M dépendent de
γ2 : un autre jeu de paramètres demande une nouvelle recherche
(`gen/vusehint.py` vérifie la condition). SHAKE représente maintenant 59 à 72 %
du gas des vérifieurs NVMpy.

## ADR-011 — Gas : chaque build contre l'ecrecover du même build

**Statut** : accepté (v0.4.5) ; amende l'ADR-003 : la conversion du temps
en gas se fait par paire de builds (le build le plus lent était converti avec
un seul ecrecover).

**Contexte**
La table prenait le temps du build VECOP le plus lent (en pratique le noyau Go
pur) et le convertissait avec l'ecrecover du build cgo, c'est-à-dire
libsecp256k1 en C. Le rapport mettait du Go face à du C optimisé : il chargeait
VECOP de l'écart de performance entre Go et C, qui ne tient pas à l'opération.

**Décision**
Chaque implémentation de référence est mesurée contre ecrecover dans le même
build, à niveau d'optimisation égal :
- build cgo : noyau C/AVX2 contre ecrecover sur libsecp256k1 ;
- build sans cgo (`CGO_ENABLED=0`) : noyau Go pur contre ecrecover sur le
  secp256k1 Go pur de geth (decred).

`gas = ceil(3000 * max(t_C / t_ecrecover_C, t_Go / t_ecrecover_Go))`, toujours au
pire cas d'entrée et croissant en N. Sans AVX2, seule la paire Go compte.
`make calibrate` affiche pour chaque entrée le build qui la fixe et réécrit la
table de l'EIP entre les marqueurs `gas-table`.

**Conséquences**
Le maximum garde la protection d'origine : aucune des deux implémentations ne
peut être plus lente, rapportée à son ecrecover, que ce que le gas facture. La
mesure en Go pur se fait sans cgo, ce qui demande que rien dans core/vm
n'importe "C" (vrai depuis la v0.3.0, vérifié par le script). Un nœud qui
ferait tourner le noyau Go avec un ecrecover en C (ARM sans noyau SIMD, par
exemple) a un rapport moins favorable que celui facturé : la réponse prévue est
un noyau natif pour cette architecture plutôt qu'une table alignée sur le cas le
moins optimisé.
