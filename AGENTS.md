## graphify

This project has a knowledge graph at graphify-out/ with god nodes, community structure, and cross-file relationships.

When the user types `/graphify`, use the installed graphify skill or instructions before doing anything else.

Rules:
- For codebase questions, first run `graphify query "<question>"` when graphify-out/graph.json exists. Use `graphify path "<A>" "<B>"` for relationships and `graphify explain "<concept>"` for focused concepts. These return a scoped subgraph, usually much smaller than GRAPH_REPORT.md or raw grep output.
- Dirty graphify-out/ files are expected after hooks or incremental updates; dirty graph files are not a reason to skip graphify. Only skip graphify if the task is about stale or incorrect graph output, or the user explicitly says not to use it.
- If graphify-out/wiki/index.md exists, use it for broad navigation instead of raw source browsing.
- Read graphify-out/GRAPH_REPORT.md only for broad architecture review or when query/path/explain do not surface enough context.
- After modifying code, run `graphify update .` to keep the graph current (AST-only, no API cost).

## Gateway failover — mandatory implementation tracker and build gate

Before resuming this work, read `CHECKLIST.md` and relevant `docs/GATEWAY-FAILOVER.md` evidence. Update the stable item IDs as work advances using only Pendente, Parcial (implementation in progress), Concluído (acceptance evidence met). The operator-approved 2026-12-06 three-phase decision in `CHECKLIST.md` and `docs/CHECKLIST-REORG-PROPOSAL.md` supersedes the former all-A/B-before-build rule: **generate a disarmed candidate only after completing the software, offline integration and documentation gates and passing `python3 scripts/check-build-gate.py CHECKLIST.md --phase build` plus frozen-input verification.** A07/A10–A13/A15/A17/B03/B04 retain their real status and physical acceptance criteria; they must not be marked Concluído from mocks or the build itself. Installation requires the separate `--phase install` gate, independent local recovery, isolated bench and specific operator authorization; production requires `--phase production` and all A–D criteria. If D exposes a defect, reopen the corresponding A/B items before a new build. Preserve artifacts and telemetry, no automatic flash, no GitHub Actions or tags. Obsidian remains the canonical infrastructure documentation.
