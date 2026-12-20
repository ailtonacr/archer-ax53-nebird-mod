import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";

const sourcePath = new URL("../src/web/ManagedSwitchPage-AX.js", import.meta.url);
const source = await readFile(sourcePath, "utf8");
const executable = source.replace(
  /^import \{ s as api \} from "\.\/update-store-DQkZxaRI\.js";\r?\n/,
  "const api = { request() { throw new Error('unexpected request'); } };\n",
);
assert.notEqual(executable, source, "SPA API dependency was not isolated");
assert.match(
  source,
  /q\('\[data-act="auto-return"\]'\)\.disabled = !getAutoReturnOperation\(gateway, busy\);/,
  "auto-return button disabled state is not wired to the tested gate",
);
assert.match(
  source,
  /onclick=\(\)=>\{const operation=getAutoReturnOperation\(gateway,busy\);if\(operation && confirm\(/,
  "auto-return click handler is not wired to the tested action selector",
);
const moduleUrl = `data:text/javascript;base64,${Buffer.from(executable).toString("base64")}`;
const { getAutoReturnOperation } = await import(moduleUrl);
assert.equal(typeof getAutoReturnOperation, "function");

const incoherentApiResponse = {
  mode: "auto",
  adapter: "unqualified",
  auto_ready: "yes",
  journal: "stable:NORMAL",
  auto_return: "0",
};
assert.equal(
  getAutoReturnOperation(incoherentApiResponse, false),
  null,
  "an incoherent positive auto_ready must not enable the button or send an on action",
);
assert.equal(
  getAutoReturnOperation({
    mode: "auto",
    adapter: "qualified",
    auto_ready: "no",
    journal: "stable:NORMAL",
    auto_return: "0",
  }, false),
  null,
  "invalid automatic policy must keep the button disabled",
);
assert.equal(
  getAutoReturnOperation({
    mode: "auto",
    adapter: "qualified",
    auto_ready: "yes",
    journal: "stable:NORMAL",
    auto_return: "0",
  }, false),
  "gateway_auto_return_on",
  "qualified adapter and valid policy must send the on action",
);
assert.equal(
  getAutoReturnOperation({
    mode: "auto",
    adapter: "unqualified",
    auto_ready: "no",
    journal: "stable:FAILOVER",
    auto_return: "1",
  }, false),
  "gateway_auto_return_off",
  "turning automatic return off must remain available when qualification is unknown",
);
assert.equal(
  getAutoReturnOperation({
    mode: "auto",
    adapter: "unverified",
    auto_ready: "no",
    journal: "stable:NORMAL",
    auto_return: "1",
  }, true),
  null,
  "busy UI must not send the off action",
);
assert.equal(
  getAutoReturnOperation({
    mode: "observe",
    adapter: "unqualified",
    auto_ready: "no",
    journal: "stable:NORMAL",
    auto_return: "1",
  }, false),
  null,
  "turning automatic return off still requires auto mode",
);
assert.equal(
  getAutoReturnOperation({
    mode: "auto",
    adapter: "unqualified",
    auto_ready: "no",
    journal: "pending:return",
    auto_return: "1",
  }, false),
  null,
  "turning automatic return off still requires a stable journal",
);
assert.equal(getAutoReturnOperation(null, false), null);

console.log("OK: SPA gates automatic-return on/off actions against the current gateway snapshot");
