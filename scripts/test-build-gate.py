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
def pending(ids):
    return "\n".join(row.replace("Concluído", "Parcial") if row.split("|")[1].strip() in ids else row
                     for row in lines + [f"| {i} | Concluído | work | evidence |"
                                         for i in sorted(gate.PRODUCTION_REQUIRED)])
assert gate.blockers(pending(gate.BUILD_DEFERRED)) == []
assert gate.blockers(pending(gate.BUILD_DEFERRED), "install") == sorted(
    (i, "Parcial") for i in {"A28", "B03", "B06"})
assert gate.blockers(pending(gate.BUILD_DEFERRED), "production") == sorted(
    (i, "Parcial") for i in gate.BUILD_DEFERRED)
for ident in ("A14", "B01", "B02", "B05"):
    assert gate.blockers(pending({ident})) == [(ident, "Parcial")]
assert gate.blockers(pending({"C01", "C02", "B03"}), "install") == [
    ("B03", "Parcial"), ("C01", "Parcial"), ("C02", "Parcial")]
assert gate.blockers(pending({"D07"}), "production") == [("D07", "Parcial")]
for phase in ("install", "production"):
    try:
        gate.blockers("\n".join(lines), phase)
    except ValueError:
        pass
    else:
        raise AssertionError("missing image/homologation rows accepted")
print("OK: phase-specific gates preserve recovery, image and production qualification")
