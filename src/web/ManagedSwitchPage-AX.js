import { s as api } from "./update-store-DQkZxaRI.js";

const API = "/admin/managed_switch";
const ROOT_ID = "ax53-managed-switch-page";
const STYLE_ID = "ax53-managed-switch-style";

/** Select a permitted automatic-return action from the current gateway snapshot. */
export function getAutoReturnOperation(gateway, busy) {
  if (busy || !gateway || gateway.mode !== "auto" ||
      !["stable:NORMAL", "stable:FAILOVER"].includes(gateway.journal)) return null;
  if (gateway.auto_return === "1") return "gateway_auto_return_off";
  if (gateway.auto_return === "0" && gateway.adapter === "qualified" &&
      gateway.auto_ready === "yes") return "gateway_auto_return_on";
  return null;
}

function req(operation, extra) {
  return api.request(API, Object.assign({ operation }, extra || {}), {
    preventSuccess: true,
    preventError: true,
  });
}

function unwrap(value) {
  if (value && value.success === false) throw new Error(errMsg(value.data || value));
  if (value && value.success !== undefined && value.data !== undefined) return value.data;
  return value || {};
}

function errMsg(e) {
  if (!e) return "Falha ao executar a operação.";
  if (typeof e === "string") return e;
  const d = e.response && e.response.data;
  const candidates = [
    d && d.data && d.data.error,
    d && d.error,
    e.data && e.data.data && e.data.data.error,
    e.data && e.data.error,
    e.error,
    e.message,
    e.errorcode,
    e.errorCode,
  ];
  for (const value of candidates) if (typeof value === "string" && value) return value;
  return "Falha ao executar a operação.";
}

function ensureStyle() {
  if (document.getElementById(STYLE_ID)) return;
  const style = document.createElement("style");
  style.id = STYLE_ID;
  style.textContent = `
#${ROOT_ID}{position:fixed;inset:0;z-index:99999;background:#f4f6f7;overflow:auto;color:#243238;font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,Arial,sans-serif}
#${ROOT_ID} *{box-sizing:border-box}#${ROOT_ID} header{background:#fff;border-bottom:1px solid #dfe5e8;padding:18px 22px;position:sticky;top:0;z-index:2}
#${ROOT_ID} .ms-top{max-width:1080px;margin:auto;display:flex;justify-content:space-between;align-items:center;gap:12px}#${ROOT_ID} h1{font-size:22px;margin:0}#${ROOT_ID} .ms-muted{color:#6b797f;font-size:13px}
#${ROOT_ID} main{max-width:1080px;margin:22px auto;padding:0 18px}#${ROOT_ID} .ms-grid{display:grid;grid-template-columns:1.2fr .8fr;gap:18px}#${ROOT_ID} .ms-card{background:#fff;border:1px solid #dfe5e8;border-radius:11px;padding:18px;margin-bottom:18px}
#${ROOT_ID} .ms-warn{background:#fff8df;border-left:4px solid #d59500;padding:12px 14px;border-radius:7px;margin-bottom:18px}#${ROOT_ID} .ms-fields{display:grid;grid-template-columns:1fr 1fr;gap:14px}#${ROOT_ID} .ms-field{display:flex;flex-direction:column;gap:6px}#${ROOT_ID} .ms-full{grid-column:1/-1}
#${ROOT_ID} label{font-size:13px;font-weight:650}#${ROOT_ID} input[type=number],#${ROOT_ID} input[type=text],#${ROOT_ID} select{padding:10px;border:1px solid #cbd5d9;border-radius:7px;background:#fff}#${ROOT_ID} .ms-ports{display:flex;gap:8px;flex-wrap:wrap}#${ROOT_ID} .ms-chip{border:1px solid #cbd5d9;border-radius:7px;padding:8px 10px;font-size:13px}
#${ROOT_ID} .ms-actions{display:flex;gap:8px;flex-wrap:wrap;margin-top:18px}#${ROOT_ID} button{border:0;border-radius:7px;padding:10px 13px;font-weight:650;cursor:pointer}#${ROOT_ID} button:disabled{opacity:.45;cursor:not-allowed}#${ROOT_ID} .ms-primary{background:#1598a2;color:#fff}#${ROOT_ID} .ms-secondary{background:#e8eef0}#${ROOT_ID} .ms-warning{background:#d98612;color:#fff}#${ROOT_ID} .ms-danger{background:#b83d3d;color:#fff}
#${ROOT_ID} .ms-badge{display:inline-block;padding:5px 9px;border-radius:999px;font-size:12px;font-weight:700}#${ROOT_ID} .ms-on{background:#e3f7ed;color:#176a43}#${ROOT_ID} .ms-off{background:#edf1f3;color:#56646a}#${ROOT_ID} .ms-dirty{background:#fff1c7;color:#805900}#${ROOT_ID} .ms-toast{display:none;padding:11px 13px;border-radius:7px;margin-bottom:16px}#${ROOT_ID} .ms-toast.show{display:block}#${ROOT_ID} .ms-ok{background:#e5f7ed;color:#155f3e}#${ROOT_ID} .ms-err{background:#fdeaea;color:#8e2b2b}
#${ROOT_ID} table{width:100%;border-collapse:collapse;font-size:13px}#${ROOT_ID} th,#${ROOT_ID} td{padding:8px;border-bottom:1px solid #e7ecee;text-align:left}#${ROOT_ID} pre{background:#172026;color:#d8e4e8;padding:11px;border-radius:7px;white-space:pre-wrap;max-height:250px;overflow:auto;font-size:12px}#${ROOT_ID} .ms-advanced{margin-top:14px;display:grid;gap:9px}#${ROOT_ID} .ms-small{font-size:12px;color:#6b797f;white-space:pre-line}#${ROOT_ID} .ms-locked{display:none;margin-top:12px;padding:9px 11px;border-radius:7px;background:#edf1f3;color:#56646a;font-size:12px}#${ROOT_ID} .ms-locked.show{display:block}
@media(max-width:820px){#${ROOT_ID} .ms-grid,#${ROOT_ID} .ms-fields{grid-template-columns:1fr}#${ROOT_ID} .ms-full{grid-column:auto}}
`;
  document.head.appendChild(style);
}

function template() {
  return `
<header><div class="ms-top"><div><h1>Switch / VLAN</h1><div class="ms-muted">Archer AX53 · RTL8367S · Rede</div></div><button class="ms-secondary" data-act="close">Voltar</button></div></header>
<main>
<div data-role="toast" class="ms-toast"></div>
<div class="ms-warn"><strong>Salvar não altera o switch.</strong> <strong>Aplicar agora</strong> reprograma o RTL8367S; o perfil ativo também pode ser reaplicado no boot ou hotplug. No primeiro cutover, mantenha acesso por Wi-Fi ou por uma porta access. Não use o perfil gerenciado simultaneamente com IPTV/VLAN customizado da TP-Link.</div>
<div class="ms-card"><h2 style="font-size:17px;margin-top:0">Modo de operação</h2><div data-role="gateway-state" class="ms-small">Consultando política…</div><div data-role="wan-health" class="ms-small">Saúde WAN: não consultada. LED físico sob controle stock.</div><div class="ms-actions"><button type="button" class="ms-secondary" data-act="wan-health">Verificar saúde WAN</button></div><div class="ms-actions"><button type="button" class="ms-secondary" data-act="mode-stock">Roteador stock</button><button type="button" class="ms-primary" data-act="mode-managed">Switch gerenciado</button><button type="button" class="ms-warning" data-act="mode-auto" disabled>Failover automático</button></div><div class="ms-actions"><button type="button" class="ms-secondary" data-act="observe">Configurar observação</button><button type="button" class="ms-secondary" data-act="observe-off">Desativar monitor</button><button type="button" class="ms-secondary" data-act="auto-return">Retorno automático</button><button type="button" class="ms-secondary" data-act="manual-return">Retornar ao OpenWrt</button></div><p class="ms-small">Modo stock restaura apenas o layout L2; desative a observação antes de restaurar e confirme DHCP, gateway e NAT pelos menus nativos. Observação configura a política e solicita a inicialização do serviço; confirme o estado e a última amostra. A alternância automática exige plataforma homologada.</p></div><div class="ms-grid"><section>
<div class="ms-card"><div style="display:flex;justify-content:space-between;align-items:center;gap:10px"><h2 style="margin:0;font-size:17px">Perfil gerenciado</h2><span data-role="badge" class="ms-badge ms-off">Carregando…</span></div>
<form data-role="form" style="margin-top:16px"><div class="ms-fields">
<div class="ms-field"><label>VLAN WAN</label><input data-f="wan" type="number" min="1" max="4094" required></div>
<div class="ms-field"><label>VLAN LAN</label><input data-f="lan" type="number" min="1" max="4094" required></div>
<div class="ms-field"><label>Porta trunk</label><select data-f="trunk"><option value="1">LAN1</option><option value="2">LAN2</option><option value="3">LAN3</option><option value="4">LAN4</option></select></div>
<div class="ms-field ms-full"><label>Portas access LAN</label><div data-role="ports" class="ms-ports"></div><span class="ms-small">A porta trunk fica tagged; as portas selecionadas ficam untagged na VLAN LAN.</span></div></div>
<div class="ms-advanced"><label><input data-f="cpuLan" type="checkbox"> CPU na VLAN LAN <span class="ms-small">(mantém eth1.2 / br-lan / Wi-Fi; exige VLAN LAN 2)</span></label><label><input data-f="cpuWan" type="checkbox"> CPU na VLAN WAN <span class="ms-small">(normalmente desligado; exige VLAN WAN 4094)</span></label></div>
<div data-role="locked" class="ms-locked">O perfil está ativo. Desabilite/restaure stock antes de editar para evitar divergência entre estado persistente e tabela L2.</div>
<div class="ms-actions"><button class="ms-primary" type="submit" data-act="save">Salvar configuração</button><button class="ms-warning" type="button" data-act="apply">Aplicar agora</button><button class="ms-danger" type="button" data-act="rollback">Rollback stock</button><button class="ms-secondary" type="button" data-act="refresh">Atualizar estado</button></div></form></div>
<div class="ms-card"><h2 style="font-size:17px;margin-top:0">Topologia prevista pelo perfil</h2><table><thead><tr><th>Porta</th><th>Modo</th><th>Untagged/PVID</th><th>Tagged</th></tr></thead><tbody data-role="topology"></tbody></table></div>
<div class="ms-card"><h2 style="font-size:17px;margin-top:0">Rede de contingência</h2><p class="ms-small">Somente perfil persistente. Desative o monitor antes de editar. Confirme as reservas reais; salvar invalida a homologação anterior, não altera interfaces nem ativa DHCP.</p><div data-role="network-state" class="ms-small">Consultando perfil…</div><form data-role="network-form"><div class="ms-fields"><div class="ms-field"><label>IP WAN do AX53</label><input data-n="wan_ip" type="text" maxlength="15" placeholder="192.168.0.250" required disabled></div><div class="ms-field"><label>Prefixo WAN (CIDR)</label><input data-n="wan_prefix" type="text" maxlength="15" placeholder="24" required disabled></div><div class="ms-field"><label>Gateway upstream</label><input data-n="upstream_gateway" type="text" maxlength="15" placeholder="192.168.0.1" required disabled></div><div class="ms-field"><label>WAN primária observada (ou none)</label><input data-n="primary_wan_observed" type="text" maxlength="15" placeholder="192.168.0.21" required disabled></div><div class="ms-field"><label>DHCP principal — início</label><input data-n="primary_dhcp_start" type="text" maxlength="15" placeholder="172.24.0.100" required disabled></div><div class="ms-field"><label>DHCP principal — fim</label><input data-n="primary_dhcp_end" type="text" maxlength="15" placeholder="172.24.0.249" required disabled></div><div class="ms-field"><label>DHCP contingência — início</label><input data-n="dhcp_start" type="text" maxlength="15" placeholder="172.24.0.60" required disabled></div><div class="ms-field"><label>DHCP contingência — fim</label><input data-n="dhcp_end" type="text" maxlength="15" placeholder="172.24.0.89" required disabled></div><div class="ms-field"><label>DNS upstream 1</label><input data-n="dns1" type="text" maxlength="15" placeholder="1.1.1.1" required disabled></div><div class="ms-field"><label>DNS upstream 2</label><input data-n="dns2" type="text" maxlength="15" placeholder="8.8.8.8" required disabled></div><div class="ms-field"><label>DNS de compatibilidade</label><select data-n="legacy_dns_alias" disabled><option value="none">Desativado</option><option value="172.24.0.53">172.24.0.53 (somente após homologação)</option></select></div></div><div class="ms-actions"><button type="submit" data-act="network-save" class="ms-primary" disabled>Salvar perfil de contingência</button><button type="button" data-act="network-export" class="ms-secondary" disabled>Exibir perfil para OpenWrt</button></div></form><pre data-role="network-export" hidden></pre></div></section><aside><div class="ms-card"><h2 style="font-size:17px;margin-top:0">Estado persistente</h2><div data-role="summary" class="ms-small">Carregando…</div></div><div class="ms-card"><h2 style="font-size:17px;margin-top:0">Rede observada no Linux</h2><p class="ms-small">VLANs e bridges realmente presentes no kernel. Não comprova a tabela física do RTL8367S.</p><table><thead><tr><th>Interface</th><th>VID</th><th>Parent</th></tr></thead><tbody data-role="linux-vlans"></tbody></table><h3 style="font-size:14px">Bridges</h3><table><thead><tr><th>Bridge</th><th>Membro</th><th>Link</th></tr></thead><tbody data-role="linux-bridges"></tbody></table><h3 style="font-size:14px">Interfaces</h3><table><thead><tr><th>Interface</th><th>Estado</th></tr></thead><tbody data-role="linux-links"></tbody></table></div><div class="ms-card"><h2 style="font-size:17px;margin-top:0">Leitura física RTL8367S</h2><p data-role="driver-note" class="ms-small">Consulta sob demanda, amostra parcial; não é uma prova de isolamento.</p><button class="ms-secondary" type="button" data-act="physical">Consultar ASIC</button><div data-role="physical-result"></div><pre data-role="driver" hidden></pre></div></aside></div></main>`;
}

export function openManagedSwitch() {
  const existing = document.getElementById(ROOT_ID);
  if (existing) return existing.__managedSwitchRefresh && existing.__managedSwitchRefresh();

  ensureStyle();
  const root = document.createElement("div");
  root.id = ROOT_ID;
  root.innerHTML = template();
  document.body.appendChild(root);
  document.body.style.overflow = "hidden";

  const q = s => root.querySelector(s);
  const qa = s => Array.from(root.querySelectorAll(s));
  let state = null;
  let gateway = null;
  let networkProfile = null;
  let busy = false;
  let draftAccess = new Set(["2", "3", "4"]);
  let currentTrunk = "1";

  const f = {
    wan: q('[data-f="wan"]'), lan: q('[data-f="lan"]'), trunk: q('[data-f="trunk"]'),
    cpuLan: q('[data-f="cpuLan"]'), cpuWan: q('[data-f="cpuWan"]'),
  };

  function close() {
    document.body.style.overflow = "";
    root.remove();
  }
  function toast(msg, ok) {
    const el = q('[data-role="toast"]');
    el.textContent = msg;
    el.className = "ms-toast show " + (ok ? "ms-ok" : "ms-err");
  }
  function selectedAccess() { return [...draftAccess].filter(p => p !== f.trunk.value).sort(); }
  function draft() { return { wan_vid:String(f.wan.value), lan_vid:String(f.lan.value), trunk_port:String(f.trunk.value), access_ports:selectedAccess().join(" "), cpu_lan:f.cpuLan.checked?"1":"0", cpu_wan:f.cpuWan.checked?"1":"0" }; }
  function dirty() {
    if (!state) return false;
    const d = draft();
    return d.wan_vid!==String(state.wan_vid)||d.lan_vid!==String(state.lan_vid)||d.trunk_port!==String(state.trunk_port)||d.access_ports!==String(state.access_ports||"").trim()||d.cpu_lan!==String(Number(state.cpu_lan)||0)||d.cpu_wan!==String(Number(state.cpu_wan)||0);
  }
  function enabled() { return !!state && Number(state.enabled) === 1; }
  function pending() { return !!state && state.transition === "pending"; }
  function syncControls() {
    const on = enabled(), changed = dirty(), blocked = !state || pending();
    const policyBlocked = !gateway || ["auto","lab"].includes(gateway.mode) || !["none","stable:NORMAL"].includes(gateway.journal);
    [f.wan,f.lan,f.trunk,f.cpuLan,f.cpuWan].forEach(el => el.disabled = busy || on || blocked || policyBlocked);
    qa('[data-role="ports"] input').forEach(el => el.disabled = busy || on || blocked || policyBlocked || el.value === f.trunk.value);
    q('[data-act="physical"]').disabled = busy || !state || pending();
    q('[data-act="wan-health"]').disabled=busy || !gateway || pending();
    q('[data-act="refresh"]').disabled = busy;
    q('[data-act="save"]').disabled = busy || on || blocked || policyBlocked || !changed;
    q('[data-act="apply"]').disabled = busy || blocked || changed || policyBlocked;
    q('[data-act="rollback"]').disabled = busy || !state || policyBlocked || gateway.mode === "observe";
    q('[data-role="locked"]').className = "ms-locked" + (on ? " show" : "");

    q('[data-act="mode-stock"]').disabled = busy || !state || policyBlocked || gateway.mode === "observe";
    q('[data-act="mode-managed"]').disabled = busy || blocked || changed || policyBlocked;
    q('[data-act="observe"]').disabled = busy || blocked || !on || policyBlocked || (gateway.mode === "observe" && gateway.running==="yes");
    q('[data-act="mode-auto"]').disabled = busy || blocked || !on || !gateway || gateway.adapter !== "qualified" || gateway.auto_ready !== "yes" || !["none","stable:NORMAL"].includes(gateway.journal) || (gateway.mode === "auto" && gateway.running === "yes");
    q('[data-act="observe-off"]').disabled = busy || !gateway || (!["observe","lab","auto"].includes(gateway.mode) && gateway.running !== "yes") || !["none","stable:NORMAL"].includes(gateway.journal);
    q('[data-act="auto-return"]').disabled = !getAutoReturnOperation(gateway, busy);
    q('[data-act="auto-return"]').textContent = gateway && gateway.auto_return==="1" ? "Desativar retorno automático" : "Ativar retorno automático";
    q('[data-act="manual-return"]').disabled = busy || !gateway || gateway.mode !== "auto" || gateway.phase !== "RECOVERY" || gateway.probe !== "ready" || gateway.freshness !== "recent" || gateway.adapter !== "qualified" || gateway.auto_ready !== "yes" || !(gateway.journal === "stable:FAILOVER" || (gateway.journal === "pending:takeover" && gateway.dhcp_state === "held"));
    q('[data-act="apply"]').disabled = busy || blocked || changed || policyBlocked;
    q('[data-act="rollback"]').disabled = busy || !state || policyBlocked || gateway.mode === "observe";
    const networkLocked = busy || !networkProfile || !gateway || gateway.mode !== "disabled" || !["none","stable:NORMAL"].includes(gateway.journal) || gateway.running !== "no" || pending();
    qa("[data-n]").forEach(el => el.disabled=networkLocked);
    q('[data-act="network-save"]').disabled=networkLocked;
    q('[data-act="network-export"]').disabled=busy || !networkProfile || networkProfile.configured!=="yes";
    const badge = q('[data-role="badge"]');
    if (!state || pending()) { badge.textContent=state?"Transição pendente":"Estado não verificado"; badge.className="ms-badge ms-dirty"; }
    else if (state.transition==="deferred") { badge.textContent="Reaplicação necessária"; badge.className="ms-badge ms-dirty"; }
    else if (changed && !on) { badge.textContent="Alterações não salvas"; badge.className="ms-badge ms-dirty"; }
    else { badge.textContent=on?"Perfil habilitado (configuração)":"Perfil desabilitado"; badge.className="ms-badge "+(on?"ms-on":"ms-off"); }
  }
  function renderPorts() {
    const trunk = f.trunk.value;
    draftAccess.delete(trunk);
    const box=q('[data-role="ports"]'); box.innerHTML="";
    ["1","2","3","4"].forEach(p=>{const l=document.createElement("label");l.className="ms-chip";const i=document.createElement("input");i.type="checkbox";i.value=p;i.checked=p!==trunk&&draftAccess.has(p);i.onchange=()=>{i.checked?draftAccess.add(p):draftAccess.delete(p);renderTopology();syncControls()};l.append(i,document.createTextNode(" LAN"+p));box.appendChild(l)});
    renderTopology(); syncControls();
  }
  function renderTopology() {
    const wan=f.wan.value||"—",lan=f.lan.value||"—",trunk=f.trunk.value,access=selectedAccess(),rows=[["WAN","Access",wan,"—"]];
    ["1","2","3","4"].forEach(p=>{if(p===trunk)rows.push(["LAN"+p,"Trunk",lan+" (PVID)",lan+", "+wan]);else if(access.includes(p))rows.push(["LAN"+p,"Access",lan,"—"]);else rows.push(["LAN"+p,"Sem membro","—","—"])});
    const tagged=[];if(f.cpuLan.checked)tagged.push(lan);if(f.cpuWan.checked)tagged.push(wan);rows.push(["CPU / 16","CPU","—",tagged.join(", ")||"—"]);
    const tbody=q('[data-role="topology"]');
    tbody.textContent="";
    for (const row of rows) {
      const tr=document.createElement("tr");
      for (const value of row) {
        const td=document.createElement("td"); td.textContent=String(value); tr.appendChild(td);
      }
      tbody.appendChild(tr);
    }
  }
  function validate() {
    const wan=Number(f.wan.value),lan=Number(f.lan.value),access=selectedAccess();
    if(!Number.isInteger(wan)||wan<1||wan>4094)return "VLAN WAN deve estar entre 1 e 4094";
    if(!Number.isInteger(lan)||lan<1||lan>4094)return "VLAN LAN deve estar entre 1 e 4094";
    if(wan===lan)return "VLAN WAN e VLAN LAN devem ser diferentes";
    if(!access.length)return "Selecione ao menos uma porta access";
    if(f.cpuLan.checked&&lan!==2)return "Com CPU na LAN habilitada, a VLAN LAN deve permanecer 2";
    if(f.cpuWan.checked&&wan!==4094)return "Com CPU na WAN habilitada, a VLAN WAN deve permanecer 4094";
    return "";
  }
  function clearPhysical() {
    q('[data-role="physical-result"]').textContent="";
    q('[data-role="driver-note"]').textContent="Consulta sob demanda, amostra parcial; não é uma prova de isolamento.";
  }
  async function readPhysical() {
    if(busy||!state)return;
    busy=true;syncControls();clearPhysical();
    const target=q('[data-role="physical-result"]');
    target.textContent="Consultando RTL8367S…";
    try {
      const r=unwrap(await req("physical"));
      if(!r||r.scope!=="sampled"||!Array.isArray(r.vlans)||!Array.isArray(r.ports))throw new Error("Leitura física incompleta ou indisponível.");
      target.textContent="";
      const portName=p=>p===0?"WAN":p>=1&&p<=4?"LAN"+p:p===16?"CPU 16":p===17?"Interna 17":"Porta "+p;
      const names=mask=>Array.from({length:32},(_,p)=>p).filter(p=>Math.floor(mask/2**p)%2>=1).map(portName).join(", ")||"—";
      const table=(head,rows)=>{
        const t=document.createElement("table"), h=document.createElement("thead"), hr=document.createElement("tr"), b=document.createElement("tbody");
        for(const v of head){const c=document.createElement("th");c.textContent=v;hr.appendChild(c);}
        h.appendChild(hr);t.appendChild(h);
        for(const row of rows){const tr=document.createElement("tr");for(const v of row){const c=document.createElement("td");c.textContent=String(v);tr.appendChild(c);}b.appendChild(tr);}
        t.appendChild(b);target.appendChild(t);
      };
      table(["VID","Membros","Untagged"],r.vlans.map(x=>[x.vid,names(x.members),names(x.untag)]));
      table(["Porta","PVID","Prioridade","Tipo bruto"],r.ports.map(x=>[portName(x.port),x.pvid,x.priority,x.ptype]));
      if(r.ingress_register!==1961||!Number.isInteger(r.ingress_raw)||r.ingress_raw<0||r.ingress_raw>65535||r.qualification!=="incomplete")throw new Error("Registro ASIC inválido.");
      table(["Registro ASIC","Valor bruto"],[["0x07a9","0x"+r.ingress_raw.toString(16)]]);
      const shared=r.vlans.filter(x=>x.members%2>=1 && Array.from({length:4},(_,p)=>p+1).some(p=>Math.floor(x.members/2**p)%2>=1 && p!==Number(state.trunk_port)));
      const warning=document.createElement("p");warning.className="ms-small";
      warning.textContent=shared.length?"Atenção: WAN e portas LAN não-trunk compartilham VID(s) "+shared.map(x=>x.vid).join(", ")+". Investigar isolamento; não comprova vazamento.":"Nenhuma WAN/LAN access compartilhada nos VIDs consultados.";
      target.appendChild(warning);
      q('[data-role="driver-note"]').textContent="Amostra física lida duas vezes sob a trava do switch. Correlação pelo log: melhor esforço; registro de ingresso bruto; mapeamento físico, inventário completo e isolamento ainda não comprovados.";
    } catch(e){target.textContent="Leitura física indisponível: "+errMsg(e);}
    finally{busy=false;syncControls();}
  }
  function fill(value) {
    const d=unwrap(value);
    if(!d || d.wan_vid===undefined || d.lan_vid===undefined || d.trunk_port===undefined || !["idle","pending","deferred"].includes(d.transition)) throw new Error("Resposta de status incompleta do roteador.");
    clearPhysical(); state=d; f.wan.value=d.wan_vid; f.lan.value=d.lan_vid; currentTrunk=String(d.trunk_port); f.trunk.value=currentTrunk;
    draftAccess=new Set(String(d.access_ports||"").split(/\s+/).filter(Boolean)); draftAccess.delete(currentTrunk);
    f.cpuLan.checked=Number(d.cpu_lan)===1; f.cpuWan.checked=Number(d.cpu_wan)===1;
    q('[data-role="summary"]').textContent="Perfil: "+(d.profile||"—")+"\nConfig: "+(d.config||"—")+"\nTrunk: LAN"+d.trunk_port+"\nAccess: "+(d.access_ports||"—")+"\nCPU LAN: "+(Number(d.cpu_lan)===1?"sim":"não")+"\nCPU WAN: "+(Number(d.cpu_wan)===1?"sim":"não");
    const array = value => Array.isArray(value) ? value : [];
    const links = array(d.linux_links);
    const states = new Map(links.map(x=>[x.iface,x.state]));
    function rows(role, values, cols) {
      const body=q('[data-role="'+role+'"]'); body.textContent="";
      for (const valuesRow of values) {
        const tr=document.createElement("tr");
        for (const value of valuesRow) { const td=document.createElement("td"); td.textContent=String(value??"—"); tr.appendChild(td); }
        body.appendChild(tr);
      }
      if(!values.length){const tr=document.createElement("tr");const td=document.createElement("td");td.colSpan=cols;td.textContent="Sem dados disponíveis";tr.appendChild(td);body.appendChild(tr);}
    }
    rows("linux-vlans",array(d.linux_vlans).map(x=>[x.iface,x.vid,x.parent]),3);
    rows("linux-bridges",array(d.linux_bridges).map(x=>[x.bridge,x.iface,states.get(x.iface)]),3);
    rows("linux-links",links.map(x=>[x.iface,x.state]),2);
    const raw=[d.driver_vlan&&"VLAN:\n"+d.driver_vlan,d.driver_port&&"Portas:\n"+d.driver_port].filter(Boolean).join("\n\n");
    q('[data-role="driver"]').textContent=raw;
    q('[data-role="driver"]').hidden=!raw;
    renderPorts();
  }
  async function readGateway(operation="gateway_status") {
    gateway=null;
    q('[data-role="wan-health"]').textContent="Saúde WAN: não consultada. LED físico sob controle stock.";
    const el=q('[data-role="gateway-state"]');
    try {
      const data=unwrap(await req(operation));
      if (!data || !["disabled","observe","lab","auto"].includes(data.mode) || !data.phase) throw new Error("Política indisponível");
      gateway=data;
      const dhcpLabel = data.dhcp_state ? " | DHCP: " + (data.dhcp_state === "held" ? "retido pós-reboot (L3/DNS ativo)" : data.dhcp_state) : "";
      const probeDuration = Number.isInteger(data.probe_duration_ms) ? data.probe_duration_ms + " ms" : "não disponível";
      const monitorPolicy = Number.isInteger(data.monitor_interval_s) ?
        " | Cadência/amostras: " + (data.monitor_interval_s === 1 ? "500ms / 100ms sob suspeita" : data.monitor_interval_s + "s") + " / " + data.failure_threshold + " falhas / " +
          data.recovery_threshold + " recuperação" + (data.suspect_elapsed_ms ? " | Suspeita: " + data.suspect_elapsed_ms + " ms" : "") : "";
      el.textContent="Política: "+data.mode+" | Estado registrado: "+data.phase+" | Adaptador: "+data.adapter+
        " | Monitor: "+(data.running==="yes"?"em execução":"parado/não confirmado")+" | Sonda: "+(data.probe==="ready"?"pronto para teste WAN isolado (Internet não confirmada)":data.probe)+" ("+probeDuration+") | Amostra: "+data.freshness+monitorPolicy+" | Auto: "+data.auto_ready+" | Journal: "+data.journal+dhcpLabel;
    } catch(e) {
      el.textContent="Política não verificada: "+errMsg(e);
      throw e;
    }
  }
  async function readWanHealth() {
    if(busy || !gateway || pending()) return;
    const el=q('[data-role="wan-health"]');
    el.textContent="Saúde WAN: consultando…";
    busy=true;syncControls();
    try {
      const data=unwrap(await req("gateway_wan_indicator"));
      if(!data || data.physical_led!=="stock" || !["green","orange","unknown"].includes(data.indicator)) throw new Error("Resposta inválida");
      const status={green:"saudável (sonda qualificada)",orange:"falha de upstream detectada",unknown:"não comprovada"};
      el.textContent="Saúde WAN na última consulta: "+status[data.indicator]+". LED físico sob controle stock.";
    } catch(e) { el.textContent="Saúde WAN: não comprovada. LED físico sob controle stock."; }
    finally { busy=false;syncControls(); }
  }
  async function gatewayPolicy(operation) {
    if (busy) return;
    clearPhysical();busy=true;syncControls();
    try {
      await readGateway(operation);
      if (operation==="gateway_manual_return" && gateway && (gateway.journal==="stable:FAILOVER" || (gateway.journal==="pending:takeover" && gateway.dhcp_state==="held")))
        toast("Retorno não concluído; contingência AX53 restaurada.",false);
      else toast("Operação confirmada; confira o estado e o journal.",true);
    }
    catch(e){ toast(errMsg(e),false); await readGateway("gateway_status").catch(() => {}); }
    finally { busy=false;syncControls(); }
  }
  async function readNetwork() {
    networkProfile=null;
    const el=q('[data-role="network-state"]');
    q('[data-role="network-export"]').hidden=true;
    try {
      const data=unwrap(await req("gateway_network"));
      if (!data || !["yes","no"].includes(data.configured)) throw new Error("Perfil indisponível");
      networkProfile=data;
      qa("[data-n]").forEach(input=>{input.value=data[input.dataset.n] || (input.dataset.n==="legacy_dns_alias"?"none":"");});
      el.textContent=data.configured==="yes"?"Perfil salvo no AX53 (o OpenWrt descobre sua própria WAN automaticamente).":"Sem perfil salvo. Preencha os valores reservados (ou dhcp para WAN dinâmica).";
    } catch(e) { el.textContent="Perfil não verificado: "+errMsg(e); }
  }
  async function saveNetwork(e) {
    e.preventDefault();
    if(busy || !networkProfile || !gateway || gateway.mode!=="disabled" || gateway.running!=="no" || pending() || !["none","stable:NORMAL"].includes(gateway.journal)) return;
    if(!confirm("Salvar somente o perfil? A homologação anterior será invalidada e o failover permanecerá desligado.")) return;
    const payload={revision:networkProfile.revision};qa("[data-n]").forEach(input=>{payload[input.dataset.n]=input.value.trim();});
    busy=true;syncControls();
    try {
      const data=unwrap(await req("gateway_network_save",payload));
      if(data.configured!=="yes") throw new Error("Salvamento não confirmado");
      await readNetwork();await readGateway();toast("Perfil salvo sem alterar a rede.",true);
    } catch(e){toast(errMsg(e),false);}
    finally {busy=false;syncControls();}
  }
  async function refresh() {
    if (busy) return;
    clearPhysical();busy=true;syncControls();
    try { fill(await req("status")); await readGateway(); await readNetwork(); }
    catch(e){ state=null; toast(errMsg(e),false); }
    finally { busy=false;syncControls(); }
  }
  async function action(operation, payload, success) {
    if (busy) return false;
    clearPhysical();busy=true;syncControls();
    try { fill(await req(operation,payload)); await readGateway(); toast(success,true); return true; }
    catch(e){ state=null; toast(errMsg(e),false); return false; }
    finally { busy=false;syncControls(); }
  }

  q('[data-role="network-form"]').onsubmit=saveNetwork;
  q('[data-act="network-export"]').onclick=()=>{
    if(!networkProfile || networkProfile.configured!=="yes") return;
    const el=q('[data-role="network-export"]');
    el.textContent=qa("[data-n]").map(input=>input.dataset.n+"="+networkProfile[input.dataset.n]).join("\n")+"\n";
    el.hidden=!el.hidden;
  };
  q('[data-act="close"]').onclick=close;
  q('[data-act="refresh"]').onclick=refresh;
  q('[data-act="physical"]').onclick=readPhysical;
  q('[data-act="wan-health"]').onclick=readWanHealth;
  f.trunk.onchange=()=>{const next=f.trunk.value;if(currentTrunk&&currentTrunk!==next)draftAccess.add(currentTrunk);draftAccess.delete(next);currentTrunk=next;renderPorts()};
  [f.wan,f.lan,f.cpuLan,f.cpuWan].forEach(el=>el.oninput=()=>{renderTopology();syncControls()});
  q('[data-role="form"]').onsubmit=e=>{e.preventDefault();if(!gateway || ["auto","lab"].includes(gateway.mode) || !["none","stable:NORMAL"].includes(gateway.journal) || pending())return toast("Política bloqueia edição.",false);if(enabled())return toast("Desabilite/restaure stock antes de editar.",false);const error=validate();if(error)return toast(error,false);action("save",draft(),"Configuração salva; switch físico não foi alterado.")};
  q('[data-act="apply"]').onclick=async()=>{if(!state)return;if(dirty())return toast("Salve as alterações antes de aplicar.",false);if(!confirm("Isso reprograma o RTL8367S imediatamente. Confirme que o Proxmox está preparado, IPTV/VLAN custom está desabilitado e sua sessão não está na porta trunk. Aplicar agora?"))return;await action("apply",{},"Aplicação solicitada; confira a tabela VLAN física.")};
  q('[data-act="rollback"]').onclick=()=>{if(confirm("Executar rollback para o pipeline/layout stock e desabilitar o perfil gerenciado?"))action("rollback",{},"Rollback solicitado; perfil gerenciado desabilitado.")};
  q('[data-act="mode-stock"]').onclick=()=>q('[data-act="rollback"]').click();
  q('[data-act="mode-managed"]').onclick=()=>q('[data-act="apply"]').click();
  q('[data-act="mode-auto"]').onclick=()=>{if(confirm("Ativar failover automático previamente homologado? O AX53 poderá assumir o gateway."))gatewayPolicy("gateway_auto")};
  q('[data-act="auto-return"]').onclick=()=>{const operation=getAutoReturnOperation(gateway,busy);if(operation && confirm("Alterar política de retorno automático?"))gatewayPolicy(operation)};
  q('[data-act="manual-return"]').onclick=()=>{if(confirm("Retornar ao OpenWrt após verificar a recuperação?"))gatewayPolicy("gateway_manual_return")};
  q('[data-act="observe"]').onclick=()=>gatewayPolicy("gateway_observe");
  q('[data-act="observe-off"]').onclick=()=>gatewayPolicy("gateway_disabled");
  root.__managedSwitchRefresh=refresh;
  refresh();
  return root;
}

export default { openManagedSwitch };
