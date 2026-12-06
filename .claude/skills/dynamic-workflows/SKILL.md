---
name: dynamic-workflows
description: Progettare, lanciare e salvare i dynamic workflows di Claude Code (script JavaScript che orchestrano molti subagent). Usala quando un task è più grande di quanto un solo agente riesca a gestire, oppure ripete lo stesso passo su molti elementi — audit di molti file, migrazioni, review per file, ricerca su più fonti, cicli tipo "correggi finché il check non passa".
---

# Dynamic workflows

Un workflow è uno script JavaScript che Claude Code esegue col tool `Workflow`:
lo script decide in modo deterministico cosa parallelizzare, cosa verificare e
cosa sintetizzare; il lavoro vero (leggere file, lanciare comandi, cercare sul
web) lo fanno i subagent creati con `agent()`.

Fonte: riferimento ufficiale `workflow-authoring` incluso in Claude Code
(verificato sulla 2.1.285). Dove questa skill e quel riferimento divergono,
vale il riferimento — se Claude Code si aggiorna, ricaricalo prima di fidarti
dei dettagli qui sotto.

## 1. Quando usare un workflow (e quando no)

| Strumento | Quando |
|---|---|
| Lavoro inline | Task piccolo, una sola linea di ragionamento |
| Subagent (tool `Agent`) | 1-3 sottotask indipendenti, nessuna orchestrazione da ripetere |
| Skill | Istruzioni riusabili per *un* agente, senza fan-out |
| Agent team | Agenti a lunga vita che collaborano e si scambiano messaggi |
| **Workflow** | Scala (decine-centinaia di agenti), orchestrazione da rendere ripetibile, revisione incrociata tra agenti indipendenti |

Segnali che serve un workflow:
- la lista di lavoro è lunga e omogenea (N file, N servizi, N fonti);
- serve fiducia: ogni risultato va confermato da un agente indipendente prima di essere usato;
- il lavoro non sta in un solo contesto (migrazioni, audit, sweep ampi);
- la stessa orchestrazione si rifarà in futuro (allora va salvata).

Approccio ibrido consigliato: esplora inline prima (elenca i file, delimita il
diff) per scoprire la lista di lavoro, poi lancia il workflow su quella lista.
La forma dell'orchestrazione va decisa prima del lancio, non prima del task.

Per lavori grandi meglio più workflow brevi in sequenza (capire → progettare →
eseguire → verificare), leggendo il risultato di ognuno prima del successivo,
che un unico mega-script.

## 2. Come si avvia

Il tool `Workflow` richiede un opt-in esplicito dell'utente. Valgono:
- la keyword `ultracode` nel prompt;
- `/effort ultracode` (o `/effort ultracode on`): attivo per tutta la sessione. **Consuma molti token** — spegnerlo con `/effort ultracode off` appena finito;
- una richiesta esplicita a parole: "usa un workflow", "lancia un workflow", "fan out con più agenti";
- una skill o slash command che dice di chiamare `Workflow`;
- il nome di un workflow salvato (`/file-audit ...`).

Un task che "trarrebbe beneficio" da un workflow non basta: in quel caso Claude
deve descrivere cosa farebbe il workflow, stimarne il costo e chiedere.

Con `claude -p`, nei task schedulati e nei webhook la keyword `ultracode` non
funziona: lì serve una richiesta esplicita o il nome di un workflow salvato,
più il permesso sul tool (vedi sezione 6). I workflow richiedono anche che i
dynamic workflows siano abilitati in `/config`.

## 3. Anatomia di uno script

```js
export const meta = {                      // DEVE essere la prima istruzione
  name: 'find-flaky-tests',                // obbligatorio
  description: 'Trova test instabili e propone fix', // obbligatorio, una riga: compare nel dialog dei permessi
  whenToUse: 'Quando la CI fallisce a intermittenza', // opzionale, compare nella lista dei workflow
  phases: [                                // opzionale, una voce per ogni phase()
    { title: 'Scan', detail: 'cerca i retry nei log CI' },
    { title: 'Fix', detail: 'un agente per test instabile' },
  ],
}

phase('Scan')
const flaky = await agent('Cerca nei log CI i marker di retry', { schema: FLAKY_SCHEMA })
// ...
return { flaky }                            // il valore di ritorno è il risultato del workflow
```

Regole:
- `meta` è un **letterale puro**: niente variabili, chiamate, spread, template string. I `title` di `phases` devono coincidere esattamente con quelli passati a `phase()`.
- JavaScript puro, **non TypeScript** (niente annotazioni di tipo, interface, generics): è la causa di errore di parsing più comune.
- `await` e `return` sono ammessi al livello più alto.
- Niente `import()`, `Date.now()`, `Math.random()`, `new Date()` senza argomenti: lo script deve essere deterministico, altrimenti il resume si rompe. I timestamp si passano tramite `args` o si aggiungono dopo la fine del workflow.
- Lo script non ha accesso a filesystem né shell. Leggere, scrivere, eseguire comandi: lo fanno gli agenti.

### Primitive

| Primitiva | Cosa fa |
|---|---|
| `agent(prompt, opts?)` | Crea un subagent. Senza `schema` ritorna il testo finale (stringa); con `schema` ritorna un oggetto JSON già validato. Ritorna `null` se l'utente salta l'agente o se muore per un errore API terminale |
| `pipeline(items, stage1, stage2, ...)` | Ogni elemento attraversa tutti gli stage **senza barriera**: A può essere allo stage 3 mentre B è ancora allo stage 1. Ogni stage riceve `(risultatoPrecedente, elementoOriginale, indice)`. Uno stage che lancia un'eccezione porta l'elemento a `null` e salta gli stage successivi. **È il default** |
| `parallel([() => ..., () => ...])` | Esegue i *thunk* (funzioni, non promise) in parallelo ed è una **barriera**: aspetta tutto. Un thunk fallito diventa `null`, la chiamata non rigetta mai |
| `phase(title)` | Apre un gruppo nella vista di avanzamento |
| `log(msg)` | Riga di narrazione per l'utente |
| `args` | L'input passato al workflow, verbatim (`undefined` se assente). Array e oggetti arrivano come JSON vero, non come stringa |
| `budget` | `{ total, spent(), remaining() }`: il target di token del turno se l'utente ha scritto qualcosa tipo "+500k". `total` è `null` se non c'è target; superato il target, `agent()` lancia |
| `workflow(nameOrRef, args?)` | Esegue un altro workflow salvato come sotto-passo (un solo livello di annidamento) |

Opzioni di `agent()`:
- `schema` — JSON Schema con `{ type: 'object', properties: {...} }` alla radice e `required` contenuto in `properties`. L'agente è costretto a rispondere con output strutturato e ritenta se non valida.
- `label` — etichetta nella vista di avanzamento (es. `` `audit:${file}` ``).
- `phase` — assegna l'agente a un gruppo. **Dentro `pipeline()`/`parallel()` usare questo, non `phase()`**, che è stato globale e va in race.
- `effort` — `'low' | 'medium' | 'high' | 'xhigh' | 'max'`. Il modo consigliato per risparmiare: `'low'` negli stage meccanici, livelli alti solo per verifica/giudizio difficili.
- `model` — override del modello. Il riferimento ufficiale consiglia di ometterlo quasi sempre (eredita quello di sessione) e di usarlo solo quando si è sicuri che un tier più piccolo basti — es. uno stage puramente meccanico.
- `isolation: 'worktree'` — l'agente lavora in un git worktree dedicato. Costoso: solo quando più agenti **modificano file in parallelo**.
- `agentType` — usa un subagent custom (es. `'general-purpose'`) invece di quello di default.
- `stallMs` — allunga la finestra prima che un agente venga considerato in stallo. Accettato dal runtime ma **non documentato** nel riferimento ufficiale: usarlo solo per agenti noti per stare a lungo senza output, e verificare che funzioni ancora dopo un aggiornamento.

Regole pratiche:
- Filtra sempre i `null`: `results.filter(Boolean)`.
- Quando l'output va elaborato in codice, usa `schema` — mai parsare testo libero.
- Gli agenti ricevono già i `CLAUDE.md`: non incollare le regole del repo nei prompt, nomina solo quella che serve a quello stage.
- Gli agenti vedono gli MCP della sessione (via ToolSearch), ma quelli con autenticazione interattiva possono mancare nelle run headless.

### Pipeline o barriera?

Default: `pipeline()`. La barriera (`parallel` tra due stage) è giustificata
solo quando lo stage N ha bisogno di **tutti** i risultati dello stage N-1:
- deduplicare su tutto l'insieme prima di una verifica costosa;
- uscire subito se il totale è zero;
- un prompt che confronta un risultato con "gli altri".

Non la giustificano "devo prima fare map/filter" (fallo dentro uno stage) o
"le fasi sono concettualmente separate". Se lo script ha la forma
`await parallel(...)` → trasformazione senza dipendenze incrociate →
`await parallel(...)`, va riscritto come pipeline.

## 4. Pattern pronti

Gli schemi condivisi usati negli esempi:

```js
const FINDINGS = {
  type: 'object',
  properties: {
    findings: {
      type: 'array',
      items: {
        type: 'object',
        properties: {
          id: { type: 'string' },
          title: { type: 'string' },
          file: { type: 'string' },
          line: { type: 'number' },
          severity: { type: 'string', enum: ['high', 'medium', 'low'] },
          detail: { type: 'string' },
        },
        required: ['id', 'title', 'file', 'severity', 'detail'],
      },
    },
  },
  required: ['findings'],
}

const VERDICT = {
  type: 'object',
  properties: {
    real: { type: 'boolean' },
    reason: { type: 'string' },
  },
  required: ['real', 'reason'],
}
```

### 4.1 Fan-out per file con verifica

```js
export const meta = {
  name: 'per-file-check',
  description: 'Un agente per file, ogni finding verificato da un agente indipendente',
  phases: [{ title: 'Check' }, { title: 'Verify' }],
}

const files = args ?? []

const results = await pipeline(
  files,
  // Stage 1: un agente per file. phase: nelle opzioni, non phase() globale.
  file => agent(`Controlla ${file}: elenca i problemi reali, con riga.`, {
    label: `check:${file}`, phase: 'Check', schema: FINDINGS,
  }),
  // Stage 2: parte appena il file ha finito lo stage 1, senza aspettare gli altri.
  (res, file) => parallel((res?.findings ?? []).map(f => () =>
    agent(`Prova a confutare questo finding su ${file}: ${JSON.stringify(f)}. ` +
          `Se non sei sicuro, real=false.`, {
      label: `verify:${f.id}`, phase: 'Verify', schema: VERDICT,
    }).then(v => ({ ...f, verdict: v })),
  )),
)

// flat() unisce i file, filter(Boolean) toglie agenti falliti/saltati.
const confirmed = results.flat().filter(Boolean).filter(f => f.verdict?.real)
return { confirmed }
```

### 4.2 Loop "correggi finché il check passa"

```js
export const meta = {
  name: 'fix-until-green',
  description: 'Esegue il check, corregge, ripete fino a successo o limite di iterazioni',
  phases: [{ title: 'Check' }, { title: 'Fix' }],
}

const CHECK = (args && args.check) || 'npm test'
const MAX_ITER = (args && args.maxIter) || 5          // limite duro: mai loop senza tetto
const RESULT = {
  type: 'object',
  properties: { passed: { type: 'boolean' }, failures: { type: 'string' } },
  required: ['passed', 'failures'],
}

let last = null
for (let i = 1; i <= MAX_ITER; i++) {
  last = await agent(`Esegui \`${CHECK}\` e riporta se passa; se no, il riassunto degli errori.`, {
    label: `check#${i}`, phase: 'Check', schema: RESULT, effort: 'low',   // stage meccanico
  })
  if (!last) { log(`check#${i} non ha risposto, mi fermo`); break }
  if (last.passed) { log(`verde all'iterazione ${i}`); return { passed: true, iterations: i } }

  // Le failures entrano nel prompt: il prompt cambia ad ogni giro,
  // quindi in caso di resume il giro viene rieseguito, non preso dalla cache.
  await agent(`Il check \`${CHECK}\` fallisce con:\n${last.failures}\n` +
              `Correggi la causa (non il test). Non toccare file non coinvolti.`, {
    label: `fix#${i}`, phase: 'Fix',
  })
}
log(`limite di ${MAX_ITER} iterazioni raggiunto senza verde`)
return { passed: false, iterations: MAX_ITER, lastFailures: last && last.failures }
```

### 4.3 Migrazione in parallelo con verifica

```js
export const meta = {
  name: 'migrate-sites',
  description: 'Migra ogni sito d\'uso in un worktree isolato e verifica il risultato',
  phases: [{ title: 'Migrate' }, { title: 'Verify' }],
}

// args: { sites: ['path/a.js', ...], instructions: 'da X a Y, regole...' }
const { sites = [], instructions = '' } = args ?? {}
const DONE = {
  type: 'object',
  properties: { changed: { type: 'boolean' }, branch: { type: 'string' }, notes: { type: 'string' } },
  required: ['changed', 'notes'],
}

const results = await pipeline(
  sites,
  // worktree: gli agenti modificano file in parallelo, senza isolamento si pesterebbero i piedi.
  site => agent(`Migra ${site}. Istruzioni: ${instructions}. Fai commit su un branch dedicato e riporta il nome.`, {
    label: `migrate:${site}`, phase: 'Migrate', schema: DONE, isolation: 'worktree',
  }),
  // Verifica indipendente: un agente diverso controlla il branch prodotto.
  (done, site) => done && done.changed
    ? agent(`Verifica la migrazione di ${site} sul branch ${done.branch}: compila, test del modulo, ` +
            `nessun residuo del vecchio pattern. Se dubbio, real=false.`, {
        label: `verify:${site}`, phase: 'Verify', schema: VERDICT,
      }).then(v => ({ site, ...done, verdict: v }))
    : { site, ...done, verdict: null },
)

const ok = results.filter(Boolean).filter(r => r.verdict && r.verdict.real)
const failed = sites.filter(s => !ok.some(r => r.site === s))
if (failed.length) log(`da rivedere a mano: ${failed.length} siti`)   // niente cap silenziosi
return { ok, failed }
```

### 4.4 Review per file + agente finale che deduplica e ordina

```js
export const meta = {
  name: 'review-files',
  description: 'Review indipendente per file, poi un agente deduplica e ordina per severità',
  phases: [{ title: 'Review' }, { title: 'Merge' }],
}

const files = args ?? []

// Qui la barriera è giustificata: il merge ha bisogno di TUTTI i finding insieme.
const reviews = await parallel(files.map(file => () =>
  agent(`Review di ${file}: bug, sicurezza, manutenibilità. Solo problemi concreti.`, {
    label: `review:${file}`, phase: 'Review', schema: FINDINGS,
  }),
))
const all = reviews.filter(Boolean).flatMap(r => r.findings)
if (!all.length) return { report: 'Nessun finding.' }          // early exit: niente agente di merge

phase('Merge')
const report = await agent(
  `Questi sono i finding di più reviewer indipendenti:\n${JSON.stringify(all)}\n` +
  `Unisci i duplicati (stesso problema, anche se descritto diversamente), ordina per severità ` +
  `e poi per file, e scrivi un report markdown conciso.`,
  { label: 'merge' },
)
return { report, raw: all.length }
```

### 4.5 Ricerca multi-fonte con cross-check e voto (stile `/deep-research`)

```js
export const meta = {
  name: 'multi-source-research',
  description: 'Ricerca su più angoli, estrazione di affermazioni, voto avversariale a 3, sintesi citata',
  phases: [{ title: 'Search' }, { title: 'Verify' }, { title: 'Synthesize' }],
}

const question = args
const ANGLES = ['documentazione ufficiale', 'issue e changelog', 'esperienze pratiche', 'critiche e limiti']
const CLAIMS = {
  type: 'object',
  properties: {
    claims: { type: 'array', items: {
      type: 'object',
      properties: { claim: { type: 'string' }, source: { type: 'string' } },
      required: ['claim', 'source'],
    } },
  },
  required: ['claims'],
}
const REFUTE = {
  type: 'object',
  properties: { refuted: { type: 'boolean' }, why: { type: 'string' } },
  required: ['refuted', 'why'],
}

const perAngle = await pipeline(
  ANGLES,
  angle => agent(`Domanda: ${question}\nCerca sul web dall'angolo "${angle}", leggi le fonti migliori ` +
                 `ed estrai affermazioni verificabili, ognuna con URL.`, {
    label: `search:${angle}`, phase: 'Search', schema: CLAIMS,
  }),
  // Ogni affermazione: 3 scettici indipendenti che provano a confutarla.
  res => parallel((res?.claims ?? []).map(c => () =>
    parallel([1, 2, 3].map(n => () =>
      agent(`Prova a confutare: "${c.claim}" (fonte: ${c.source}). Cerca prove contrarie. ` +
            `Se non trovi conferme indipendenti, refuted=true.`, {
        label: `refute#${n}`, phase: 'Verify', schema: REFUTE,
      }),
    )).then(votes => ({ ...c, survives: votes.filter(Boolean).filter(v => !v.refuted).length >= 2 })),
  )),
)

const surviving = perAngle.flat().filter(Boolean).filter(c => c.survives)
phase('Synthesize')
const report = await agent(
  `Domanda: ${question}\nAffermazioni sopravvissute alla verifica:\n${JSON.stringify(surviving)}\n` +
  `Unisci i duplicati semantici e scrivi un report con citazioni. Dichiara cosa resta incerto.`,
  { label: 'synthesize' },
)
return { report, kept: surviving.length }
```

### 4.6 Ricerca a round finché non emergono elementi nuovi (loop-until-dry)

```js
export const meta = {
  name: 'discover-until-dry',
  description: 'Round di ricerca paralleli finché due round di fila non portano nulla di nuovo',
  phases: [{ title: 'Discover' }],
}

const target = args
const ITEMS = {
  type: 'object',
  properties: { items: { type: 'array', items: {
    type: 'object',
    properties: { key: { type: 'string' }, detail: { type: 'string' } },
    required: ['key', 'detail'],
  } } },
  required: ['items'],
}
const LENSES = ['per contenitore/directory', 'per contenuto/grep', 'per entità/nome', 'per storia/git log']
const MAX_ROUNDS = 6                                  // tetto anche se non si asciuga mai

const seen = new Map()
let dry = 0
let round = 0
while (dry < 2 && round < MAX_ROUNDS) {
  round++
  const known = [...seen.keys()]
  const found = (await parallel(LENSES.map(lens => () =>
    agent(`Trova in "${target}" elementi rilevanti cercando ${lens}. ` +
          `Già noti (non ripeterli): ${JSON.stringify(known)}`, {
      label: `r${round}:${lens}`, phase: 'Discover', schema: ITEMS,
    }),
  ))).filter(Boolean).flatMap(r => r.items)

  // Dedup in codice, non con un agente. Contro TUTTO il visto, non solo i confermati,
  // altrimenti gli scartati ricompaiono ad ogni round e il loop non converge.
  const fresh = found.filter(i => !seen.has(i.key))
  fresh.forEach(i => seen.set(i.key, i))
  dry = fresh.length ? 0 : dry + 1
  log(`round ${round}: ${fresh.length} nuovi, ${seen.size} totali`)
}
if (dry < 2) log(`fermato al tetto di ${MAX_ROUNDS} round: la lista potrebbe non essere completa`)
return { items: [...seen.values()], rounds: round }
```

### 4.7 Piano da più angolazioni, poi confronto (judge panel)

```js
export const meta = {
  name: 'plan-panel',
  description: 'Piani indipendenti da angolazioni diverse, valutati da giudici, sintesi dal migliore',
  phases: [{ title: 'Draft' }, { title: 'Judge' }, { title: 'Synthesize' }],
}

const goal = args
const ANGLES = [
  { key: 'mvp', prompt: 'il percorso minimo che porta valore subito' },
  { key: 'risk', prompt: 'ridurre prima i rischi più grossi (dati, rollback, sicurezza)' },
  { key: 'ops', prompt: 'manutenzione a lungo termine e operatività' },
]
const SCORE = {
  type: 'object',
  properties: { score: { type: 'number' }, strengths: { type: 'string' }, gaps: { type: 'string' } },
  required: ['score', 'strengths', 'gaps'],
}

// Bozza e giudizio in pipeline: ogni piano viene giudicato appena pronto.
const judged = await pipeline(
  ANGLES,
  a => agent(`Obiettivo: ${goal}\nScrivi un piano a passi ottimizzando per ${a.prompt}.`, {
    label: `draft:${a.key}`, phase: 'Draft',
  }),
  (plan, a) => agent(`Valuta da 1 a 10 questo piano per l'obiettivo "${goal}":\n${plan}`, {
    label: `judge:${a.key}`, phase: 'Judge', schema: SCORE,
  }).then(s => ({ key: a.key, plan, ...s })),
)

const ranked = judged.filter(Boolean).sort((x, y) => y.score - x.score)
phase('Synthesize')
const final = await agent(
  `Piano vincente:\n${ranked[0].plan}\n\nAltri piani con punti di forza:\n` +
  ranked.slice(1).map(r => `- ${r.key}: ${r.strengths}`).join('\n') +
  `\n\nScrivi il piano finale partendo dal vincente e innestando le idee migliori degli altri.`,
  { label: 'synthesize' },
)
return { final, ranking: ranked.map(r => ({ key: r.key, score: r.score })) }
```

## 5. Limiti e costi

- **Concorrenza:** al massimo 16 agenti in contemporanea per run; si alza con `CLAUDE_CODE_WORKFLOW_MAX_CONCURRENT_AGENTS` (1-256). Utile per fan-out limitati dall'inferenza, non è un modo per spendere meno.
- **Dimensioni:** al massimo 4096 elementi per `parallel()` o `pipeline()` e 1000 agenti per run.
- **Avviso `Large workflow`:** compare sopra i 25 agenti o 1,5M di token stimati.
- **Dimensione di riferimento:** `/config workflowSizeGuideline=small|medium|large` (sui piani Pro il default è `small`; `medium` corrisponde a circa 10 agenti).
- **Prima un campione:** lancia lo script su 3-5 elementi, leggi i risultati, sistema prompt e schemi, poi la lista completa. Correggere un prompt dopo 200 agenti costa 200 agenti.
- **Stage economici:** `effort: 'low'` per stage meccanici (eseguire un check, estrarre dati); `model` più piccolo solo quando sei sicuro che basti. Riserva effort alti a verifica e giudizio.
- **Scala a quanto chiesto:** "trova qualche bug" → pochi finder, voto singolo; "audit approfondito" → più finder, voto avversariale a 3-5, sintesi.
- **Niente cap silenziosi:** se lo script taglia (top-N, sampling, tetto di round), dichiaralo con `log()`.
- **Budget:** se l'utente indica un target (es. "+500k"), usa `budget.total`/`budget.remaining()`; senza target `remaining()` è `Infinity`, quindi un loop guidato solo dal budget andrebbe fino al tetto di 1000 agenti.

## 6. Gestione delle run

**Monitoraggio:** `/workflows` mostra le run attive, gli agenti, le chiamate ai tool e gli output.

| Tasto | Azione |
|---|---|
| `p` | Pausa / ripresa |
| `x` | Stop della run |
| `r` | Riavvio dell'agente selezionato |
| `s` | Salva lo script come workflow riusabile |

**Resume:** si riparte da una run precedente (`resumeFromRunId`, solo nella
stessa sessione, fermando prima la run vecchia). Le chiamate `agent()` già
completate con prompt e opzioni **invariati** vengono rigiocate dalla cache
istantaneamente; quelle modificate, fallite o nuove vengono rieseguite. In
pratica: se cambi un agente, anche tutti quelli il cui prompt dipende dal suo
output cambiano e ripartono. Per questo lo script deve essere deterministico
(niente `Date.now()`/`Math.random()`). Utile per rifare il post-processing
finale senza ripagare il fan-out.

**Stalli:** un agente senza progressi viene riavviato automaticamente fino a
6 tentativi; per agenti legittimamente lenti `stallMs` allunga la finestra
(vedi nota sopra: non documentato). Se si raggiunge il limite d'uso la run va
in pausa e riparte da sola al reset.

**Permessi:** prima di una run lunga aggiungi alle allow rule
(`.claude/settings.json` o `settings.local.json`) i tool che gli agenti
useranno, altrimenti la run si blocca su un prompt per ogni agente. Con `-p` o
l'SDK aggiungi anche `Workflow` o `Workflow(<name>)`. In questo repo, le allow
rule non devono mai coprire comandi distruttivi su infrastruttura reale
(`tofu apply`, `run.sh` di Ansible, `ssh` verso i nodi): quelli restano manuali.

## 7. Salvataggio e riuso

- **Dove:** `.claude/workflows/<name>.js` (progetto, versionato con il repo) oppure `~/.claude/workflows/<name>.js` (personale).
- **Come si lancia:** `/<name> <input>`, oppure chiedendo a Claude di eseguire il workflow `<name>`; l'input arriva allo script come `args`.
- **Dopo una modifica:** `/reload-skills` perché la nuova versione venga caricata.
- **Durante l'iterazione:** ogni invocazione salva lo script nella directory di sessione e ne restituisce il path; per correggerlo si modifica quel file e si rilancia con `scriptPath`, invece di reinviare tutto lo script.
- **Composizione:** un workflow salvato si può chiamare da un altro con `workflow('<name>', args)`.
- **Distribuzione:** in un plugin, dentro la cartella `workflows/` del plugin.
- **Regola d'oro del repo:** un workflow salvato è codice pubblicato come gli altri — prima del commit l'autore deve poterlo spiegare riga per riga, e i prompt non devono contenere segreti, IP o id di risorse reali.

## 8. Checklist operativa

1. **Serve davvero?** Più di 3 sottotask omogenei, verifica incrociata, o orchestrazione da ripetere. Altrimenti subagent o lavoro inline.
2. **Scopri la lista di lavoro inline** (file, servizi, fonti) e stima: elementi × agenti per elemento = agenti totali.
3. **Definisci le fasi** e per ognuna: cosa entra, cosa esce (schema), che effort serve. Decidi dove serve davvero una barriera.
4. **Scrivi lo script** partendo dal pattern più vicino; `meta` letterale, niente non-determinismo, `null` filtrati, cap dichiarati con `log()`.
5. **Permessi:** allow rule per i tool degli agenti (e `Workflow` se `-p`/SDK).
6. **Prova su un campione** di 3-5 elementi; leggi il journal per agente se il risultato è vuoto o strano.
7. **Lancia** sulla lista completa e segui da `/workflows`.
8. **Verifica** il risultato: a campione, i finding confermati sono reali? quelli scartati erano davvero falsi? Se serve, ritocca e usa il resume.
9. **Salva** in `.claude/workflows/` se lo rifarai, `/reload-skills`, e committa dopo averlo riletto.
