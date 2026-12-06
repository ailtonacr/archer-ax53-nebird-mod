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
| A07 | Parcial | Confirmar mapa efetivo do driver Linux e registrador accept-frame | Coletor read-only e verificador publicados; duas amostras sob lock, sete portas, 0x07a9/0x07aa e comparação SDK. Parser e fixtures passaram; captura real e confirmação independente Linux ainda pendentes. |
| A08 | Concluído | Automatizar inventário físico completo | Coletor final executado no AX53 real; RC0, 4094 VIDs, TSV byte a byte idêntico à captura anterior; evidência ax53-vlan-revalidation.CpNbtk. Varredura temporal, não autoridade para transição. |
| A09 | Concluído | Diagnóstico ASIC na CLI, Lua e SPA | Port17, ingress raw, validação de respostas, hash/trava/amostras; parser/Lua/UI testes offline e empacotamento Build4/5 verificados. Este item cobre implementação diagnóstica, não homologação do firmware. |
| A10 | Parcial | Leitura de produção rápida e autoritativa | Contrato sintético exige porta17, sem membership, control VID3–4093; swconfig real é QCA MP interno, não RTL8367S. Gate runtime fail-closed. Implementado coletor candidato de 32 getters por lote, duas varreduras completas sob lock e parser estrito; 15 casos sintéticos aprovados e blob 681c643d4b076d22899c07e20ff2a388526fb7d4 conferido. Falta medir no hardware, comparar com baseline, provar ordem/ingress e exclusão de writers. |
| A11 | Parcial | Isolamento VLAN1 e política de tagged/untagged | Associação WAN/access comprovada, vazamento não comprovado. Definir política segura, comprovar dependências stock e teste de tráfego em bancada, implementar correção com rollback. |
| A12 | Parcial | Exclusão de escritores stock e concorrência | Guards para shortcut-fe, 08-switch_lut, 99-set_vlanid e iptv_arch; writes qualificados exigem ancestral com lock e flock nativo. Fixtures passaram; falta excluir filhos assíncronos e binários e provar comportamento em hotplug/reboot. |
| A13 | Parcial | Compatibilidade runtime de ferramentas | QEMU confirmou BusyBox 1.19.4, wget sem -T, head -c, pipefail, arping -U/-I/-c, iproute2 3.3.0 e dnsmasq 2.83. Corrigidos hexdump e wget; falta timeout, testes reais dos demais contratos. |
| A14 | Parcial | Dependência timeout ARM | Contrato timeout TERM/KILL/filhos validado com GNU 9.7 x86_64; BusyBox 1.37 rejeitado (rc143). Verificador ELF ARM EABI5 estático, recibo de origem/licença/hash/relatório ARM e staging integrados ao Makefile; 6 testes sintéticos e dry-run passaram. Contrato v2 exige foreground aninhado; casos RC124/137 e filho inerte passaram em x86_64. Receita offline de cross-build GNU publicada com fonte SHA256, toolchain preexistente e log; falta executar e validar binário ARM real. |
| A15 | Parcial | HMAC e health check autenticado | Fetch limitado com timeout --foreground para não escapar do deadline externo; HMAC usa snapshot único validado e pipefail; testes anteriores de vetor/falhas host aprovados. HMAC integral ARM e health peer real pendentes. |
| A16 | Parcial | Canal de controle AX53 | Perfil, firewall, journal e lifecycle Linux implementados; intent canônico, persistência por temporário exclusivo e recuperação explícita do controle após reboot em NORMAL. Tabela 204 de probes próprios. Falta controle físico, FIB real e readback autoritativo. |
| A17 | Parcial | Canal de controle OpenWrt | UCI access/trunk sem dupla tag; runtime verifica NIC, /30, WAN isolada sem lease e saúde WAN. FIB efetiva do modem, WAN local e tráfego encaminhado de br-lan agora verificada. Mocks host aprovados com módulo blob 610bc0d4d5de3bfa6ad8255dece103677710e658 conferido; falta verificar NIC/serviço/health, FIB com LAN isolada e firewall/NAT reais. |
| A18 | Pendente | Reservar parâmetros reais | Confirmar VID /30 de controle, WAN de contingência, DHCP/pool, DNS e ausência de colisões com leases, rotas e inventário. Não usar fixtures como reservas. |
| A19 | Parcial | Fencing e transferência do gateway | Transições, máscaras e probes implementados; compensação de abertura/trial/reconexão parcial exige layout conhecido e L3 off antes de restaurar contingência. Matriz de injeção por posição inclui etapas repetidas e falha durante compensação; 164 cenários host aprovados em cópia do módulo com blob db24283be7c443cd69ea6d988e15d73c1c92e83d conferido; falta execução integrada e readback/ownership físico contra split-brain. |
| A20 | Parcial | L3 de contingência | Parser agora protege VM100 .113 e DNS no bloco LAN futuro 172.24/13; testes de conflito passam. Falta comprovar pool, leases, ferramentas reais, IPv6 e ownership. |
| A21 | Parcial | Offload e serviços nativos | ECM e Shortcut-FE ativos no Build2; prepare-ecm agora para os dois connection managers na ordem SFE→ECM e confirma estado sob freeze. Datapath SFE residual e restauração exata continuam bloqueantes; sem unload forçado. |
| A22 | Parcial | Política de observação e failover automático | Código remoto distingue ready (trial WAN) de healthy (encaminhamento confirmado); not-ready autenticado é unknown, não uma autorização de takeover (26 casos host de política, blob ce786bb16ed51515f78b1559171665af140fa7f1 conferido); revalida layout e descarta contadores antigos. 17 casos da política passaram no sandbox com blob Git conferido; execução integrada pendente. Adicionado polling WAN isolada (até 5 tentativas; erro de autenticação/layout interrompe) e revalidação única antes de reconectar; 4 cenários de polling e 8 de retorno/compensação passaram em mocks isolados (blobs conferidos); execução integrada ainda pendente. Faltam deadlines ARM, temporização real DHCP e validação de peer. |
| A23 | Parcial | Journal e recuperação de transições interrompidas | Journal estrito compartilhado entre CLI, switch, guard e plataforma; gravação durável por temporário exclusivo, recusa registros conflitantes e preserva evidência. Testes do helper em sandbox passaram (duplicados, conflito, ausência, truncamento, NUL, symlink, FIFO e preservação de evidências); validação integrada/filhos e recuperação física pendentes. |
| A24 | Parcial | Cold boot e recuperação após energia | Supervisor não presume NORMAL sem journal. Reconstrução explícita de controle NORMAL ou FAILOVER após boot, com perfil persistido, layout correspondente e recursos ausentes. Fallback exige boot ID diferente, snapshot exato, fencing e uptime mínimo de 360s antes de reemitir leases; journal antes de L3, cleanup preserva perfil. Implementação candidata publicada; helper boot ID passou em host (UUID, mesma/nova inicialização, registro 0600, recusa de truncamento/duplicados/symlink/FIFO). Integração e teste físico pendentes. |
| A25 | Parcial | LED WAN / estado de saúde | Política verde/laranja/unknown e sondagem do gateway ativo implementadas; wan-indicator/wan-led-plan em CLI sem escrever LED; 12 casos de política passaram no host, indicação exige correspondência journal/layout. Stock switch_led também controla LAN; falta confirmar integração/exclusividade real antes de automatizar ledcli, não matar daemon. |
| A26 | Parcial | UI de controle e integração stock | CLI/Lua/SPA agora distinguem ready e healthy; UI bloqueia retorno com amostra stale, adaptador não qualificado ou sem commissioning; teste Lua adicionado. Execução integrada, transporte/auth/CSRF e concorrência pendentes. |
| A27 | Concluído | Telemetria reutilizável de build | build-metrics.py, build.log, metrics.csv 1s e summary.json comprovados nos builds 4/5; CPU, RAM/cache, swap, I/O, PIDs e OOM. |
| A28 | Parcial | Reprodutibilidade da toolchain | Manifesto/contexto congelado, hash de chave pública, validação tar, stamp e Makefile integrados; 8+11 testes, stamp/dry-run passaram. Timeout agora exige recibo próprio e staging conferido. Preparador final verifica A/B e checkout limpo, fixa imagem Docker por ID, valida stock/timeout, congela tar/contexto e gera comando isolado com telemetria sem executar build. Recibo timeout vinculado ao contexto v2/stamp. Preparador corrige incompatibilidade de tarfile no Python 3.11: extração explícita de arquivos e symlinks folha, sem ownership/modos especiais. Cinco testes Python 3.11 passaram no proxy; teste de modo especial ampliado. Falta testar inputs/toolchain reais e imagem final. |

## B — Gates antes do build final

| ID | Status | Trabalho | Evidência atual / critério para concluir |
| --- | --- | --- | --- |
| B01 | Parcial | Cobertura de testes | Suite completa histórica RC0; retomada 05/12: checkout sincronizado, testes reais de scripts da branch no proxy (sem hardware) passaram para failover, transições (164), journal, boot ID, HMAC, OpenWrt, probes, getters, inventário, parser, contexto v2 (12), stamp, manifesto (8), pacote (6), timeout GNU x86_64 e preparador corrigido (5). Lua5.1 e make ausentes; suite make integral não executada. Transições agora incluídas na receita make test, sintaxe bash verificada arquivo por arquivo; testes isolados de proveniência (8+11), stamp, HMAC, timeout GNU x86_64, seis testes de pacote e crosscheck ASIC sintético passaram; dry-run Makefile pós-timeout passou. Novos 17 casos de política, helper de journal, timeout aninhado GNU e 15 casos de parser em lotes passaram isoladamente; 4 casos de polling, 8 de compensação, 12 de LED e helper de boot ID passaram isoladamente; nova matriz de transição com 164 casos host aprovada (módulo com blob conferido); testes de contexto v2/stamp, preparação final e suite integral pós-commits ainda precisam execução. ARM e hardware pendentes. |
| B02 | Parcial | Revisão técnica ponta a ponta | Auditoria anterior corrigiu wget stock, NIC access, writers, VID1/porta17, pool/DNS e probes. Revisão remota corrigiu confusão ready/healthy, journal não canônico, timeout aninhado e binding do recibo ARM; ainda faltam revisão integrada e gates físicos/dependências. |
| B03 | Pendente | Plano e acesso de recovery independente | Confirmar operador/estação diretamente em LAN2–4, IP estático, backups e recuperação AX53/Proxmox, sem depender da VM100. |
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
| A07 / coletor e parser de crosscheck | Concluído | Pendente | Captura real e mapa Linux |
| A10 / leitura autoritativa | Parcial | Pendente | Benchmark/ordem/ingress/exclusão; substituir stub somente com ABI comprovada |
| A11 / isolamento VID1 | Parcial | Pendente | Dependências stock, tráfego em bancada, correção e rollback |
| A12 / exclusão de writers | Parcial | Pendente | Provar filhos/binários/hotplug/reboot e corrigir caminhos descobertos |
| A13 / ferramentas stock | Parcial | Parcial | Contratos restantes no ARM |
| A14 / receita, recibo e verificador timeout | Concluído | Pendente | Cross-build e teste ARM, sem build de firmware |
| A15 / HMAC e timeout aninhado | Parcial | Pendente | Suite pós-alterações e ARM/peer |
| A16 / lifecycle controle e recuperação | Parcial | Pendente | Integração e FIB real |
| A17 / UCI e verificador de controle/FIB | Concluído | Pendente | NIC, serviço, health e firewall/NAT reais; mocks de FIB aprovados |
| A18 / reservas | Pendente | Pendente | Inventário/leases/rotas e parâmetros reais |
| A19 / transições e compensação | Parcial | Pendente | 164 injeções isoladas aprovadas, integração e fencing físico |
| A20 / L3 contingência | Parcial | Pendente | Suite integrada, recursos e pool reais |
| A21 / offload | Parcial | Pendente | Datapath residual, exclusão e restauração exata; sem unload forçado |
| A22 / política pura e polling | Concluído | Pendente | 26 novos casos de ambiguidade aprovados; deadlines e integração no ARM/peer |
| A23 / helper de journal | Concluído | Pendente | Integração e interrupção física |
| A24 / cold boot | Parcial | Pendente | Helper UUID aprovado; recuperação integrada/real |
| A25 / política pura de LED | Concluído | Pendente | Integração stock e propriedade do LED (automação ainda Parcial) |
| A26 / UI | Parcial | Pendente | Transporte/CSRF, concorrência e suite |
| A28 / preparação final | Parcial | Pendente | Testar preparador, contexto v2, inputs reais e imagem |
| B01/B02 / testes e auditoria integrados | Parcial | Pendente | Suite completa atual, toolchain e provas físicas |

## Evidências e referências

- `docs/GATEWAY-FAILOVER.md`: arquitetura, contratos, mudanças e evidências históricas; `docs/MANAGED-SWITCH.md`: camada L2.
- Obsidian: `Redes/validacoes.md`, `Redes/01-visao-geral.md`, `Redes/02-topologia.md`, `Runbooks/recuperacao.md` (SSH e checklist físico).
- Inventário: `~/projects/router_turbo/ax53-vlan-inventory.n7l229/` (scan.tsv SHA256 54a1c97d4c21e7723b637c4fed6da8801b6052055c519a2776760e887c91fb8a).
- Build5 histórico: `~/projects/router_turbo/ax53-failover-build5.bLhhN2/`; SHA256 6e932d3de842049b7fb3d54b37e931c761f04f5deda2cb168a56f1fdc98d56da; RC0 76.102s; 3707 entradas idênticas; não instalado nem qualificado.
- Bloqueios atuais do executor: leitura cruzada 0x07aa/inspeção binária, cross-build timeout ARM e HMAC integral ARM. Não contornar. Se houver bloqueio, registrar no item e seguir trabalho independente.
- Próxima sequência: A07/A10/A11/A12 e A13/A14/A15, depois controle, transições e cold boot. Avançar sem gerar firmware intermediário.
