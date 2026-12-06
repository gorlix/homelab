export const meta = {
  name: 'file-audit',
  description: 'Audit di una lista di file passata in args, verifica indipendente di ogni finding, report unico',
  whenToUse: 'Quando hai una lista esplicita di file da controllare (config, compose, playbook, script) e vuoi solo finding confermati da un secondo agente',
  phases: [
    { title: 'Audit', detail: 'un agente per file, finding strutturati' },
    { title: 'Verify', detail: 'un secondo agente per file prova a confutare ogni finding' },
    { title: 'Report', detail: 'un agente deduplica, ordina per severita e scrive il report' },
  ],
}

// Input accettati:
//   /file-audit ["docker-compose/karakeep/docker-compose.yml", "renovate.json"]
//   /file-audit { "files": [...], "focus": "solo segreti impliciti" }
const input = Array.isArray(args) ? { files: args } : (args || {})
const MAX_FILES = 100
const unique = [...new Set((input.files || []).map(String))]
const files = unique.slice(0, MAX_FILES)
const focus = input.focus ||
  'correttezza, sicurezza (segreti in chiaro, anche impliciti: IP pubblici, MAC, ' +
  'coordinate, id di risorse reali), configurazioni rischiose, manutenibilita'

if (!files.length) {
  log('Nessun file in args: niente da fare.')
  return { error: 'args deve essere un array di path o { files: [...] }' }
}
if (unique.length > MAX_FILES) {
  log(`Lista troncata: audit sui primi ${MAX_FILES} file, ${unique.length - MAX_FILES} esclusi`)
}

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
          line: { type: 'number' },
          severity: { type: 'string', enum: ['high', 'medium', 'low'] },
          detail: { type: 'string' },
        },
        required: ['id', 'title', 'severity', 'detail'],
      },
    },
  },
  required: ['findings'],
}

const VERDICTS = {
  type: 'object',
  properties: {
    verdicts: {
      type: 'array',
      items: {
        type: 'object',
        properties: {
          id: { type: 'string' },
          real: { type: 'boolean' },
          reason: { type: 'string' },
        },
        required: ['id', 'real', 'reason'],
      },
    },
  },
  required: ['verdicts'],
}

// pipeline: ogni file passa alla verifica appena il suo audit e' finito,
// senza aspettare gli altri file.
const perFile = await pipeline(
  files,

  file => agent(
    `Fai l'audit del file ${file} (leggilo tu). Focus: ${focus}.\n` +
    `Riporta solo problemi concreti e specifici di questo file, con numero di riga quando possibile. ` +
    `Niente consigli di stile generici. Se il file non esiste, restituisci findings vuoto. ` +
    `Dai a ogni finding un id breve e unico nel file (F1, F2, ...).`,
    { label: `audit:${file}`, phase: 'Audit', schema: FINDINGS },
  ),

  (audit, file) => {
    const findings = (audit && audit.findings) || []
    // Nessun finding: niente agente di verifica, si risparmia una chiamata.
    if (!findings.length) return { file, confirmed: [], rejected: [] }
    return agent(
      `Sei un revisore scettico e indipendente. Rileggi tu il file ${file} e, per ognuno di questi ` +
      `finding, prova a confutarlo: e' davvero un problema, la riga e' giusta, la severita' e' sensata?\n` +
      `${JSON.stringify(findings)}\n` +
      `real=true solo se lo confermi leggendo il file. Nel dubbio real=false. Un verdetto per id.`,
      { label: `verify:${file}`, phase: 'Verify', schema: VERDICTS },
    ).then(v => {
      const byId = new Map(((v && v.verdicts) || []).map(x => [x.id, x]))
      const tagged = findings.map(f => ({ ...f, file, verdict: byId.get(f.id) || null }))
      return {
        file,
        confirmed: tagged.filter(f => f.verdict && f.verdict.real),
        // Senza verdetto conta come non confermato, ma resta visibile nel risultato.
        rejected: tagged.filter(f => !(f.verdict && f.verdict.real)),
      }
    })
  },
)

const done = perFile.filter(Boolean)
const failed = files.filter(f => !done.some(d => d.file === f))
if (failed.length) log(`${failed.length} file senza risultato (agente fallito o saltato)`)

const confirmed = done.flatMap(d => d.confirmed)
const rejected = done.flatMap(d => d.rejected)
log(`${confirmed.length} finding confermati, ${rejected.length} scartati`)

// Barriera giustificata: il report ha bisogno di tutti i finding insieme.
phase('Report')
const report = confirmed.length
  ? await agent(
      `Scrivi un report markdown in italiano, senza emoji, a partire da questi finding confermati ` +
      `da un audit con verifica indipendente:\n${JSON.stringify(confirmed)}\n` +
      `Unisci i duplicati (stesso problema in piu' file -> una voce con tutti i file), ordina per ` +
      `severita' (high, medium, low) e poi per file. Per ogni voce: titolo, file:riga, perche' e' un ` +
      `problema, correzione suggerita. In fondo una riga con quanti finding sono stati scartati ` +
      `in verifica (${rejected.length}) e i file senza risultato: ${JSON.stringify(failed)}.`,
      { label: 'report', phase: 'Report', effort: 'low' },
    )
  : `Nessun finding confermato su ${done.length} file. Scartati in verifica: ${rejected.length}.` +
    (failed.length ? ` File senza risultato: ${failed.join(', ')}.` : '')

return { report, confirmed, rejected, failed, audited: done.length }
