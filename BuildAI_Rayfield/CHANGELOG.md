# Changelog — revisão de arquitetura do BuildAI_Rayfield

Base: arquivo original fornecido (`BuildAI_Rayfield.txt`, 8.606 linhas: shim
Rayfield + 8 partes da farm extraídas do BasedHub.lua BUILD de 2026-12-19).
Resultado: `BuildAI_Rayfield.lua` na raiz do repositório. As oito partes da farm
estão **byte-idênticas** ao original, exceto pelas seis correções marcadas com
`-- revision:` na primeira parte (F1–F6 abaixo; 43 linhas +/- no total, conferível
com qualquer diff). Números de linha citados como "orig." referem-se ao arquivo
original; "rev." ao revisado.

## Resumo

- Interface Rayfield: menos recomputação invisível, zero re-render redundante,
  ritmo de atualização honesto (sem drift, sem rajada de catch-up).
- Memória/ciclo de vida: instância única desde o primeiro yield, `stop()`
  completo (jobs cancelados, handles desanexados, conexões desconectadas,
  config limpa, janela destruída uma única vez), vazamentos lentos limitados.
- Estabilidade: JSON validado por schema, falhas não engolidas em silêncio,
  `building` sempre resetado, specs inválidas não abortam as demais abas.
- Segurança: Rayfield pinado por commit e validado, analytics desligados,
  fail-closed em qualquer falha de carga; nenhuma API nova de executor,
  nenhuma evasão de anticheat; whitelist de remotes intocada.
- Validação: 53 testes simulados + checagens estáticas + benchmarks
  antes/depois sob o mesmo cenário (sem alegação de ganho em aparelho).

---

## Shim (camada Rayfield) — `BuildAI_Rayfield.lua`, topo do arquivo

### Instância única e encerramento

- **C1. Handle registrado antes do primeiro yield.** O original só gravava
  `genv.__BuildAIRayfield.stop` no final do arquivo (orig. 8588): uma segunda
  execução durante a carga (fetch do Rayfield, construção da janela) não
  encontrava a primeira e duplicava tudo (janelas, loops, jobs). Agora um token
  por execução é registrado logo após a checagem de place, com `stop` que
  encaminha para a implementação montada depois; parar a instância anterior
  acontece antes de registrar a nova. Falhas de carga limpam o próprio handle.
  Teste: `double load without explicit stop...`.
- **C2. `stop()` completo e idempotente.** O original fazia `alive=false`,
  desconectava `B.connections` e destruía o Rayfield — mas não cancelava os
  jobs do `Motion.every` (saíam só no próximo wake), não tocava nos elementos
  nem na config. Agora: cancela todos os jobs registrados, desanexa todos os
  handles de nota (`element=nil`, `frame.Parent=false`), limpa `Config`
  (valores, schemas, listeners, ui, pushing) e a tabela de falhas, desconecta
  as conexões, destrói o Rayfield uma única vez e limpa o handle global apenas
  se ele ainda for desta instância. Teste: `stop(): cancels jobs...`.

### Carregamento do Rayfield (dependência externa)

- **C3. Pin por commit.** Sai `loadstring(game:HttpGet("https://sirius.menu/rayfield"))()`
  (orig. 33, branch móvel: qualquer push mudava o código de quem já rodava).
  Entra `https://raw.githubusercontent.com/SiriusSoftwareLtd/Rayfield/c1971c5ea990544b07dbad91a9f1cd753089291b/source.lua`
  (Build 1.766, a mesma build que o sirius.menu servia na auditoria:
  `InterfaceBuild UU2NX`, commit interno `93a1548...`). URL imutável;
  override manual via `getgenv().RAYFIELD_URL` (por conta e risco do usuário).
- **C4. Validação fail-closed.** Resposta vazia, > 2 MiB, sem `loadstring`,
  erro de compilação, erro em runtime ou módulo sem
  `CreateWindow`/`Notify`/`Destroy` abortam com aviso claro — nada parcial é
  executado. `CreateWindow` também passou a ser `pcall`-protegido (antes um
  erro ali derrubava o chunk inteiro deixando handle órfão). Testes:
  `Rayfield loader fails closed...`, `tab creation without an icon...`.
- **C5. Analytics opt-out.** Antes da carga, `RAYFIELD_ANALYTICS=false` se o
  usuário não tiver definido nada (o Rayfield pinado envia contadores de uso
  anônimos por padrão). Uma preferência explícita do usuário é respeitada.

### `B` (núcleo) e `util`

- **C6. `B.fault` limitado.** A tabela `lastFault` (chave: escopo+mensagem)
  crescia sem teto em sessões longas com mensagens contendo uids; agora a chave
  é truncada e a tabela é zerada ao passar de 256 entradas distintas.
- **C7. `B.connect` guardado.** Sinal inválido ou callback não-função retorna
  `nil` com fault logado em vez de lançar para o chamador.
- **C8. `util.comma` reescrito.** A versão original (gsub reverso) produzia
  `"-1,234,"` para negativos (vírgula final). Nova versão trata sinal, não-finitos
  (`inf`/`NaN` → `"0"`) e mantém saída idêntica para inteiros ≥ 0. Teste:
  `util.comma / util.duration edge cases`.
- `util.duration`, `B.try/safe/identity/character/humanoid/root/game`: sem
  mudança de comportamento (identity continua no-op sem a função do executor).

### `Motion.every` (jobs periódicos)

- **C9. Sem drift.** O original somava o intervalo *depois* do trabalho (período
  real = intervalo + duração; medido no benchmark: 0,700 s para hz=2 com 0,2 s
  de trabalho). Agora o período é início-a-início (0,500 s medidos); se o
  trabalho estourar o tick, pausa-se 0,05 s e **não** há rajada de catch-up.
- **C10. Dedupe por escopo + registro cancelável.** Registrar o mesmo `scope`
  cancela o job anterior (página reconstruída não empilha loops idênticos);
  todo job entra num registro por escopo que o `stop()` cancela; `job.cancel()`
  remove do registro. O retorno continua sendo `{dead, cancel}` (+`scope`).
- **C11. Backoff em falha repetida.** Callback que lança passa a esperar
  ×2/×4/×8 (teto 30 s) antes da próxima tentativa, voltando ao ritmo ao primeiro
  sucesso (antes: falha na frequência cheia para sempre; o throttle de log já
  existia). Medido: 21 ticks/20 s (fixture original) → 4 ticks/20 s.
- **C12. Clamp de hz.** `hz` é limitado a [0,05; 10] Hz — um valor absurdo não
  vira busy-loop. `hz` ausente mantém o comportamento original (`task.wait()`
  por frame), documentado no código.

### `Config` (validação e persistência)

- **C13. Schema por controle + sanitização total.** `Config.define(id, default, opts?)`
  ganhou `opts` opcional (`min/max/step/options`) sem quebrar chamadas antigas
  (2 args). Sliders registram range+step; multi-selects registram os ids
  permitidos. Toda entrada — JSON salvo, callback de UI, código da farm —
  passa por `sanitizeValue`: booleano só aceita boolean; número exige finito,
  é clamped ao range e **snapado ao step** (com limpeza de poeira float);
  lista mantém só ids conhecidos, sem duplicata, teto de 256; string teto de
  256; tabelas genéricas (ex.: `recentBuys`) são copiadas com profundidade/size
  limitados e números não-finitos neutralizados. O segundo `define` (o padrão da
  farm é definir sem schema no `start()` e de novo com schema no controle)
  reaplica o schema ao valor já carregado. Corrige o caso real: um
  `buildai.hotAt` salvo como `1000000` ia para a lógica da farm (espelhos
  `BA.O`) enquanto só o *elemento* era clamped — benchmark BM5.
- **C14. Leitura do JSON endurecida.** Arquivo > 256 KiB é ignorado com fault
  logado (a config inteira tem ~100 flags pequenas); JSON inválido continua
  caindo para defaults. Arquivo/nome inalterados.
- **C15. Save à prova de corrida.** O debounce de 1 s gravava mesmo após o
  `stop()` — e, pior, uma instância antiga podia sobrescrever o arquivo de uma
  instância nova que começasse dentro dessa janela. Agora a escrita verifica
  `B.alive` e um token de geração (`saveGen`, incrementado pelo `_clear()` do
  stop); erros de encode/write viram fault logado (throttled) em vez de sumir
  no `pcall`. Benchmark BM2: escrita pós-stop original 1 → revisada 0.
- **C16. `copySafe` no lugar de `copy`.** Cópia profunda com limite de
  profundidade (6), de entradas (512/tabela) e de string (512), sem recursão
  infinita e sem alias para a tabela vinda do JSON. `Config.set` guarda a cópia
  sanitizada (as chamadas da farm que passam listas — `retiredList`,
  `recentBuys`, `buyKinds` — constroem listas novas e não mutam depois;
  conferido uma a uma).
- **C17. `Config.on` retorna unsubscribe** (antes: listeners eternos por
  construção; continuam sendo limpos em massa pelo `_clear()` no stop).
  `Config.set` com id nunca definido mantém a semântica original (primeiro
  valor vira default) passando pela sanitização.
- **C18. `Config._clear()`** (interno): zera values/defaults/defined/schemas/
  listeners/ui/pushing e invalida save pendente. Usado só pelo `stop()`.

### Janela e elementos (`Window`, `hub:page`, sections)

- **C19. `Window.anyOpen()` real.** Era `return true` constante (orig. 206):
  os 15 jobs de status da farm guardam o corpo com
  `line.frame.Parent and Window.anyOpen()`, mas nunca pulavam nada. Agora usa
  `Rayfield:IsVisible()` do build pinado (com fallback `true` em builds
  antigos sem o método). Benchmark BM1: recomputes evitados com a janela
  oculta = 185/10 s no cenário simulado (original: 0).
- **C20. `frame.Parent` de verdade.** O handle de nota tinha
  `frame = { Parent = true }` constante: jobs rodavam antes de o elemento
  existir e depois de destruído. Agora é `false` até a criação (falha de
  criação mantém `false` → job pula a recomputação inteira), `true` após, e
  `false` de novo no `stop()`. Todos os usos na farm são só o guard dos jobs
  (conferido; os demais `.frame` são CFrames do layout, sem relação).
- **C21. `handle.set` honesto + teto de texto.** Antes, `shown` era marcado
  antes do `:Set` — se o Set lançasse, o texto era dado como exibido e nunca
  retentado. Agora `shown` só avança em sucesso; falha loga via `B.fault`
  (throttled) e a próxima tick tenta de novo. Texto limitado a 1024 caracteres.
- **C22. Sliders/multi/ toggles validados.** Slider: range inválido
  (`min>=max`, NaN) cai para `min..min+100` com fault; `step<=0` vira 1 (o
  Rayfield divide pelo Incremento no drag — step 0 corromperia o valor);
  `Suffix` omitido vira `nil` (sem espaço final). Multi: labels duplicadas são
  puladas com fault (antes colidiam em `idOf[label]`), opções malformadas são
  ignoradas, ids permitidos registrados na config (C13). Registro de `ui`
  duplicado loga fault em vez de sobrescrever em silêncio.
- **C23. `hub:page` robusto.** `spec`/`spec.build` inválidos retornam com fault
  em vez de lançar fora do `xpcall` (o que abortava as abas seguintes). O loop
  de criação roda dentro de `xpcall` e `building=false` é garantido — antes,
  qualquer exceção fora do `B.try` por seção deixaria os callbacks mudos para
  sempre. Comportamento de página parcial (build que lança no meio mantém os
  elementos já descritos) preservado.
- **C24. Toast limitado.** `Duration` clamped a [1; 30] s com fallback 4 s
  para valores inválidos; resto igual.
- Tamanho da janela em telas pequenas **não** precisou de código novo: o
  Rayfield pinado já usa sizing mobile (500×275 < 1024×768). Registrado em
  REVIEW.md para não duplicar a lógica upstream.

### Hook de testes (novo, desligado por padrão)

- **C25.** `getgenv().BUILDAI_TEST_HOOKS == true` expõe
  `__BuildAIRayfieldInternals` (B/Config/Motion/Window/util/hub/registros) para
  o harness em `tests/`. Sem a flag, nada é exposto (teste dedicado). É o mesmo
  nível de confiança do `BUILDAI_FORCE` que já existia.

---

## Farm (buildai.lua) — seis correções marcadas, nada além

- **F1. `BA.subject()` não retorna mais `nil`.** Com um mate ajudado que acabou
  de sair, `help.player` ficava `nil` e `BA.subject():GetAttribute(...)`
  lançava em vários chamadores (o que causava um crash por tick nos jobs de
  status). Agora `(help and help.player) or B.LP`.
- **F2. Teto de razões de recusa.** `BA.reasons` ganhava uma chave nova por
  string de motivo vinda do servidor, sem teto; agora no máximo 256 chaves
  distintas são guardadas (o contador `BA.refused` continua total). Teste:
  300 motivos → 256 chaves, total 300.
- **F3. Circuit breaker de invoke.** Um `InvokeServer` sem resposta consumia a
  thread disparada até o jogo atender, mas o chamador já tinha timeout de 10 s
  e podia disparar outro — threads acumulando atrás de um servidor morto.
  Após um timeout, novas invocações retornam `"Unloaded"` por 5 s sem disparar
  nada; depois o fluxo volta. Teste dedicado com servidor silencioso simulado.
- **F4. Poda de `BA.helpOrders`.** A lista de pedidos de ajuda só era filtrada
  na leitura; a lista em si crescia a sessão inteira. `BA.orders()` agora poda
  entradas vencidas (>120 s) no lugar antes de montar a resposta.
- **F5. `machineCache` com eviction FIFO.** Antes: ao passar de 400 entradas,
  `machineCache = {}` — a próxima varredura re-deserializava todas as máquinas
  de uma vez (burst de CPU/memória no celular). Agora remove as 64 mais antigas
  (fila por ordem de inserção). Limitação honesta: varredura sequencial
  completa maior que o teto (400) continua degradando nos dois esquemas
  (working set > cache) — benchmark BM4: forward 450 = 450 nos dois; reverse
  (localidade real de scans repetidos) 400 → 64.
- **F6. Sweep de `BA.tries`.** Nomes de job carregam uid/bay, então a tabela
  crescia com cada job distinto já visto. Passando de 512 entradas, as mais
  antigas são podadas até 384 (`BA.retryAll` continua zerando tudo, e o contador
  acompanha). Teste: 600 jobs → tabela ≤ 512; retryAll → 0.

Explicitamente **não** alterados na farm (justificativas em REVIEW.md):
`BA.data()` (chama `setthreadidentity` a cada leitura — candidato a memoização
curta, mas sem medição em aparelho o risco de cash stale não foi assumido),
`BA.scan()` e o custo de `FindFirstChild` (lógica preservada; chamadas são
baratas em nativo e qualquer ganho precisa de medição real), `table.remove(,1)`
em log/amostras (listas limitadas a 50/~240 — O(n) trivial), criação imediata de
todas as abas/elementos (o Rayfield não expõe build preguiçoso; custo é upstream).

---

## Segurança (resumo; completo em REVIEW.md)

- Dependência Rayfield: pinada por commit, validada, analytics fora; falha de
  rede/conteúdo = aborta limpo. Módulos auxiliares do próprio Rayfield já
  vinham pinados upstream (`93a1548...`) e continuam.
- Nenhuma API de executor nova (checagem estática compara contagens com o
  original); `firesignal`/`getconnections`/`setthreadidentity` seguem
  opcionais, guardados e com degradação testada.
- Whitelist de remotes, limites de taxa, botão de crate ("Done" apenas, nunca o
  botão de Robux) e a checagem de place/universe: inalterados, com testes.
- Sem alegação de "undetectable"/evasão: nada foi adicionado nesse sentido.

## Anti-AFK (adendo pós-revisão)

- **AFK1. Anti idle kick.** Novo toggle **Farm › Session › Anti idle kick**
  (`buildai.antiAfk`, padrão **ligado**), espelhado em `BA.O.antiAfk`. Um job
  `Motion.every` de 0,2 Hz confere o tempo desde o último input registrado
  pelo listener existente (`BA.touched`/`BA.played`, os mesmos do "Pause
  while you play"): com **50 s ou mais** sem input e **55 s+** desde o último
  pulso, envia um toque via `VirtualUser:CaptureController()` +
  `ClickButton2(Vector2.new())` — serviço padrão do Roblox, **sem API nova de
  executor** e sem mover o personagem. Com o jogador ativo, nada acontece;
  desligando o toggle, nada acontece; sem `VirtualUser`, um único fault e
  silêncio dali em diante. Custo quando ocioso: uma comparação a cada 5 s.
  Testes: `anti-AFK: ligado por padrão...` (padrão, pulsos em t=0/55s, adiamento
  com input recente, liga/desliga) e `anti-AFK: sem VirtualUser fica quieto`.

## Adendo PR #2 migrado (reparos no cap + cosmetic fill)

- **CAP1. Reparos elegíveis no cap.** `G.choose` deixou de esvaziar os
  candidatos no cap do modelo: filtra para `candidate.repair` (a flag já
  copiada por `finish()`), então máquina que não boota, lenta por RAM/ar e nó
  faltando peças continuam reparáveis; máquina nova e upgrade seguem pausados
  para a mudança. Correções aplicadas junto da migração: o finish hot-swap
  "on its rail" agora marca `repair = true` (antes ficava fora do filtro); a
  linha de status da Loja não mascara mais o melhor reparo como "Saving..."
  (`G.hold and not (best and best.repair)`); descrição do toggle atualizada.
- **COS1. Fill empty server RAM and drives (opt-in).** Novo toggle
  `buildai.cosmeticFill`, padrão **desligado**, fora do Full auto e desligado
  pelo preset **Stop**. `G.cosmeticWant` cuida de um servidor por vez: espera
  estoque/pedidos pendentes (sem compra duplicada), não tira do rack em
  Stretch/Test, reserva o rail original (`K.nodeReady`/`K.railFor`), encaixa
  via `G.doFit`, devolve ao rack e religa; timeout de 300 s e falha de 600 s
  evitam loop. `G.spare`/`G.spares`/`G.wanted` protegem só a quantidade
  necessária contra a venda automática, e a linha da Loja mostra os contadores
  fitted/ordered. Correção da migração: ao escolher um alvo novo limpa a
  reserva de rail antiga (`C.rackUid/C.rail = nil`). Limite herdado do PR: o
  ciclo compra/encaixe foi compilado no cliente e simulado via `Seat` em 32
  Corbel N4, mas **não foi executado ao vivo** — manter desligado até um teste
  em um servidor. Nenhuma API nova (mesmos intents de compra/fit/power).
- Validação após a migração: suíte existente de 28 testes simulados +
  checagens estáticas verde no arquivo migrado (o caminho cosmetic, desligado
  por padrão, não é exercitado pelos mocks).

## Adendo liquid loop (pós-PR2)

- **LOOP1. Pedido do liquid loop do pod.** O job do eletricista só era
  encontrado pelos ids fixos da versão 676 do Balancing (`Loop1`/`Pod1`/...);
  se o jogo renomear o job, o loop nunca era pedido e o motivo ficava
  invisível (`savingFor`/`jobRefusal` guardados mas nunca exibidos). Agora
  `X.nextJob` tem fallback pelo nome da listagem ("Pod N liquid loop", o texto
  que o jogo mostra) nos caminhos do pod boltado e do limite `loop`, sempre
  só entre jobs prontos do tier atual; e a linha Growing mostra
  "electrician: saving for ..." e "electrician job: <recusa>". Continua
  exigindo o toggle **Hire the electrician** ligado (ou Full auto), job pronto
  (Requires) e caixa >= preço. Sem API nova.

- **LOOP2. Cadeia de Requires, rack esperando e motivo do chiller.** Três
  correções na mesma área: (1) `X.nextJob` resolve cadeias de `Requires` —
  um job ainda não-pronto resolve pro primeiro pré-requisito pronto
  (`readyFor`), então Loop→Pod→drop é comprado em ordem em vez de invisível;
  (2) `K.loopPod` também olha racks líquidos **esperando no chão** (eles não
  boltam antes do loop viver): usa os mesmos critérios de baia útil do
  `K.freeBay` (live, bayOk, drop livre ou só RackCord) — baia com loop vivo
  mas drop ocupado por outro plug é pulada e o próximo pod sem loop vence;
  baia com loop vivo e drop livre dispensa o pedido; (3) `X.jobs` agora
  retorna também o conjunto `done`, e com calor segurando a Big Warehouse o
  primeiro chiller tem prioridade com motivo visível (`X.jobBlocked` na
  linha Growing) quando o serviço não está utilizável — sem chiller feito,
  sem mensagem falsa. Continua exigindo electrician ligado, job pronto e
  caixa; sem API nova. Testes novos cobrem os três casos (mocks).

- **LOOP3. Loop do Desert Hall e status longe da rua.** O eletricista agora
  inspeciona também os racks líquidos do lote do deserto, sem substituir o scan
  da rua, e escolhe DesertLoop/DesertPod pelo atributo Pod da baia. Respeita a
  baia já atribuída pelo StaffIntent mesmo antes de o rack ser parafusado. Mantém
  Requires, fallback pelo nome, savingFor e motivo visível quando falta uma
  baia, pod ou serviço. O loop de jobs continua quando o lote da rua não está
  carregado; Farm > Your lab explica a distância em vez de mostrar Idle.
  Premises, técnicos e Services usam a mesma regra de hall concluído,
  inclusive o fallback de sete fases quando Build não está disponível.
  Seis testes simulados cobrem pod certo, baia atribuída, loop já vivo,
  fallback/rua, status remoto e gate.
  Nenhum ganho em aparelho foi medido.

- **LOOP4. Instalação manual opcional no Desert Hall.** `manualInstall` começa
  desligado e fica fora de Full auto; `manualShare` reserva uma fração fixa das
  baias por nome. Técnicos ignoram essa fração e o guard de 600 s; a montagem
  ignora baias tomadas, atribuídas ou com pedido recente. A receita de Staff é
  expandida em gabinete e peças da classe, sem exigir HandBuilt, mantendo o
  gate de Gen 8 para GenB e o limite de caixa de `desertKeep`. O fluxo usa
  `BA.scan(lot)` sem tocar no scan da rua, compra apenas faltas, abre caixas e
  reutiliza as ações de rack, cabos, encaixe, conexão e energia. Recusas recuam
  45 s e aparecem na nota do deserto. A loja mostra entrega ao site ativo,
  mas a chegada e o encaixe no deserto ainda precisam de confirmação ao vivo;
  se uma entrega não aparecer ali, o fluxo para e pede os logs dos dois lotes.
  Correção pós-revisão: `D.loopPod` sinaliza o pod de baia manual vazia
  (receita líquida) ao electrician, evitando espera circular com share alto.
  Segunda correção: fibra conferida por fileira (`Sites.Desert.FiberRows`) —
  kinds de fibra (GenA/GenB) só vão para fileiras acesas, com fallback por baia
  e motivo visível; entrega manual pendente é sondada a cada 6 s por até 180 s
  em vez de falhar em 45 s, compra a quantidade que falta de uma vez, a
  partição de baias é intercalada (não um bloco prefixo) e manual+technicians
  compartilham um scan só por avaliação. Treze testes novos cobrem configuração,
  exclusão de baias, caixa, loop, sequência física, recuo, a regressão do pod
  manual vazio, fibra por fileira e o poll de entrega.
  Terceira correção: a receita manual sempre compra o nó ready-built inteiro
  (ex.: Corbel R4L + A8 ready-built da loja) — nunca gabinete/peças separadas
  para montar o nó; travado na loja, o kind é excluído em vez de montar das
  peças. Também corrige a detecção do rack da receita (RackCord não sobrescreve
  mais o rack). E a compra da montagem manual não espera mais o liquid loop:
  compra e parafusa o rack antes, pausando só na etapa do coolant até o loop
  do pod ficar vivo.
  Quarta correção: a compra manual pede todos os itens que faltam de uma vez
  (todas as ids, contagem cheia, uma rodada) em vez de um id por entrega, e a
  montagem roda em sequência com rescan entre passos na mesma execução.
  Quinta correção: BA.holding varre o lote do deserto quando o jogador está
  lá — a varredura da rua não enxergava o item segurado no deserto, então
  take/put-down da montagem manual julgavam as mãos sempre vazias (o cabo
  tirado da caixa era mandado pegar de novo estando na mão) e a montagem
  parava com as peças no chão depois da compra. E a retomada: baia manual
  com rack já parafusado (reload no meio da montagem) é retomada e terminada
  em vez de ignorada como ocupada.
  Sexta correção: o SKU comprado e o chassis entregue são IDs diferentes
  (compra NodeGenABuilt, o modelo chega como NodeGenA — Staff.Chassis /
  Machines.Classes[].Case); a receita manual separa nodeItem (compra) de
  nodeCase (chassis no chão/na baia), conta o estoque pelo chassis e não
  recompra unidades em trânsito quando a entrega vem parcial.
  53 testes e checagens estáticas passam.

## Compatibilidade

- Mesmo arquivo de config, mesmos ids de config, mesmas abas/seções/ordem,
  mesmas APIs do shim (`B.*`, `Config.*`, `Motion.every`, `Window.*`,
  `util.*`) com assinaturas preservadas (adições são backward-compatible:
  `opts` no define, retorno do `on`, campo `scope` no job).
- Mudanças de comportamento visíveis, todas deliberadas: (1) janela oculta não
  recalcula status; (2) valor salvo fora de range/passo é corrigido para o
  range/passo do controle; (3) slider sem sufixo não mostra espaço final;
  (4) slider com spec inválida usa range reserva em vez de sumir; (5) executar
  de novo para a instância anterior mesmo durante a carga.

## Validação entregue

- `tests/run_tests.py`: **36 testes** simulados (relógio virtual determinístico)
  cobrindo util, schema de config, listeners, Motion (dedupe/drift/backoff/
  clamp), visibilidade, elementos ponta a ponta com semântica `:Set` do
  Rayfield pinado, construção de página com erro, ciclo de vida/stop,
  dupla-carga e corrida de save, falhas do loader, degradação sem privilégios,
  e F1–F6. + `tests/static_checks.py` (pin, whitelist/taxas byte-idênticas,
  nomes proibidos só em comentário, zero API nova, marcadores das correções).
- `benchmarks/results/BENCHMARKS.md`: BM1–BM5 antes/depois sob cenário idêntico
  (185 recomputes evitados/10 s oculto; escrita pós-stop 1→0; período 0,700→0,500 s;
  dedupe 12→6 ticks; falha 21→4 ticks/20 s; cache reverse 400→64 misses;
  forward 450=450 documentado). Números são contagens de lógica simulada —
  **nenhum ganho em aparelho é afirmado sem medição em dispositivo**.
