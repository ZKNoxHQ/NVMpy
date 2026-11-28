# ethfalcon_ref : référence ETHFALCON SWAR pour le banc NVMpy

`src/ZKNOX_NTT_falcon8.sol` est la copie inchangée du fichier du même nom
d'ETHFALCON (ZKNoxHQ/ETHFALCON, branche exp/pq-verifier-gas, commit 012e080,
sha256 `6d809312436457814992cb4035e6bc2fcd5941ee4e0db7a9b737252cd576f017`),
généré là-bas par `pythonref/gen_ntt8.py`. Il calcule s1 = INTT(NTT(s2) ∘ h)
sur huit lanes de 32 bits par mot, avec une réduction de Montgomery (R = 2^16).

`src/Falcon8Ref.sol` l'enveloppe avec les entrées et la sortie de
`FalconHalfMulBench.halfMul` (`solidity/src/falcon`) : s2 et h compacts (16
coefficients de 16 bits par mot, coefficient 16w + j aux bits 16j), s1 compact
canonique. Les deux contrats prennent la clé dans le même ordre NTT et rendent
le même s1 ; `scripts/rebuild_and_test.sh` le vérifie à l'étape 7 et compare
leur gas à l'étape 8 (`gasHalfMul`, mêmes vecteurs de test des deux côtés).

Projet foundry séparé : il se compile avec le profil d'ETHFALCON (solc 0.8.30,
via-IR, `optimizer_runs` 1e6, sans lequel les constantes SWAR de 32 octets ne
restent pas en PUSH32), pas avec celui de `solidity/`.

```
cd solidity/ethfalcon_ref && forge build
```

Mise à jour depuis un clone d'ETHFALCON :

```
cd ~/Desktop/github/ETHFALCON && git fetch && \
git show origin/exp/pq-verifier-gas:src/ZKNOX_NTT_falcon8.sol \
  > ~/Desktop/github/work_NVMpy/solidity/ethfalcon_ref/src/ZKNOX_NTT_falcon8.sol
```

Puis corriger le commit et le sha256 ci-dessus.
