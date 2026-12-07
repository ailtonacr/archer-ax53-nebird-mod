# AX53 — Handoff de implementação e homologação do failover

## Decisão vigente — fases do Build6 (06/12/2026)

Operador aprovou separar geração do candidato, instalação em bancada e produção. Esta decisão substitui exclusivamente a exigência histórica de fechar todos os A/B antes de gerar a imagem. Nenhum critério físico foi dispensado ou declarado aprovado.

- `python3 scripts/check-build-gate.py CHECKLIST.md --phase build`: exige implementação, timeout qualificado, evidência de software e documentação. O preparador congela A28/B06 durante C01; a receita de firmware executa test-md5-fix e test-firmware e valida insumos. A07/A10–A13/A15/A17/B04 permanecem em aberto para qualificação.
- `--phase install`: exige A28/B06, C01/C02 e B03 (recuperação independente), mais autorização específica e bancada isolada. Candidato desarmado por padrão. Nunca instalar automaticamente.
- `--phase production`: exige todos os A–D concluídos com evidência, inclusive B04 e D07.
- Não executar o roteiro staged OpenWrt como está: `uci import` sem merge pode substituir configuração; exigir aplicação aditiva validada, backup e rollback; usar contexto de bancada separado de hash de imagem final quando necessário. A17 permanece aberto. Não tocar a rede ativa.
- A14 já comprovado em ARMv7 real (recibo verificado). Nenhum firmware instalado ou produzido por esta alteração documental.


Atualizado: 2026-12-06. Este documento é o ponto de entrada da retomada; o tracker de aceite continua sendo [CHECKLIST.md](../CHECKLIST.md) e os detalhes técnicos/evidências estão em [GATEWAY-FAILOVER.md](GATEWAY-FAILOVER.md).

## 1. Checkout e contexto

- Repositório: ailtonacr/archer-ax53-nebird-mod.
- Branch: feat/managed-switch-router-on-a-stick.
- Diretório Ubuntu: ~/projects/router_turbo/archer-ax53-nebird-mod.
- Implementação: `d1b231b`, `dc94f44`, `157a02e`, `dcfbd16`, `75bd880`, `07339c7` (auditoria integral das quatro frentes concluída em 2026-12-06; zero pendências de software resolvíveis). A14 continua bloqueado externamente sem artefato ARM autorizado.
- Conferir branch, HEAD, status, upstream e alterações existentes; não descartar trabalho de terceiros.
- Ler AGENTS.md, CHECKLIST.md, docs/GATEWAY-FAILOVER.md, docs/MANAGED-SWITCH.md e o checkpoint canônico no Obsidian: Infraestrutura/Homelab/Redes/01-visao-geral.md → Checkpoint consolidado de retomada — 2026-12-06. Consultar também Redes/02-topologia.md, Redes/03-inventario.md, Redes/validacoes.md e Runbooks/recuperacao.md.
- Não atualizar Notion. Não gravar segredos. Continuidade documental exclusivamente no Obsidian, além dos artefatos de engenharia do Git.

## 2. Arquitetura e estado real

AX53 Build2 (base stock 1.7.1) continua em produção como switch/AP L2, gestão 172.24.0.2. OpenWrt VM103 é gateway principal 172.24.0.1, NAT/DHCP/firewall. LAN1 do AX53 é trunk para Proxmox, VID4094 WAN e VID2 LAN; LAN2–4 e Wi-Fi são acesso LAN. LAN ativa 172.24.0.0/24. AX53 não é peer NetBird ativo. O acesso SSH do AX53 foi confirmado, mas o caminho via VM100 depende do Proxmox e não prova recuperação independente. Build5 é histórico, não instalado.

Objetivo: contingência L3 no AX53 quando o gateway principal falhar, retorno seguro sem split-brain, canal de controle autenticado e isolamento WAN/LAN. Preservar o comportamento stock quando desarmado.

## 3. O que já está implementado

- Máquina de estados, histerese, fencing, takeover/failback, compensações e recuperação de transações.
- L3 de contingência parametrizável, DNS/DHCP/NAT/firewall, GF2 autenticado, UI stock e integração LED candidata.
- Coletor diagnóstico de 4094 VIDs, sete portas e dois registradores; classificador estrito de dez estados; não constitui autoridade produtiva.
- Motor reversível VID1, journal de intenção, propriedade persistente do ASIC e integração CLI/dispatcher, proteção contra resets stock guardados.
- Recuperação NORMAL explícita: baseline stock-managed exato ou primary preservado, com rebind sem setters.
- `rtl-ownership` implementado para admissão operacional live; guards cobrem os escritores shell source-known, mas ainda não provam binários proprietários/bypass root. Reset fallback explícito agora exige full audit, journal e sequência de fencing antes de L3.
- Novo backend `rtl-ownership` para aquisição operacional, guards adicionais em utilitários stock e fluxo explícito de fallback após reset do ASIC; implementação não equivale à prova física dos writers/recovery.
- Receitas, empacotamento, validação de artefato e contrato de timeout; o binário ARM qualificado ainda não existe.
- `make test` consolidado sobre `git archive HEAD` na toolchain Docker offline (`ax53-recovery-toolchain:562548a`, `--network=none`) passou integralmente (RC0): `~/projects/router_turbo/ax53-final-sw-validation.l3Q6IV/test.log` e `exit-code=0`.
- Correções finais desta rodada (`dc94f44`, `157a02e`, `dcfbd16`, `75bd880`, `07339c7`): varredura de temporários órfãos do journal em `transaction-profile.sh`, `gf_lock_state` em subshell com `set +f` para `ax53-switch`, cleanup de lease recém-criado em `vendor-guard.sh`, validações `! -L`/limpeza de `$tmp` em `ax53-switch`, limite `<=4` dígitos em `managed-switch/rtl-readback`, ramo `restore-fallback)` movido para `vid1_maintenance_gate` e checks de freeze/monitor em `control_maintenance_gate` (`board-qualification`), `gf_hex_eq` em tempo constante no cliente/handler GF2, espera por remoção de `monitor-active` em `init.d/gateway-failover stop`, recuperação de UI em `ManagedSwitchPage-AX.js` (`observe-off` e `gatewayPolicy` `catch`), cobertura adicional de lint/testes no `Makefile` e `bash` em `test-rtl-ownership.sh`.
- Nota operacional: `set-disabled` e `set-observe` são intencionalmente recusados enquanto o gateway estiver em `FALLBACK` (`verified_normal` e journal `stable:NORMAL`/ausente exigidos); executar `manual-return` (ou `recover-isolated`/`recover-primary`) antes de desarmar para não deixar recursos L3 órfãos.
- Qualificação operacional e pendências restantes: ver [BENCH-QUALIFICATION-RUNBOOK.md](BENCH-QUALIFICATION-RUNBOOK.md) para a classificação completa dos 25 gates A/B abertos, dependência circular identificada entre `A21`/`A24`/`A25`/`A26` (pós-boot) e `C01` (gate), perfil candidato `A18` validado offline (`gf_network_context=6decc8138c87c554ac37f801126ff58cf5eb8efb314f3965d7a158093827a6a6`), inventário local de inputs `A28` (`stock.bin`, `ax53_recovery.pub`, Docker `sha256:70eeb9ac...`) e roteiro agrupado de recovery (`B03`), bancada (`B04`), build (`C01`–`C02`) e homologação (`D01`–`D07`).
- Auditoria SSH somente leitura no AX53 Build 2 (`~/projects/router_turbo/ax53-live-ssh-audit.vq73PS/`): kernel `4.4.60` `armv7l`, `qca-ssdk.ko` (`f7f8c296...`), `MemTotal 198044 kB` / `MemAvailable 79120 kB`, `/proc/net/vlan/config` sem `VID 99`, tabelas `203`/`204` vazias, `192.168.250.0/30` sem colisão observada, readback 7-VID (`1–5, 99, 4094`) concluído em **2.22s** (`2.38s` wall, classificado `stock`, `VID 99 = 0 0`), `timeout` confirmado **ausente** no Build 2, e descoberta de `nf_sc` carregado por `/etc/rc.d/S90nf-shortcut` corrigida em `d44d304`.
- Kits operacionais prontos fora do Git: Recovery Kit (`~/projects/router_turbo/ax53-recovery-kit/` com `stock.bin`, `ax53_recovery.pub`, `ax53-build2-config-backup.tar.gz`, `RECOVERY-README.txt`, `SHA256SUMS`) e VLAN 99 Staging Kit (`~/projects/router_turbo/ax53-vlan99-staging-kit/` com `board.conf.template`, `platform.conf.candidate`, `openwrt-rootfs/` e fragmentos UCI `access`/`trunk`).
- Proposta de eliminação da dependência circular (`A16`, `A19`–`A26` pós-flash → `D01`–`D06`, aplicada e aprovada pelo operador; mais fechamento de `A18` deixando 15 gates pré-build abertos): ver [CHECKLIST-REORG-PROPOSAL.md](CHECKLIST-REORG-PROPOSAL.md).
- Qualificação ARMv7 real no AX53 (`~/projects/router_turbo/ax53-live-arm-gf2.VFmJnl/arm-gf2.log` RC0): validados diretamente em BusyBox 1.19.4 `armv7l` (`4.4.60`) `gf_hmac_selftest`, `gf_health_nonce`, `gf_hex_eq`, troca GF2 nos 4 estados (`gf_owrt_health_handle` + `gf_health_reply` + rejeições 403), 14 casos `gf_l3_load` via AWK ARMv7, operações atômicas e `/usr/bin/flock`.
- Correção OpenWrt BusyBox `ip` sem `-d` (`f2454e4`): `gf_owrt_link_check()` em `openwrt/gateway-failover/control-runtime.sh` faz fallback seguro para `ip link` + `/proc/net/vlan/config` + `/sys/class/net/<dev>/master` (`test-openwrt-control-runtime.sh`, `test-gateway-health-cgi.sh`, `test-gateway-control.sh` RC0). Kit VLAN 99 (`~/projects/router_turbo/ax53-vlan99-staging-kit/`) reestagiado com `OPENWRT-PROXMOX-APPLY.txt` (`SHA256SUMS` OK).

## 4. Backlog de implementação — prioridades e aceite

| Item | Trabalho restante | Critério de aceite |
| --- | --- | --- |
| A07/A10 | Decisão posterior: sete VIDs no caminho operacional; full inventory só auditoria/boot/reset explícito. `rtl-ownership` agora implementa admissão live com lock ancestral, policy/journal/freeze, leases, boot/profile recheck e collector fixo; operacional continua 1–10s. | Baseline/invariância de VIDs omitidos, completeza de writer guards, isolamento e deadline reais ainda exigem validação independente. Não promover amostra ou testes sintéticos. |
| A11/A16 | Revisar integração real de migração VID1, ownership e lifecycle do controle; corrigir inconsistências identificadas por testes legítimos. | Instalação, remoção, rollback e retomada sem alterar objetos não planejados; isolamento físico e FIB comprovados na bancada autorizada. |
| A12/A21 | Guards estendidos aos direct helpers `giga_lite`, `jumbo_frame`, switch link/portset, flow-control e serviço `phyport`; backend verifica leases live e condições antes/depois da aquisição. | Restam writers binários/descendentes e bypass root não cobertos; validar inventário completo e exclusão física em bancada. Native flock/leases não bastam por si só. |
| A13/A14/A15 | A receita timeout e o contrato permanecem; nenhum artefato ARM estático compatível/prebuilt existe nos inputs locais e o cross-build anterior foi bloqueado. Não contornar; somente artefato oficial confiável autorizado pode fechar A14. | Artefato confiável ARM com proveniência/licença/receipt e execução real de deadline/TERM/KILL/descendentes/status; compatibilidade peer/ARM. |
| A24 | Reset fallback explícito implementado: full audit fora do hot path, states exatos, intent VID1 resumível, fence LAN/WAN, WAN local, control Linux e L3/DHCP na ordem. Unknown/failed state conserva pending e bloqueia. | Ainda não executar em hardware: recovery LAN2–4/backup, writer ownership e VLAN1/teste de tráfego precisam homologação; current suite só verifica sequenciamento com fixtures. |
| A18/A19/A20/A22–A26 | Revisar pendências de perfil, reservas, serviços, health, UI, LED e recuperação segundo CHECKLIST.md. | Critérios de aceite originais de cada item, evidências reais quando exigidas. |
| A28/B01–B06 | Consolidar reprodutibilidade, cobertura, revisão, recovery e bancada. | Todos os gates A/B realmente Concluído; preparar contexto congelado apenas então. |

Pontos de código: mods/020-managed-switch-files/usr/lib/gateway-failover/{rtl-readback,rtl-readback.awk,vid1-transition.sh,qualified-platform,board-qualification,vendor-guard.sh,transition.sh,transaction-profile.sh,commission-profile.sh}; usr/sbin/ax53-failover e ax53-switch na mesma camada; scripts/test-vid1-platform.sh, scripts/collect-rtl-vlan-batch.sh, scripts/rtl-snapshot.awk e scripts/test-timeout-contract.sh.

## 5. Bloqueios e limites de autorização

- O executor anterior recusou tentativas de análise adicional do driver e cross-build ARM. A razão técnica específica não foi fornecida. Não presumir erro de SSH, Linux ou hardware, nem usar outro agente, ferramenta ou forma de chamada para contornar uma restrição de segurança. Registrar o bloqueio e procurar uma alternativa suportada e autorizada, como documentação oficial, interfaces mantidas pelo fabricante ou artefatos confiáveis já disponíveis. Não repetir ações bloqueadas por meio indireto. Nesta retomada, não havia timeout ARM estático qualificado/prebuilt nos inputs preservados; nenhuma tentativa de cross-build ou alternativa indireta foi feita.
- Não administrar OpenWrt/Proxmox, direta ou indiretamente, no escopo vigente. AX53 ativo somente leitura dentro da autorização existente.
- Não executar mutações físicas, flash, unload, alteração de VLAN/trunk/DHCP/WAN, MTD/UBI ou partições NAND sem recovery independente comprovado, backup, bancada isolada e autorização específica. Preservar MIBIB stock.
- Não marcar gate como concluído com mocks. Não substituir reader por sucesso fixo, flag, marcador, cache, saída esperada ou diagnóstico temporal. Não relaxar deadlines nem guards.
- Não criar/modificar GitHub Actions ou tags; não alterar main. Sem builds intermediários do firmware.

## 6. Execução e entrega

Trabalhar no código e testes independentes do hardware em ordem de dependência. Aproveitar a toolchain offline existente (ax53-recovery-toolchain:562548a) para make test em cópia descartável; preservar logs e códigos de saída. Fazer revisão integrada, corrigir falhas, evitar rodadas redundantes de fixtures e não reimplementar subsistemas concluídos sem necessidade. Usar commits pequenos e rastreáveis na branch atual; verificar push e checkout limpo.

Para cada item: registrar alteração efetiva, evidência, critério atendido ou pendente, risco e rollback. Atualizar CHECKLIST.md, docs/GATEWAY-FAILOVER.md e checkpoint existente no Obsidian. Separar implementação de homologação.

A/B são pré-condições do build final C; D é homologação da imagem. Não executar make firmware antes de todos A/B Concluído, não gerar candidato intermediário, não instalar automaticamente. Se D encontrar defeito, reabrir A/B correspondente. Estado de base: 43 itens, 9 concluídos, 22 parciais, 12 pendentes, 25 gates A/B abertos. Não afirmar conclusão integral enquanto qualquer critério permanecer aberto. Ao encontrar pré-condição externa ou restrição de segurança, registrar o stop point real, continuar tarefas independentes permitidas e entregar os bloqueios restantes sem inventar validação.


## Decisão posterior — 2026-12-06: revisão de A10

Correção posterior no código de A12/A24: o backend deve ler todos os cinco campos da política real e o dispatcher de recuperação deve carregar board/L3 antes de chamar os gates sem preflight. Ambos os defeitos foram corrigidos com testes direcionados, não homologação física. Ver `docs/GATEWAY-FAILOVER.md` e o checklist.

O operador substituiu a exigência de inventário completo a cada verificação por readback operacional de sete VIDs (1–5, controle, 4094), sete portas/PVID/prioridades/ptype e registradores ingress/accept. Inventário full apenas para homologação, auditoria de boot e sob demanda. Coletor e classificador dos dois escopos implementados; diagnose-vid1-state usa o caminho limitado (1–10 s). A decisão anterior de inviabilidade da leitura full no hot path permanece como evidência histórica, mas não impede o novo contrato. Não reintroduzir a exigência de 4094 VIDs por transição. A10 depende agora da prova de exclusividade A12/invariância dos VIDs omitidos desde auditoria, isolamento físico e benchmark real. Não confundir leitura de escopo reduzido com prova de autoridade; manter fail-closed até critérios satisfeitos.

## Continuidade — estabilidade do contexto de aquisição

Partindo de cd1960e, `rtl-ownership` compara modo, journal, identidade do lock ancestral e freeze pré/pós coleta scoped/full, além dos hashes/boot atuais. Full reset audit exige também UUID anterior idêntico. Cinco novos casos sintéticos; baseline RC1 (mode-drift), correção RC0 em fixture privada Bash host. Evidência `/workspace/router_turbo/ax53-context-drift.NVJLZu/`. Não prova ABA, exclusividade física ou ARM. Nenhum gate promovido; continuam 25 A/B abertos e o bloqueio A14. Sem build/flash.


## Decisão de fechamento pré-build — 2026-12-06

DECISÃO do operador (2026-12-06): aprovou reorganização A16 e A19–A26 para D01–D06 exclusivamente no escopo on-target dependente da imagem; confirmou reserva/exclusão WAN 192.168.0.250 sem conflito, ausência de estáticos no pool 172.24.0.60–89 e DNS 1.1.1.1/8.8.8.8 sem alias legado. VLAN99 e controle 192.168.250.0/30 já aprovados. WAN primária observada em captura LuCI de 06/12/2026 20:43: eth0 DHCP 192.168.0.21/24 via 192.168.0.1 (lease dinâmico, não IP fixo); colisões no Proxmox/OpenWrt verificadas por captura do operador, sem conflito observado; revalidar antes de ativar. Não implica autorização de implantação.

Aplicada a reorganização aprovada no tracker: A16 e A19–A26 concluídos no escopo pré-build. D01–D06 recebem todos os critérios integrados on-target, D07 bloqueia produção. 16 gates A/B abertos: A07, A10–A15, A17–A18, A28, B01–B06. A14 bloqueado; B03/B04 aguardam bancada/recovery. Nenhum build/flash nem alteração de rede.


## Fechamento A18 — 2026-12-06

EVIDÊNCIA (06/12/2026, saídas somente leitura fornecidas pelo operador): AX53 VLANs Linux 2–5/4094, br-lan 172.24.0.2/24; VID99 ausente, ASIC 0/0 conforme captura anterior. Proxmox vmbr0 VLAN-aware 2–4094, nic0 e tap103i2 permitem VID99, net0 tag4094, net1 tag2, net2 sem tag explícita (trunk amplo), endereços/rotas sem sobreposição 192.168.250.0/30. OpenWrt 25.12.6: eth0 192.168.0.21/24 e default via 192.168.0.1, eth2 192.168.10.254/24 (gestão legada), br-lan 172.24.0.1/24 sobre eth1; UCI sem VID99 ou rede de controle configurada, rotas e regras mostradas sem colisão específica. BusyBox ip não suporta -d e emite aviso na base de nomes de tabelas (não comprova corrupção das rotas do kernel); nenhuma alegação de isolamento físico ou inventário completo de interfaces não configuradas. A18 concluído quanto à reserva e ausência de colisão observada; verificar novamente antes de implantar. A17/B04/D02 retêm staging e testes físicos. Preferência técnica ainda não implantada: NIC dedicada net3 com tag99 no Proxmox, eth3 access no OpenWrt após confirmar nome efetivo, sem modificar net0/net1/net2 ou gestão legada; alternativa trunk precisa revisão específica. Nenhuma mudança de rede autorizada por este fechamento.

Gate pré-build agora com 15 abertos: A07, A10–A15, A17, A28, B01–B06. O firmware continua bloqueado; nenhum build ou flash.


## A14 — qualificação ARM concluída (06/12/2026)

06/12/2026: operador compilou GNU timeout 9.1 (fonte SHA256 61a1f410d78ba7e7f37a5a4f50e6d1320aca33375484a3255eddf17a38580423) com GCC ARM 15.2.0 após fixes 64e1760/e1c74fd; ELF estático ARMv7-A EABI5, 646 KiB, SHA256 838e749d11245b8623b25ba468dcd95262e63cb86b34a6dce83b98128c551337. Operador executou contrato v2 via SSH em /tmp privado no AX53 real: machine=armv7l, status/output, TERM, KILL, grace e encerramento de descendentes PASS; receipt.json gerado, verificado independentemente com package-timeout.py verify RC0. Artefatos em ~/projects/router_turbo/ax53-arm-timeout-v3/ (timeout.armv7, COPYING, toolchain.log, timeout.report, receipt.json SHA256 a94f2e6bfdae51ab9ed1c53153658f1017d9fdcc7198f474ae725dcaa295c8c0). Sem instalação persistente ou build de firmware. A14 concluído; A13 ainda depende dos contratos de mutação de rede e A28 do contexto final.

Gate atual: 14 abertos (A07, A10–A13, A15, A17, A28, B01–B06). Estado anterior permanece histórico. Reorganização adicional de gates proposta, não aplicada nesta revisão.

## Build 6 — Geração e verificação independente offline (`2026-12-06` / `2026-12-07 UTC`)

- **Causa raiz da falha anterior (`ax53-final-build6-9d91db1`):** o fluxo original de extração/reempacotamento (`01-unpack-ubi.sh`, `02-repack-ubi.sh`, `RSA_FW_Decrypt/`) é idêntico entre `main` (`5ac3d3b`) e `HEAD` (`9d91db1`). O arquivo `stock.bin` do repositório (`e9542256dc9483fa0cb10c46bc314b8a90225b69ff0c9ba7039e135961eb320a`) é a imagem Cloud RSA-2048 **criptografada** e foi passado diretamente ao `01-unpack-ubi.sh` sem descriptografia prévia via `RSA_FW_Decrypt/decrypt_fw.sh`.
- **Base stock 1.7.1 descriptografada (preservada fora do Git, sem alterar `stock.bin` nem `ax53-recovery-kit`):** executada com o `RSA_FW_Decrypt/decrypt_fw.sh` original em `/home/ailton/projects/router_turbo/ax53-stock-1.7.1/stock_decrypted.bin` (`39457554` bytes, SHA256 `5051c0bb46513b3878df9d8c79ad74c51c29dcd411aaf59e20d6c8343a49fdcf`, assinatura `UBI#` no offset `4882`, `soft_ver:1.7.1 Build 20260213 rel.87654`; `SHA256SUMS` gravado).
- **Build 6 (`1.7.1-switch mod Build 6`):** preparado com `scripts/prepare-final-build.py` sobre o commit limpo `9d91db18e25c2ae06cde4f19b953fa6b142b220a` em `/home/ailton/projects/router_turbo/ax53-final-build6-9d91db1-decrypted` e compilado com `build-command.sh` em `ax53-recovery-toolchain:562548a` (`--network=none`): **RC=0**, `132.946s`, `oom=0` (`output/telemetry/{build.log,metrics.csv,summary.json}`). Artefato gerado: `/home/ailton/projects/router_turbo/ax53-final-build6-9d91db1-decrypted/output/Archer-AX53-Failover-final.bin` (`39981842` bytes, SHA256 `44c53d3eb64d31d3e9a03fcb0fd92d04bca57b53ae7f2647b9f21155ac7bb9e0`).
- **Verificação independente por reextração (`verify/verify.log`, RC=0):** header `5072` (`Pr`) no offset `28`, geometria `LEB_SIZE=126976`, `KERNEL_PEBS=17`, `ROOTFS_PEBS=286` (stock `282`), UBI `39976960 <= 44040192` bytes (`4063232` bytes de folga), kernel stock (`50fc8998a2df6be8e08b079a9870bd90146b01beac359557eead20a09beaf081`), `qca-ssdk.ko` stock (`f7f8c2968a11fdf3ec8e85ea59e8e476315f84a0a0f773541a5a27a5401fb428`), `soft_ver:1.7.1-switch mod Build 6`, `/etc/managed-switch-build` completo, GNU `timeout` 9.1 ARMv7 (`838e749d11245b8623b25ba468dcd95262e63cb86b34a6dce83b98128c551337`) + `receipt.json` + `COPYING`, `devssh` + chave pública do operador (`ddbf456f710a755ad6f6a52d462557c424b94a8035a9773bd93cb9c8925c2931`), guarda `S90nf-shortcut`, SPA/menu nativo e defaults desarmados (`enabled=0`, `wan_vid=4094`, `lan_vid=2`, `mode=disabled`, `auto_return=0`, sem `board.conf`/`control.key`).
- **Aviso obrigatório:** Build 6 é um **candidato compilado e verificado offline**, **NÃO** instalado nem homologado em laboratório ou produção (`B03` e `D01–D07` permanecem em aberto; `check-build-gate.py --phase build` PASS, `--phase install` bloqueado apenas por `B03`).

## Build 7 — Política L3 L2-only reversível, traps `ash`, diagnósticos e LED WAN desacoplado (`2026-12-07 UTC`)

- **Causa raiz do bloqueio L3 nativo no Build 6:** `/etc/crontabs/root` executa `*/1 * * * * sh /usr/sbin/monit` (`zzzmonit`), que monitora `dnsmasq` em `/etc/monit/monit_proclist` e invoca `/etc/init.d/dnsmasq restart` (`PPid=1`); além disso `etc/init.d/sysctl` (`S99sysctl`) reaplica `net.ipv4.ip_forward=1` e `net.ipv6.conf.all.forwarding=1` no boot, `01-ipv6`/`03-lanv6`/`radvd` ativam `ipv6 all.forwarding=1`, e `/usr/bin/smartipd` também invoca `/etc/init.d/dnsmasq restart`.
- **Política L3 L2-only persistente e reversível (`6e11317`):** adicionado `native-l3-boot.sh` (`native-l3-boot.conf`, `mode=l2-only`, reversível via `set-native-l3-boot-policy stock --confirmed-local-lab` quando não houver `vid1.owner`/`control.profile`), integrado à comissão `AX53-COMMISSION-V6` (`commission-profile.sh`) e aplicado em `scripts/patch-gateway-vendor-guards.py` (`# AX53_NATIVE_L3_BOOT_POLICY`) em `usr/sbin/monit`, `etc/init.d/sysctl`, `etc/init.d/{dnsmasq,radvd,dhcp6s}` (`start`/`restart`, preservando `stop`) e `etc/hotplug.d/iface/{01-ipv6,03-lanv6}`, preservando Wi-Fi/L2/NSS/SSH/UI e os daemons L3 próprios do failover (`gf_l3_start_dns`).
- **Correção `BusyBox ash` (`tmp: parameter not set`) + diagnósticos nos gates + escopo de auditoria:** removida declaração `local` das variáveis usadas em traps `EXIT` de subfunções (`offload-boot.sh`, `native-l3-boot.sh`, `vid1-transition.sh`, `commission-profile.sh`, `transaction-profile.sh`, `wan-led-bridge.sh`, `health-auth.sh`, `rtl-ownership`, `ax53-failover`), validada ao vivo em `/tmp` no AX53 ARMv7 BusyBox 1.19.4 `sh -eu` sem erros (`arm-ash-traps.log`); corrigido retorno `{ reject "..."; return 1; }` e `tolower($1)` em `board-qualification` / `rtl-ownership` com mensagens diagnósticas explícitas sem segredos; confirmado que o caminho operacional utiliza estritamente as 7 VLANs relevantes (`1, 2, 3, 4, 5, 99, 4094`), mantendo 4094 VLANs apenas em `diagnose-full-layout`/`audit-reset-state`.
- **Gerenciamento do LED WAN desacoplado (`95201b7`):** `wan-led-bridge.sh`, `led-shim/ledcli`, `ax53-failover` (`publish_supervised_led_sample`, `tick`, `wan-led-refresh`, `wan-indicator`) e `board-qualification` agora permitem LED WAN gerenciado (verde/laranja via GF2 + encaminhamento + `ledcli`, com timeout/flock não bloqueante, invalidando observações `>15s` e preservando rollback para `stock`) já no modo `observe` L2 switch/AP sem exigir failover automático comissionado e sem jamais alterar a rede em caso de falha do LED.
- **Build 7 gerado e verificado offline:** commit fonte `95201b794211739976d513f74ae69f6761862208`, suíte integral `make test-md5-fix test` RC0 (`~/projects/router_turbo/ax53-build7-sw-validation-95201b7/test.log`), artefato `/home/ailton/projects/router_turbo/ax53-final-build7-95201b7/output/Archer-AX53-Failover-final.bin` (`39981842` bytes, SHA256 `33b0d29b29315355c5be4d1f718596be517f1a87744a4407ef9d87583cd14822`, versão `1.7.1-switch mod Build 7`, telemetria `139.153s`, `oom=0`), verificação independente `verify/verify.log` RC0. **Candidato compilado e verificado offline; NÃO instalado nem homologado (`B03` e `D01–D07` seguem abertos).**
