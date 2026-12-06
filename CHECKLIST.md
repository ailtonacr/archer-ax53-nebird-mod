# AX53 — Checklist de implementação e homologação do failover

Atualizado: 2026-12-06. Branch: `feat/managed-switch-router-on-a-stick`. Checkpoint de base: `ed9b5d06849343666e611500bc0654c81cf26e3b` (seguido das correções de reserva de VID e refresh LED fallback desta rodada). Produção: Build 2. Último candidato histórico: Build 5, não instalado.

## Regras obrigatórias

Somente três status: **Pendente**, **Parcial**, **Concluído**. Parcial significa implementação em andamento, inclusive quando existe código mas falta a validação exigida na própria linha. Concluído requer evidência do critério de aceite; testes mock não equivalem a testes físicos. Atualizar este arquivo ao concluir cada item, preservar IDs estáveis, registrar evidência e próximo passo. Não inventar percentuais ou marcar tarefas por estimativa.

**PROIBIDO gerar novo firmware enquanto houver qualquer item da seção A ou B em Pendente ou Parcial.** Testes unitários, sintaxe, análise estática, emulação e preparação isolada de dependências são permitidos; não executar `make firmware`, repack ou build intermediário de firmware. A seção C é o build final, e D é a homologação que depende da imagem final: não criar dependência circular nem tratar a imagem como pronta para produção antes de D. Se D revelar defeito de implementação, reabrir o item correspondente em A/B, corrigir e revalidar todos os gates antes de outro build. Não fazer flash sem recuperação local independente comprovada. Não criar tags nem GitHub Actions. Não registrar segredos.

Fonte canônica da infraestrutura: Obsidian `Infraestrutura/Homelab/`; este checklist é o tracker de engenharia do repositório, não substitui as notas de arquitetura/recuperação.

**Modo de trabalho remoto (05/12/2026):** operador autorizou continuidade diretamente no GitHub enquanto o computador local estiver desligado. Manter esta branch, commits pequenos e rastreáveis, sem Actions, tags ou firmware intermediário. Revisões e implementações independentes do hardware podem avançar; validações físicas, artefatos exclusivamente locais e testes ARM que dependam do Ubuntu permanecem pendentes/parciais até haver ambiente autorizado e evidência. Não marcar testes não executados como aprovados. Ao retomar o computador, sincronizar a branch sem descartar alterações locais.

## A — Implementação e evidências técnicas antes do build

| ID | Status | Trabalho | Evidência atual / critério para concluir |
| --- | --- | --- | --- |
| A01 | Concluído | Recuperar ambiente, branch, fontes e toolchain de firmware | Branch e HEAD verificados; stock/GPL e toolchain Docker existentes; builds históricos 4/5 RC0. |
| A02 | Concluído | Acesso SSH administrativo e transferência | Proxy → Ubuntu 172.24.0.113 → AX53 172.24.0.2:2222; identidade verificada, login root por chave e upload via stdin com SHA256 idêntico. Runbook Obsidian. |
| A03 | Concluído | Mapear topologia e funções WAN/LAN | WAN VID4094, LAN VID2, trunk LAN1; OpenWrt VM103 gateway; AX53 L2. |
| A04 | Concluído | Mapear portas e registradores no SDK | Lógicos 0–4→físicos 0–4, 16→6,17→7; 0x07a9 ingress, 0x07aa accept, 0x0700 PVID index, 0x0851 priority; valores ptype 0/1/2. |
| A05 | Concluído | Inventário completo de VLANs no hardware | 4094/4094 VIDs, 4091 vazios; VID1 0x3001f/0x3001f, VID2 0x1001e/0x1c, VID4094 0x3/0x1; RC0, TSV e JSON preservados. |
| A06 | Concluído | Getters stock de VLAN/PVID/ptype e ingress bruto | Driver hash confirmado, lock nativo, comandos get sem newline, dmesg; ingress 0xdf observado repetidamente. |
| A07 | Parcial | Confirmar mapa efetivo do driver Linux e registrador accept-frame | Captura real no Build2: duas amostras iguais sob lock, ptype 0/1/2/3/4/17=0 e 16=1, ingress 0x00df, accept 0x1000. SDK consistente para 7 portas; TSV SHA256 38be52ee575cd14326fe4c73d41f430e1e8b76d5fbbb51ed07fb03ef3037787f, ax53-port-crosscheck.q49Kb3. Confirmação independente do mapa Linux e tráfego ainda pendentes. |
| A08 | Concluído | Automatizar inventário físico completo | Coletor final executado no AX53 real; RC0, 4094 VIDs, TSV byte a byte idêntico à captura anterior; evidência ax53-vlan-revalidation.CpNbtk. Varredura temporal, não autoridade para transição. |
| A09 | Concluído | Diagnóstico ASIC na CLI, Lua e SPA | Port17, ingress raw, validação de respostas, hash/trava/amostras; parser/Lua/UI testes offline e empacotamento Build4/5 verificados. Este item cobre implementação diagnóstica, não homologação do firmware. |
| A10 | Parcial | Leitura de produção rápida e autoritativa | Coletor full-layout (4094 VIDs/7 portas/registradores, duas amostras, lock) agora empacotado na camada failover e exposto pela CLI diagnose-full-layout somente em lab desarmado, com freeze, validação de pendências e limite externo via timeout empacotado. Parsers host/ARM e staging idêntico aprovados. Coleta real, autoridade, latência e exclusão ainda não comprovadas; stub produtivo permanece bloqueado. |
| A11 | Parcial | Isolamento VLAN1 e política de tagged/untagged | Planejador offline de migração VID1 implementado (scripts/plan-rtl-vid1.py): exige captura completa 4094 VIDs/7 portas/registradores, baseline stock exato e VID livre; gera estados alvo, rollback inverso, SHA256 e preservação WAN/LAN/PVID. Recusa drift e dados incompletos. Novo verificador round-trip compara baseline/alvo/rollback completos (4094 VIDs, 7 portas, 2 registradores por captura), preserva todos os objetos não previstos e hashes SHA256, incluindo accept previsto 0x1004. 5 testes host aprovados; relatório explicitamente INCOMPLETE. Não executa comandos, não comprova semântica de escrita nem isolamento físico. |
| A12 | Parcial | Exclusão de escritores stock e concorrência | Análise de ROM original e AX53 Build2 via SSH somente leitura: tplink.sh altera classificador ECM e carrega/remove qca-nss-mscs; qcawificfg80211.sh carrega em dois caminhos. Hashes dos 8 scripts stock/live iguais (ax53-stock-source-evidence.vO40G7). Guards exatos nos blocos opcionais MSCS/hlos_tidoverride, preservando demais rotinas Wi-Fi, e política de boot de offload; staging idempotente/sintaxe/suite RC0. Callbacks ifup firewall/NAT e Wi-Fi VLAN agora usam helper comum: mantêm execução assíncrona apenas no stock inativo, execução síncrona/lease em modo gerenciado, recusam perfil inválido/mudança observada de estado ativo/inativo, controle reservado ou freeze. Testes de staging e negativos host aprovados. Exclusividade de binários/descendentes reais ainda não comprovada. |
| A13 | Parcial | Compatibilidade runtime de ferramentas | ARM BusyBox 1.19.4 e flock stock com hashes iguais ao AX53 real. 14 casos de perfil IPv4 (prefixos /8 a /30, limites e colisões) passaram em QEMU com AWK ARM; ash pipefail/local e mktemp/cp/cmp/mv/sync e contenção/liberação flock ARM aprovados. Logs ax53-stock-runtime-abi.r5DZCX/test.log e exit-code=0. Docker QEMU: iproute2 3.3.0, ip addr e tabela 203, iptables 1.4.21, dnsmasq --test aprovados; ip rule show em QEMU RC255 (Not supported). AX53 Build2 real somente leitura: ip rule show, tabelas 203/204 vazias, iptables -t filter/nat -S RC0, dnsmasq 2.83. Logs ax53-stock-net-abi.8vplpd e ax53-live-net-abi.eqyf32. Contratos de mutação de rede, vconfig/arping e timeout ARM ainda não homologados. |
| A14 | Parcial | Dependência timeout ARM | GNU timeout v2 x86_64, pacote e staging testados. Fonte Debian GNU 9.1 SHA256 61a1f410d78ba7e7f37a5a4f50e6d1320aca33375484a3255eddf17a38580423 corresponde ao .dsc; GCC ARM 12.2/binutils 2.40/libc armel 2.36 provisionados. Extrator seguro Python 3.11 implementado; 4 testes host aprovados e fonte real extraída (3099 arquivos, ax53-timeout-source-check.tPVgol). Cross-build anteriormente bloqueado pelo executor; não houve nova tentativa nem binário/recibo ARM. |
| A15 | Parcial | HMAC e health check autenticado | GF2 cliente e handler real staged testados conjuntamente em host, com referência HMAC Python independente; quatro estados, contexto divergente, requisições malformadas, origem/método inválidos e perda de controle durante a consulta rejeitados. Suite integral RC0. ARM e peer físico pendentes. |
| A16 | Parcial | Canal de controle AX53 | Perfil, firewall, journal e lifecycle Linux implementados; intent canônico, persistência por temporário exclusivo e recuperação explícita do controle após reboot em NORMAL. Tabela 204 de probes próprios. Novo guard de /proc/net/vlan/config recusa VID existente sob qualquer alias/parent, exige identidade única eth1.VID para posse e ausência antes de instalar/remover firewall. Captura real Build2 validada com BusyBox ARM stock em QEMU. Falta controle físico, FIB real e readback autoritativo. |
| A17 | Parcial | Canal de controle OpenWrt | WAN/pool/upstream configuráveis; GF2 integrado ao handler staged e cliente. Parser de rota default/controle exige dev/via únicos e válidos, controle revalidado antes da assinatura. Teste host integrado RC0; serviço/controle/FIB/NAT reais ainda pendentes, sem acesso administrativo direto. |
| A18 | Parcial | Reservar parâmetros reais | Dados do operador: DHCP principal .100–249/12h, leases .113/.180/.205/.225, WAN .21/24. Candidatos .250 WAN e .60–89 LAN. Campos editáveis em CLI/SPA e validação de sobreposição. SSH somente leitura confirmou VLANs Linux 2,3,4,5,4094 (eth1.2–5 em br-lan); reservar 1–5 e 4094 na validação de controle/planejador/UCI, candidatos 6–4093 sem alocação automática. Confirmar exclusão .250 no modem, ausência de estáticos no pool, VID/sub-rede controle e DNS independente; nenhum perfil ativo. |
| A19 | Parcial | Fencing e transferência do gateway | Transições, máscaras, probes e compensação de abertura/trial/reconexão parcial implementadas. 164 injeções por posição e segunda falha aprovadas também no make test integral atual. Falta readback/ownership físico contra split-brain. |
| A20 | Parcial | L3 de contingência | Upstream parametrizado em endereços, rota, verificação, ownership e cleanup; parser rejeita conflito com LAN futura /13, recovery, controle, pools, gateway/fallback/primary e DNS. Suite RC0 e rota /23 mock aprovada. Reservas/ARM/IPv6/ownership físicos pendentes. |
| A21 | Parcial | Offload e serviços nativos | Causa do holder ECM confirmada via SSH: wireless.wifi0/1.mscs_enable=on, qca_nss_mscs refcnt0 detém ECM, MSCS classifier=1/DSCP=0, frontends v4/v6 stop=0, NSS redirect=1, sfe_status=1. ROM stock autoload SFE em etc/modules.d/53-shortcut-fe via init.d/boot; ECM/SFE start e três caminhos MSCS identificados. Implementada opção software-only persistente/opt-in, stock padrão, suprime autoload exato e starts/helpers/MSCS, nunca descarrega módulos nem reinicia. Retorno stock explícito em modo desarmado e sem control.profile, efeito nos módulos existentes só após cold boot. CLI, staging, digest e suite RC0. Não homologado em boot real, tráfego, desempenho e rollback; demais datapaths desconhecidos continuam bloqueados. |
| A22 | Parcial | Política de observação e failover automático | Política, histerese, GF2 e polling implementados. Comissão V2 inclui novos módulos, timeout/recibo, executáveis stock, driver, firmware e hooks protegidos; recibos canônicos atômicos e revalidação pós-freeze. Suite integrada RC0; deadlines ARM e peer real pendentes. |
| A23 | Parcial | Journal e recuperação de transições interrompidas | Journal e locks estritos; snapshot transacional agora possui selo SHA256 das três configurações, publicação por staging privado, invalidação durável antes de substituir, rejeição de symlinks e corrupção. Recuperação exige selo, configuração e boot ID válidos; passo gravado atomicamente. Testes de interrupção no segundo rename, adulteração, symlink e recuperação aprovados. Validação física pendente. |
| A24 | Parcial | Cold boot e recuperação após energia | Boot ID e reconstrução NORMAL/FAILOVER existentes; fallback cold boot agora exige snapshot selado, mesmos três inputs e UUID válido. Testes de boot com negativas explícitas e snapshot interrompido aprovados. ASIC restaurado a stock não é aceito; recuperação física pós-energia pendente. |
| A25 | Parcial | LED WAN / estado de saúde | Integração candidata do daemon switch_led pelo PATH privado, preservando ledcli stock e demais LEDs; política opt-in, refresh explícito exige auto autorizado/journal estável e daemon identificado pelo executável/PATH/start. Observação de saúde vinculada a boot/layout e validade 15s; renderização verde/laranja serializada, desconhecido delega stock. Testes de política/cache/ordem/staging RC0. Tick supervisionado primário reaproveita a sondagem qualificada existente, sem segunda consulta de saúde, publica após decisão persistida e limita renderer via timeout -k 1 1; falha do LED não altera política de rede. Invalida cache antes da nova reconciliação primária, ao desarmar/reconciliar/parar ou bloquear. Fallback supervisionado agora usa sondagem WAN independente, timeout 2s + 1s kill grace; não usa ready do peer como saúde WAN e ignora sondagem opcional em intervalos inferiores a 5s. Estado antigo invalidado também no fallback. Testes host green/orange/unknown/falha e uma só amostra primária aprovados. Cadência pode receber até 5s adicionais de trabalho opcional; concorrência física, latência ARM e LED real não homologados. |
| A26 | Parcial | UI de controle e integração stock | Editor de rede/CAS e indicador WAN sob demanda integrados à SPA/Lua; resposta inválida e falha não viram saúde confirmada. Suite host RC0; integração real stock/CSRF e concorrência física pendentes. |
| A27 | Concluído | Telemetria reutilizável de build | build-metrics.py, build.log, metrics.csv 1s e summary.json comprovados nos builds 4/5; CPU, RAM/cache, swap, I/O, PIDs e OOM. |
| A28 | Parcial | Reprodutibilidade da toolchain | Manifesto/contexto congelado, hash de chave pública, validação tar, stamp e Makefile integrados; 8+11 testes, stamp/dry-run passaram. Timeout agora exige recibo próprio e staging conferido. Preparador final verifica A/B e checkout limpo, fixa imagem Docker por ID, valida stock/timeout, congela tar/contexto e gera comando isolado com telemetria sem executar build. Recibo timeout vinculado ao contexto v2/stamp. Preparador corrige incompatibilidade de tarfile no Python 3.11: extração explícita de arquivos e symlinks folha, sem ownership/modos especiais. Cinco testes Python 3.11 passaram no proxy; teste de modo especial ampliado. Falta testar inputs/toolchain reais e imagem final. |

## B — Gates antes do build final

| ID | Status | Trabalho | Evidência atual / critério para concluir |
| --- | --- | --- | --- |
| B01 | Parcial | Cobertura de testes | Suite integral make test RC0 Docker isolado ax53-recovery-toolchain:562548a, CPU2/RAM2GiB/network none, ax53-vid-reservation-final.zjHkAL/test.log e exit-code=0. Inclui cinco testes VID1, LED supervisionado normal/fallback, guard de VLAN Linux, callbacks stock/managed, comissão V4 e 164 injeções. Primeira execução detectou comparação textual AWK de VID; corrigida coerção numérica e suíte passou. Captura real validada com BusyBox ARM stock via QEMU; timeout ARM e hardware pendentes. |
| B02 | Parcial | Revisão técnica ponta a ponta | Análise binária stock switch_led identificou chamadas ledcli WAN0/WAN1, integração candidata PATH privado e plano reversível VID1 com baseline estrito. Comissão V4 vincula fontes/política LED. Suite RC0, revisão dos callbacks stock e do reaproveitamento de amostra primária, round-trip VID1 offline; nenhum gate de hardware ou ARM promovido. |
| B03 | Pendente | Plano e acesso de recovery independente | SSH Ubuntu e AX53 recuperados via host-ssh, mas dependem do Proxmox/VM100; não constituem recovery independente. Falta confirmar estação externa LAN2–4, IP estático, recuperação física e backup conforme runbook. |
| B04 | Pendente | Validar bancada pré-build | Usar hardware/firmware já disponível ou testes isolados de componentes (sem novo build de firmware) para fechar evidências de A; não tocar trunk ativo sem recovery. |
| B05 | Parcial | Documentação e rastreabilidade final | Checklist, docs e Obsidian atualizados com evidências remotas, incluindo fontes, hashes e limites. Fechamento depende dos critérios A/B restantes. |
| B06 | Pendente | Congelar candidato final | Gate executável scripts/check-build-gate.py integrado ao Makefile; rejeita itens A/B abertos, ausentes, duplicados e status inválidos. Congelamento só após A/B concluídos. |

## C — Build final (somente após A/B concluídos)

| ID | Status | Trabalho | Evidência atual / critério para concluir |
| --- | --- | --- | --- |
| C01 | Pendente | Gerar firmware final uma vez | Checkout descartável, toolchain reproduzível, versão/commit/patch rastreáveis, telemetria completa, RC0. Build 4/5 são históricos e não satisfazem este item. |
| C02 | Pendente | Verificação independente da imagem final | Reextração, manifesto, kernel/driver stock, header/MD5/geometria, defaults desabilitados, capacidade NAND e SHA256; preservar verify.log. |

## D — Homologação da imagem final (após C, laboratório antes de produção)

| ID | Status | Trabalho | Evidência atual / critério para concluir |
| --- | --- | --- | --- |
| D01 | Pendente | Instalação controlada e SSH pós-flash | Operador local/recovery confirmado, backup e imagem verificada; validar boot/UI/SSH, baseline e ausência de alterações inesperadas. |
| D02 | Pendente | Isolamento WAN/LAN e control VLAN real | Testes positivos/negativos tagged/untagged, VID1, portas, Wi-Fi, control sem encaminhamento e repetição após hotplug/reboot. |
| D03 | Pendente | Takeover manual | Fencing antes de assumir 172.24.0.1, exatamente um DHCP/gateway, NAT/DNS/ARP/IPv6/clientes e Internet verificados. |
| D04 | Pendente | Failback manual | Retirar recursos AX53 antes de reconectar produção; saúde OpenWrt, recuperação dos clientes, falha de WAN trial e rollback. |
| D05 | Pendente | Falhas e reboot reais | NORMAL/fallback/transição interrompida, perda de energia, restart de supervisor, locks, journal, recuperação independente. |
| D06 | Pendente | Observação e automático | Observar sem mudanças, validar histerese, autorização lab/commissioning vinculada ao código/perfil e testar auto/failback seguro. |
| D07 | Pendente | Encerramento e autorização de produção | Evidências reais, riscos/rollback, inventário/topologia atualizados no Obsidian; não confundir candidato compilado com homologado. |

## Quadro de implementação remota e validação

Visão auxiliar por componente, sem criar ou eliminar gates. **Concluído** aqui refere-se estritamente ao componente delimitado e à evidência indicada, não ao item A/B inteiro. O status da tabela A/B continua soberano para liberar o firmware. Nenhum teste físico foi executado nesta rodada.

| Referência / componente | Software delimitado | Validação no ambiente real | Restante |
| --- | --- | --- | --- |
| A07 / coletor e parser de crosscheck | Concluído | Parcial | Captura real consistente; falta prova independente do mapa Linux |
| A10 / coleta, conversão e staging diagnóstico | Concluído | Pendente | CLI e pacote integrados; benchmark/ordem/mapa/exclusão reais; stub produtivo continua bloqueado |
| A11 / isolamento VID1 | Parcial | Pendente | Plano e comparação round-trip offline completos; dependências stock, setter, tráfego e rollback físico |
| A12 / exclusão de writers | Parcial | Pendente | Callbacks stock preservados e gerenciados síncronos; provar filhos/binários/hotplug/reboot e corrigir caminhos descobertos |
| A13 / ferramentas stock | Parcial | Parcial | Contratos restantes no ARM |
| A14 / receita, recibo e verificador timeout | Concluído | Pendente | Fonte real extraída; cross-build bloqueado e teste ARM pendente |
| A15 / HMAC e timeout aninhado | Parcial | Pendente | Suite pós-alterações e ARM/peer |
| A16 / lifecycle controle e recuperação | Parcial | Pendente | Integração e FIB real |
| A17 / UCI e verificador de controle/FIB | Concluído | Pendente | GF2, upstream e pool configuráveis; mocks aprovados; serviço, FIB/NAT reais |
| A18 / reservas | Parcial | Parcial | Pool/leases/WAN atuais observados; candidato .250 e .60–89; confirmar exclusões e controle |
| A19 / transições e compensação | Parcial | Pendente | 164 injeções e suite integrada host aprovadas; fencing físico |
| A20 / L3 contingência | Parcial | Pendente | Upstream/pools/DNS configuráveis e suite RC0; recursos/reservas reais |
| A21 / offload | Parcial | Pendente | Boot software-only opt-in e rollback stock implementados; cold boot, tráfego, exclusão, dependências residuais e restauro reais |
| A22 / política pura e polling | Concluído | Pendente | 26 novos casos de ambiguidade aprovados; deadlines e integração no ARM/peer |
| A23 / journal e selo de propriedade | Concluído | Pendente | Publicação interrompida simulada aprovada; recuperação física |
| A24 / cold boot | Parcial | Pendente | Helper UUID aprovado; recuperação integrada/real |
| A25 / política e indicador web | Parcial | Pendente | Refresh automático primário e fallback integrado com budgets; LED físico permanece stock, propriedade/cadência ainda não qualificadas |
| A26 / UI | Parcial | Pendente | Editor/exportação e CAS implementados, suite RC0; transporte/CSRF e concorrência reais |
| A28 / preparação final | Parcial | Pendente | Testar preparador, contexto v2, inputs reais e imagem |
| B01/B02 / testes e auditoria integrados | Parcial | Pendente | Suite host atual RC0; ARM e provas físicas |

## Evidências e referências

- `docs/GATEWAY-FAILOVER.md`: arquitetura, contratos, mudanças e evidências históricas; `docs/MANAGED-SWITCH.md`: camada L2.
- Obsidian: `Redes/validacoes.md`, `Redes/01-visao-geral.md`, `Redes/02-topologia.md`, `Runbooks/recuperacao.md` (SSH e checklist físico).
- Inventário: `~/projects/router_turbo/ax53-vlan-inventory.n7l229/` (scan.tsv SHA256 54a1c97d4c21e7723b637c4fed6da8801b6052055c519a2776760e887c91fb8a).
- Build5 histórico: `~/projects/router_turbo/ax53-failover-build5.bLhhN2/`; SHA256 6e932d3de842049b7fb3d54b37e931c761f04f5deda2cb168a56f1fdc98d56da; RC0 76.102s; 3707 entradas idênticas; não instalado nem qualificado.
- Bloqueios atuais do executor: leitura cruzada 0x07aa/inspeção binária, cross-build timeout ARM e HMAC integral ARM. Não contornar. Se houver bloqueio, registrar no item e seguir trabalho independente.
- Próxima sequência: A07/A10/A11/A12 e A13/A14/A15, depois controle, transições e cold boot. Avançar sem gerar firmware intermediário.
