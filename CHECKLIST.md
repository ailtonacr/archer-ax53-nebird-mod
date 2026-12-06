# AX53 — Checklist de implementação e homologação do failover

Atualizado: 2026-12-05. Branch: `feat/managed-switch-router-on-a-stick`. Checkpoint de implementação publicado: `c6082bd51edf24fcde77f20fd22554b4d2a09338` (seguido deste fechamento de evidências). Produção: Build 2. Último candidato histórico: Build 5, não instalado.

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
| A10 | Parcial | Leitura de produção rápida e autoritativa | Leitor produtivo permanece fail-closed. Inventário anterior completo, parser em lotes testado; crosscheck real ptype/ingress/accept consistente. Benchmark completo sob lock contínuo exige bancada/recovery independente; falta provar ordem, exclusão de writers e deadline. |
| A11 | Parcial | Isolamento VLAN1 e política de tagged/untagged | Associação WAN/access comprovada, vazamento não comprovado. Definir política segura, comprovar dependências stock e teste de tráfego em bancada, implementar correção com rollback. |
| A12 | Parcial | Exclusão de escritores stock e concorrência | Guards para shortcut-fe, 08-switch_lut, 99-set_vlanid e iptv_arch; writes qualificados exigem ancestral com lock e flock nativo. Fixtures passaram; falta excluir filhos assíncronos e binários e provar comportamento em hotplug/reboot. |
| A13 | Parcial | Compatibilidade runtime de ferramentas | BusyBox real 1.19.4; sha256sum, hexdump, flock, arping, vconfig, ip, iptables/ip6tables, wget, awk, mktemp presentes; timeout, od, stat, setsid ausentes. Contratos anteriores QEMU e mocks passaram. Falta validação semântica ARM dos demais contratos. |
| A14 | Parcial | Dependência timeout ARM | GNU timeout v2 passou em x86_64, pacote/recibo e staging testados. Fonte oficial coreutils 9.1 obtida via APT Debian; SHA256 61a1f410d78ba7e7f37a5a4f50e6d1320aca33375484a3255eddf17a38580423 corresponde ao .dsc. Provisionamento isolado GCC ARM 12.2/binutils 2.40/libc armel 2.36 RC0. Execução de cross-build bloqueada pelo executor; binário ARM e relatório v2 inexistentes. Receita ainda requer extração compatível com Python 3.11 do Docker. |
| A15 | Parcial | HMAC e health check autenticado | HMAC/timeout aninhado e GF2 implementados: challenge/response autenticam também digest canônico do perfil de rede. GF1 antigo e contexto divergente recusados. Suite host RC0; validação ARM e peer real pendentes. |
| A16 | Parcial | Canal de controle AX53 | Perfil, firewall, journal e lifecycle Linux implementados; intent canônico, persistência por temporário exclusivo e recuperação explícita do controle após reboot em NORMAL. Tabela 204 de probes próprios. Falta controle físico, FIB real e readback autoritativo. |
| A17 | Parcial | Canal de controle OpenWrt | WAN DHCP dinâmica e upstream configurável (prefixo 8–30, gateway e subnet); OpenWrt carrega perfil idêntico, rejeita colisão com WAN fallback e divergência do pool DHCP UCI; GF2 vincula digest do perfil. Tests /23 e suite RC0. Serviço/controle/FIB/NAT reais pendentes; não requer acesso administrativo do agente. |
| A18 | Parcial | Reservar parâmetros reais | Dados do operador: DHCP principal .100–249/12h, leases .113/.180/.205/.225, WAN .21/24. Candidatos .250 WAN e .60–89 LAN. Campos editáveis em CLI/SPA e validação de sobreposição. Confirmar exclusão .250 no modem, ausência de estáticos no pool, VID/sub-rede controle e DNS independente; nenhum perfil ativo. |
| A19 | Parcial | Fencing e transferência do gateway | Transições, máscaras e probes implementados; compensação de abertura/trial/reconexão parcial exige layout conhecido e L3 off antes de restaurar contingência. Matriz de injeção por posição inclui etapas repetidas e falha durante compensação; 164 cenários host aprovados em cópia do módulo com blob db24283be7c443cd69ea6d988e15d73c1c92e83d conferido; falta execução integrada e readback/ownership físico contra split-brain. |
| A20 | Parcial | L3 de contingência | Upstream parametrizado em endereços, rota, verificação, ownership e cleanup; parser rejeita conflito com LAN futura /13, recovery, controle, pools, gateway/fallback/primary e DNS. Suite RC0 e rota /23 mock aprovada. Reservas/ARM/IPv6/ownership físicos pendentes. |
| A21 | Parcial | Offload e serviços nativos | Build2 real: ECM refcnt 1, holder qca_nss_mscs; shortcut_fe e shortcut_fe_ipv6 refcnt 1, holder shortcut_fe_cm; shortcut_fe_cm refcnt 0. Não parar/descarregar em produção. Falta quiescência e restauro em bancada. |
| A22 | Parcial | Política de observação e failover automático | Código remoto distingue ready (trial WAN) de healthy (encaminhamento confirmado); not-ready autenticado é unknown, não uma autorização de takeover (26 casos host de política, blob ce786bb16ed51515f78b1559171665af140fa7f1 conferido); revalida layout e descarta contadores antigos. 17 casos da política passaram no sandbox com blob Git conferido; execução integrada pendente. Adicionado polling WAN isolada (até 5 tentativas; erro de autenticação/layout interrompe) e revalidação única antes de reconectar; 4 cenários de polling e 8 de retorno/compensação passaram em mocks isolados (blobs conferidos); execução integrada ainda pendente. Faltam deadlines ARM, temporização real DHCP e validação de peer. |
| A23 | Parcial | Journal e recuperação de transições interrompidas | Journal estrito compartilhado entre CLI, switch, guard e plataforma; gravação durável por temporário exclusivo, recusa registros conflitantes e preserva evidência. Testes do helper em sandbox passaram (duplicados, conflito, ausência, truncamento, NUL, symlink, FIFO e preservação de evidências); validação integrada/filhos e recuperação física pendentes. |
| A24 | Parcial | Cold boot e recuperação após energia | Supervisor não presume NORMAL sem journal. Reconstrução explícita de controle NORMAL ou FAILOVER após boot, com perfil persistido, layout correspondente e recursos ausentes. Fallback exige boot ID diferente, snapshot exato, fencing e uptime mínimo de 360s antes de reemitir leases; journal antes de L3, cleanup preserva perfil. Implementação candidata publicada; helper boot ID passou em host (UUID, mesma/nova inicialização, registro 0600, recusa de truncamento/duplicados/symlink/FIFO). Integração e teste físico pendentes. |
| A25 | Parcial | LED WAN / estado de saúde | Política/CLI testadas; Build2 real switch_led PID 1164, /usr/bin/switch_led. Propriedade do LED stock não demonstrada; sem writes nem stop do daemon. |
| A26 | Parcial | UI de controle e integração stock | Editor CLI/Lua/SPA de rede de contingência, exportação do perfil, edição somente disabled/journal normal e sem pending/monitor; validação, gravação atômica e invalidação de receipts. Lua5.1 e suite RC0. Transporte/CSRF e concorrência reais e integração stock/LED pendentes. |
| A27 | Concluído | Telemetria reutilizável de build | build-metrics.py, build.log, metrics.csv 1s e summary.json comprovados nos builds 4/5; CPU, RAM/cache, swap, I/O, PIDs e OOM. |
| A28 | Parcial | Reprodutibilidade da toolchain | Manifesto/contexto congelado, hash de chave pública, validação tar, stamp e Makefile integrados; 8+11 testes, stamp/dry-run passaram. Timeout agora exige recibo próprio e staging conferido. Preparador final verifica A/B e checkout limpo, fixa imagem Docker por ID, valida stock/timeout, congela tar/contexto e gera comando isolado com telemetria sem executar build. Recibo timeout vinculado ao contexto v2/stamp. Preparador corrige incompatibilidade de tarfile no Python 3.11: extração explícita de arquivos e symlinks folha, sem ownership/modos especiais. Cinco testes Python 3.11 passaram no proxy; teste de modo especial ampliado. Falta testar inputs/toolchain reais e imagem final. |

## B — Gates antes do build final

| ID | Status | Trabalho | Evidência atual / critério para concluir |
| --- | --- | --- | --- |
| B01 | Parcial | Cobertura de testes | Suite integral make test RC0 no Docker ax53-recovery-toolchain:562548a, rede none, CPU2/RAM2GiB. Último log ax53-configurable-network.b96NaZ/test-retry.log, exit-code-retry=0. Inclui 164 falhas, GF2/contexto divergente, perfil /23/pool/DNS, edição persistente bloqueada em observe/pending, Lua5.1/SPA, OpenWrt FIB e pool drift. Primeira rodada falhou porque mock Lua manteve flag fail=true; corrigido. ARM e hardware pendentes. |
| B02 | Parcial | Revisão técnica ponta a ponta | Auditoria anterior corrigiu wget stock, NIC access, writers, VID1/porta17, pool/DNS e probes. Revisão remota corrigiu confusão ready/healthy, journal não canônico, timeout aninhado e binding do recibo ARM; ainda faltam revisão integrada e gates físicos/dependências. |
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
| A10 / leitura autoritativa | Parcial | Pendente | Benchmark/ordem/ingress/exclusão; substituir stub somente com ABI comprovada |
| A11 / isolamento VID1 | Parcial | Pendente | Dependências stock, tráfego em bancada, correção e rollback |
| A12 / exclusão de writers | Parcial | Pendente | Provar filhos/binários/hotplug/reboot e corrigir caminhos descobertos |
| A13 / ferramentas stock | Parcial | Parcial | Contratos restantes no ARM |
| A14 / receita, recibo e verificador timeout | Concluído | Pendente | Cross-build e teste ARM, sem build de firmware |
| A15 / HMAC e timeout aninhado | Parcial | Pendente | Suite pós-alterações e ARM/peer |
| A16 / lifecycle controle e recuperação | Parcial | Pendente | Integração e FIB real |
| A17 / UCI e verificador de controle/FIB | Concluído | Pendente | GF2, upstream e pool configuráveis; mocks aprovados; serviço, FIB/NAT reais |
| A18 / reservas | Parcial | Parcial | Pool/leases/WAN atuais observados; candidato .250 e .60–89; confirmar exclusões e controle |
| A19 / transições e compensação | Parcial | Pendente | 164 injeções isoladas aprovadas, integração e fencing físico |
| A20 / L3 contingência | Parcial | Pendente | Upstream/pools/DNS configuráveis e suite RC0; recursos/reservas reais |
| A21 / offload | Parcial | Pendente | Datapath residual, exclusão e restauração exata; sem unload forçado |
| A22 / política pura e polling | Concluído | Pendente | 26 novos casos de ambiguidade aprovados; deadlines e integração no ARM/peer |
| A23 / helper de journal | Concluído | Pendente | Integração e interrupção física |
| A24 / cold boot | Parcial | Pendente | Helper UUID aprovado; recuperação integrada/real |
| A25 / política pura de LED | Concluído | Pendente | Integração stock e propriedade do LED (automação ainda Parcial) |
| A26 / UI | Parcial | Pendente | Editor de rede e exportação implementados, suite RC0; transporte/CSRF e concorrência reais |
| A28 / preparação final | Parcial | Pendente | Testar preparador, contexto v2, inputs reais e imagem |
| B01/B02 / testes e auditoria integrados | Parcial | Pendente | Suite completa atual, toolchain e provas físicas |

## Evidências e referências

- `docs/GATEWAY-FAILOVER.md`: arquitetura, contratos, mudanças e evidências históricas; `docs/MANAGED-SWITCH.md`: camada L2.
- Obsidian: `Redes/validacoes.md`, `Redes/01-visao-geral.md`, `Redes/02-topologia.md`, `Runbooks/recuperacao.md` (SSH e checklist físico).
- Inventário: `~/projects/router_turbo/ax53-vlan-inventory.n7l229/` (scan.tsv SHA256 54a1c97d4c21e7723b637c4fed6da8801b6052055c519a2776760e887c91fb8a).
- Build5 histórico: `~/projects/router_turbo/ax53-failover-build5.bLhhN2/`; SHA256 6e932d3de842049b7fb3d54b37e931c761f04f5deda2cb168a56f1fdc98d56da; RC0 76.102s; 3707 entradas idênticas; não instalado nem qualificado.
- Bloqueios atuais do executor: leitura cruzada 0x07aa/inspeção binária, cross-build timeout ARM e HMAC integral ARM. Não contornar. Se houver bloqueio, registrar no item e seguir trabalho independente.
- Próxima sequência: A07/A10/A11/A12 e A13/A14/A15, depois controle, transições e cold boot. Avançar sem gerar firmware intermediário.
