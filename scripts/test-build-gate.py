import importlib.util
from pathlib import Path
spec = importlib.util.spec_from_file_location("gate", Path(__file__).with_name("check-build-gate.py"))
gate = importlib.util.module_from_spec(spec)
spec.loader.exec_module(gate)
lines = [f"| {i} | Concluído | work | evidence |" for i in sorted(gate.REQUIRED)]
assert gate.blockers("\n".join(lines)) == []
assert gate.blockers("\n".join(lines).replace("A01 | Concluído", "A01 | Parcial")) == [("A01", "Parcial")]
assert gate.blockers("\n".join(lines + ["| A29 | Pendente | new work | proof |"])) == [("A29", "Pendente")]
assert gate.blockers("\n".join(lines + ["| C01 | Pendente | final build | later |"])) == []
for bad in (lines[1:], lines + [lines[0]], ["| A01 | Done | work | proof |"] + lines[1:], ["| A01 | Concluído | work | |"] + lines[1:]):
    try:
        gate.blockers("\n".join(bad))
    except ValueError:
        pass
    else:
        raise AssertionError("invalid checklist accepted")
print("OK: firmware gate blocks incomplete, missing, duplicate and invalid A/B rows")
