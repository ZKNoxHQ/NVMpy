"""py-evm runner for the PQ verifier comparison (repo verifier vs NVMpy variant).

Same chain as tools/gasbench/nvmevm.py (Prague rules, VECOP 0x20 with the gas
table of precompile/vecop_gas_table.go). Contracts are deployed by transaction
so that constructors (helper binding, immutables) run.
"""
import json, os, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import _paths  # noqa: F401  (tools/gasbench on sys.path)
import nvmevm
from nvmevm import make_chain, SENDER, SK
from eth import constants
from eth._utils.address import generate_contract_address
from eth_abi import encode, decode
from eth_utils import keccak

HELPER = bytes.fromhex("000000000000000000000000000000000000f160")


def artifact(path):
    d = json.load(open(path))
    return bytes.fromhex(d["bytecode"]["object"][2:]), d["abi"]


def helper_runtime(hexfile):
    return bytes.fromhex(open(hexfile).read().strip().removeprefix("0x"))


def new_chain(extra=None, vm_class=None):
    kw = {} if vm_class is None else {"vm_class": vm_class}
    return make_chain(extra or {}, **kw)


def deploy(chain, initcode, ctor_types=(), ctor_args=()):
    vm = chain.get_vm()
    nonce = vm.state.get_nonce(SENDER)
    data = initcode + (encode(list(ctor_types), list(ctor_args)) if ctor_types else b"")
    tx = vm.create_unsigned_transaction(nonce=nonce, gas_price=10, gas=60_000_000,
                                        to=constants.CREATE_CONTRACT_ADDRESS, value=0, data=data
                                        ).as_signed_transaction(SK, chain_id=1337)
    _, _, comp = chain.apply_transaction(tx)
    assert not comp.is_error, comp.error
    return generate_contract_address(SENDER, nonce)


def selector(sig):
    return keccak(text=sig)[:4]


def call(chain, to, sig, types, args, gas=1_500_000_000):
    comp, used = nvmevm.call(chain, to, selector(sig) + encode(types, args), gas=gas)
    return comp, used


def code_size(chain, addr):
    return len(chain.get_vm().state.get_code(addr))


def allow_big_code(enable=True):
    """Probe contracts only (the verifiers are measured under EIP-170)."""
    import eth.vm.forks.spurious_dragon.computation as sd
    import eth.vm.forks.shanghai.computation as sh
    sd.EIP170_CODE_SIZE_LIMIT = 1 << 20 if enable else 24576
    if hasattr(sh, "MAX_INITCODE_SIZE"):
        sh.MAX_INITCODE_SIZE = 1 << 21 if enable else 49152
