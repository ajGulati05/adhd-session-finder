import { atom, read, update } from 'claude-code'
import type { EngineInterface as Engine, Register } from 'claude-code'

import type { Notice, SessionRow } from '../types'

const PANE = 'session-finder'
const TITLE = 'Sessions'
const REFRESH_MS = 3000
const TAIL_BYTES = [256 * 1024, 1024 * 1024]
const PROMPT_CHARS = 70
const STALE_MS = 24 * 60 * 60 * 1000
const ASKS_PERMISSION = new Set(['permission_prompt', 'elicitation_dialog'])

// Change the shape tag when SessionRow's fields change.
const rows = atom({ plugin: 'session-finder', key: 'rows' } as const, [], {
  shape: 'rows-4',
})
const notice = atom({ plugin: 'session-finder', key: 'notice' } as const, null)
const now = atom({ plugin: 'session-finder', key: 'now' } as const, 0)
const expanded = atom({ plugin: 'session-finder', key: 'expanded' } as const, [] as string[])

type Group = { repo: string; rows: SessionRow[] }
type Elements = ReturnType<Engine['ui']['resolve']>
type GitLocation = { head: string; root: string }
type Waiting = SessionRow['waiting']
type SharedState = Pick<SessionRow, 'waiting' | 'waitingAt' | 'waitingText' | 'seenAt' | 'tabId'>

function asNumber(value: unknown): number {
  return typeof value === 'number' ? value : 0
}

function baseName(path: string): string {
  return path.split('/').filter(Boolean).pop() ?? path
}

function parseSession(text: string, selfId: string): SessionRow | null {
  const raw: unknown = JSON.parse(text)
  if (typeof raw !== 'object' || raw === null) return null
  const data = raw as Record<string, unknown>
  const pid = data['pid']
  const sessionId = data['sessionId']
  const cwd = data['cwd']
  if (typeof pid !== 'number' || typeof sessionId !== 'string' || typeof cwd !== 'string') {
    return null
  }
  const startedAt = asNumber(data['startedAt'])
  return {
    pid,
    sessionId,
    name: typeof data['name'] === 'string' ? data['name'] : '(unnamed)',
    repo: baseName(cwd),
    branch: '',
    cwd,
    status: typeof data['status'] === 'string' ? data['status'] : 'unknown',
    isSelf: sessionId === selfId,
    startedAt,
    activeAt: asNumber(data['statusUpdatedAt']) || asNumber(data['updatedAt']) || startedAt,
    lastPrompt: '',
    waiting: '',
    waitingAt: 0,
    waitingText: '',
    seenAt: 0,
    tabId: '',
  }
}

function parseWaiting(text: string): Pick<SessionRow, 'waiting' | 'waitingAt' | 'waitingText'> {
  const none = { waiting: '' as Waiting, waitingAt: 0, waitingText: '' }
  if (!text) return none
  const data = JSON.parse(text) as Record<string, unknown>
  const waiting = data['waiting']
  if (waiting !== 'permission' && waiting !== 'done') return none
  const message = data['message']
  return {
    waiting,
    waitingAt: asNumber(data['at']),
    waitingText: typeof message === 'string' ? message : '',
  }
}

function findLastPrompt(tail: string): string {
  const lines = tail.split('\n')
  for (let i = lines.length - 1; i >= 0; i -= 1) {
    const line = lines[i] ?? ''
    if (!line.includes('"type":"last-prompt"')) continue
    try {
      const record: unknown = JSON.parse(line)
      const prompt = (record as Record<string, unknown>)['lastPrompt']
      if (typeof prompt === 'string') return prompt.replace(/\s+/g, ' ').trim()
    } catch {
      // The first line of a tail read is usually cut in half.
      continue
    }
  }
  return ''
}

function parseGitFile(text: string, dir: string): GitLocation | null {
  const match = /^gitdir:\s*(.+)$/m.exec(text)
  const target = match?.[1]?.trim()
  if (!target) return null
  const gitDir = target.startsWith('/') ? target : `${dir}/${target}`
  const at = gitDir.indexOf('/.git/worktrees/')
  return { head: `${gitDir}/HEAD`, root: at >= 0 ? gitDir.slice(0, at) : dir }
}

function branchFromHead(text: string): string {
  const head = text.trim()
  if (head.startsWith('ref: refs/heads/')) return head.slice('ref: refs/heads/'.length)
  if (head.startsWith('ref: ')) return head.slice('ref: '.length)
  return head.slice(0, 7)
}

function shortText(text: string, max: number): string {
  return text.length <= max ? text : `${text.slice(0, max - 1)}…`
}

function age(ms: number): string {
  const minutes = Math.floor(Math.max(0, ms) / 60000)
  if (minutes < 1) return 'now'
  if (minutes < 60) return `${minutes}m`
  const hours = Math.floor(minutes / 60)
  if (hours < 24) return `${hours}h`
  return `${Math.floor(hours / 24)}d`
}

function needsYou(row: SessionRow): boolean {
  return !row.isSelf && row.waiting !== '' && row.seenAt < row.waitingAt
}

function isStale(row: SessionRow, at: number): boolean {
  return row.status !== 'busy' && at - row.activeAt > STALE_MS
}

function statusMark(row: SessionRow, at: number): string {
  if (needsYou(row)) return '◆'
  if (row.status === 'busy') return '●'
  if (isStale(row, at)) return '◌'
  return '○'
}

function groupByRepo(list: SessionRow[]): Group[] {
  const groups: Group[] = []
  for (const row of list) {
    const last = groups.at(-1)
    if (last && last.repo === row.repo) last.rows.push(row)
    else groups.push({ repo: row.repo, rows: [row] })
  }
  return groups
}

function groupSummary(list: SessionRow[]): string {
  const counts = new Map<string, number>()
  for (const row of list) counts.set(row.name, (counts.get(row.name) ?? 0) + 1)
  const names = [...counts].map(([name, count]) => (count > 1 ? `${name} ×${count}` : name))
  return shortText(names.join(', '), PROMPT_CHARS)
}

function groupStatus(list: SessionRow[]): string {
  const busy = list.filter(row => row.status === 'busy').length
  const self = list.some(row => row.isSelf) ? ' · this one' : ''
  return `${list.length} sessions${busy ? ` · ${busy} busy` : ''}${self}`
}

function focusNotice(name: string, output: string): string {
  const [how = '', ...rest] = output.trim().split(' ')
  if (how === 'app') return `Brought ${rest.join(' ')} to the front. It cannot focus one terminal.`
  if (how === 'ghostty-title') return `Focused: ${name} (matched by title)`
  return `Focused: ${name}`
}

let sessionsDir = ''
let projectsDir = ''
let stateDir = ''
let selfId = ''
let isOpen = false
let ownWaiting: Waiting = ''
let tick: { cancel: () => void } | null = null
const promptCache = new Map<string, { mtimeMs: number; prompt: string }>()
const gitCache = new Map<string, GitLocation | null>()

function transcriptPath(row: SessionRow): string {
  return `${projectsDir}/${row.cwd.replace(/[^A-Za-z0-9]/g, '-')}/${row.sessionId}.jsonl`
}

async function readOptional($: Engine, path: string): Promise<string> {
  return (await $.fs.exists(path)) ? (await $.fs.read(path)).trim() : ''
}

async function writeOwnState($: Engine, waiting: Waiting, message: string): Promise<void> {
  ownWaiting = waiting
  const path = `${stateDir}/state/${await $.session.id()}.json`
  try {
    const at = await $.clock.now()
    await $.fs.write(path, JSON.stringify({ waiting: waiting || null, at, message }))
  } catch (error) {
    $.ui.log(`session-finder: could not write ${path}: ${String(error)}`)
  }
}

async function clearPermission($: Engine): Promise<void> {
  if (ownWaiting === 'permission') await writeOwnState($, '', '')
}

async function livePids($: Engine, pids: number[]): Promise<Set<number>> {
  if (pids.length === 0) return new Set()
  const { stdout } = await $.process.run(['ps', '-o', 'pid=', '-p', pids.join(',')])
  return new Set(
    stdout
      .split('\n')
      .map(line => Number(line.trim()))
      .filter(pid => pid > 0),
  )
}

async function lastPrompt($: Engine, row: SessionRow): Promise<string> {
  const path = transcriptPath(row)
  if (!(await $.fs.exists(path))) return ''
  const { size, mtimeMs } = await $.fs.stat(path)
  const cached = promptCache.get(row.sessionId)
  if (cached && cached.mtimeMs === mtimeMs) return cached.prompt
  let prompt = ''
  for (const bytes of TAIL_BYTES) {
    const offset = Math.max(0, size - bytes)
    prompt = findLastPrompt(await $.fs.read(path, { offset, length: size - offset }))
    if (prompt || offset === 0) break
  }
  promptCache.set(row.sessionId, { mtimeMs, prompt })
  return prompt
}

async function gitLocation($: Engine, cwd: string): Promise<GitLocation | null> {
  const cached = gitCache.get(cwd)
  if (cached !== undefined) return cached
  let found: GitLocation | null = null
  for (let dir = cwd; dir.length > 0; dir = dir.slice(0, dir.lastIndexOf('/'))) {
    const dotGit = `${dir}/.git`
    if (!(await $.fs.exists(dotGit))) continue
    const { kind } = await $.fs.stat(dotGit)
    if (kind === 'dir') found = { head: `${dotGit}/HEAD`, root: dir }
    if (kind === 'file') found = parseGitFile(await $.fs.read(dotGit), dir)
    break
  }
  gitCache.set(cwd, found)
  return found
}

async function sharedState($: Engine, sessionId: string): Promise<SharedState> {
  let waiting = parseWaiting('')
  try {
    waiting = parseWaiting(await readOptional($, `${stateDir}/state/${sessionId}.json`))
  } catch {
    // The owning session may be mid-write; the next refresh reads it whole.
    waiting = parseWaiting('')
  }
  const seenAt = Number(await readOptional($, `${stateDir}/seen/${sessionId}`)) || 0
  const tabId = await readOptional($, `${stateDir}/tabs/${sessionId}`)
  return { ...waiting, seenAt, tabId }
}

async function enrich($: Engine, row: SessionRow): Promise<SessionRow> {
  let result: SessionRow = { ...row, ...(await sharedState($, row.sessionId)) }
  try {
    const git = await gitLocation($, row.cwd)
    if (git) {
      const branch = branchFromHead(await $.fs.read(git.head))
      result = { ...result, repo: baseName(git.root), branch }
    }
  } catch {
    // A repo can be mid-checkout or unreadable; the row still lists under its folder name.
    gitCache.delete(row.cwd)
  }
  try {
    result = { ...result, lastPrompt: await lastPrompt($, row) }
  } catch {
    // A transcript can be rotated or unreadable; the row still lists without a prompt.
    promptCache.delete(row.sessionId)
  }
  return result
}

async function refresh($: Engine): Promise<void> {
  const entries = await $.fs.list(sessionsDir)
  const found: SessionRow[] = []
  for (const entry of entries) {
    if (entry.kind !== 'file' || !entry.name.endsWith('.json')) continue
    try {
      const row = parseSession(await $.fs.read(`${sessionsDir}/${entry.name}`), selfId)
      if (row) found.push(row)
    } catch {
      // A session file can vanish or be half-written between list and read.
      continue
    }
  }
  const alive = await livePids($, found.map(row => row.pid))
  const live: SessionRow[] = []
  for (const row of found) {
    if (alive.has(row.pid)) live.push(await enrich($, row))
  }
  live.sort((a, b) => a.repo.localeCompare(b.repo) || a.name.localeCompare(b.name))
  const at = await $.clock.now()
  await update($, rows, () => live)
  await update($, now, () => at)
}

async function focus($: Engine, row: SessionRow): Promise<void> {
  const script = `${$.plugin.root}/scripts/focus.applescript`
  const argv = ['osascript', script, String(row.pid), row.name, row.cwd, row.tabId]
  const ran = await $.process.run(argv)
  if (ran.exitCode !== 0) {
    const reason = ran.stderr.trim() || `osascript exit ${ran.exitCode}`
    await update($, notice, () => ({ text: `Could not focus "${row.name}": ${reason}`, isError: true }))
    return
  }
  const [how, terminalId] = ran.stdout.trim().split(' ')
  if (how === 'ghostty' && terminalId) {
    await $.fs.write(`${stateDir}/tabs/${row.sessionId}`, terminalId)
  }
  if (row.waiting) await $.fs.write(`${stateDir}/seen/${row.sessionId}`, String(row.waitingAt))
  await update($, notice, () => ({ text: focusNotice(row.name, ran.stdout), isError: false }))
  await refresh($)
}

async function toggle($: Engine, repo: string): Promise<void> {
  await update($, expanded, open =>
    open.includes(repo) ? open.filter(name => name !== repo) : [...open, repo],
  )
}

function details(row: SessionRow, at: number): string {
  const parts: string[] = []
  if (needsYou(row) && row.waiting === 'permission') {
    parts.push(`needs permission${row.waitingText ? `: ${shortText(row.waitingText, 50)}` : ''}`)
  }
  if (row.branch) parts.push(`⎇ ${row.branch}`)
  parts.push(`active ${age(at - row.activeAt)}`, `started ${age(at - row.startedAt)}`)
  if (row.lastPrompt) parts.push(`“${shortText(row.lastPrompt, PROMPT_CHARS)}”`)
  return parts.join(' · ')
}

function sessionRow($: Engine, ui: Elements, row: SessionRow, at: number, indent: string) {
  const { Box, Button, Text } = ui
  const mark = statusMark(row, at)
  const stale = isStale(row, at)
  return (
    <Button key={row.sessionId} label={`${row.repo} ${row.name}`} onPress={() => focus($, row)}>
      <Box flexDirection="column">
        <Text dimColor={stale}>
          {indent}
          <Text color={mark === '◆' ? 'yellow' : undefined} dimColor={mark !== '◆'}>
            {mark}{' '}
          </Text>
          {indent ? '' : <Text bold={!stale}>{row.repo} </Text>}
          {row.name}
          <Text dimColor>{row.isSelf ? ' · this one' : ''}</Text>
        </Text>
        <Text dimColor>{`${indent}  ${details(row, at)}`}</Text>
      </Box>
    </Button>
  )
}

function repoGroup($: Engine, ui: Elements, group: Group, at: number, isExpanded: boolean) {
  const { Box, Button, Text } = ui
  const only = group.rows.length === 1 ? group.rows[0] : undefined
  if (only) return sessionRow($, ui, only, at, '')
  return (
    <Box key={`group:${group.repo}`} flexDirection="column">
      <Button key={`repo:${group.repo}`} label={group.repo} onPress={() => toggle($, group.repo)}>
        <Box flexDirection="column">
          <Text>
            <Text dimColor>{isExpanded ? '▾ ' : '▸ '}</Text>
            <Text bold>{group.repo}</Text>
            <Text dimColor> {groupStatus(group.rows)}</Text>
          </Text>
          {!isExpanded && <Text dimColor>{`  ${groupSummary(group.rows)}`}</Text>}
        </Box>
      </Button>
      {isExpanded && group.rows.map(row => sessionRow($, ui, row, at, '  '))}
    </Box>
  )
}

async function openPane($: Engine): Promise<void> {
  isOpen = true
  await refresh($)
  tick ??= $.clock.every(REFRESH_MS, async () => {
    if (isOpen) await refresh($)
  })
  await $.ui.open({ id: PANE, title: TITLE })
}

export const register: Register = on => {
  on('session.start', async ($, e, next) => {
    const home = (await $.process.run(['printenv', 'HOME'])).stdout.trim()
    if (!home) throw new Error('session-finder: HOME is empty, so ~/.claude/sessions cannot be found')
    sessionsDir = `${home}/.claude/sessions`
    projectsDir = `${home}/.claude/projects`
    stateDir = `${home}/.claude/session-finder`
    selfId = await $.session.id()
    await $.command.register({
      name: 'sessions',
      description: 'Show live Claude Code sessions; click one to focus its terminal tab',
    })

    return next(e)
  })

  on('turn.start', async ($, e, next) => {
    if (!e.agentId) await writeOwnState($, '', '')
    return next(e)
  })

  on('turn.complete', async ($, e, next) => {
    const result = await next(e)
    if (!e.agentId) await writeOwnState($, e.isAborted ? '' : 'done', shortText(e.answer, 120))
    return result
  })

  on('classic.Notification', async ($, e, next) => {
    const result = await next(e)
    if (ASKS_PERMISSION.has(e.notification_type)) await writeOwnState($, 'permission', e.message)
    return result
  })

  on('classic.PostToolUse', async ($, e, next) => {
    await clearPermission($)
    return next(e)
  })

  on('classic.PostToolUseFailure', async ($, e, next) => {
    await clearPermission($)
    return next(e)
  })

  on('classic.PermissionDenied', async ($, e, next) => {
    await clearPermission($)
    return next(e)
  })

  on('classic.SessionEnd', async ($, e, next) => {
    const path = `${stateDir}/state/${await $.session.id()}.json`
    if (await $.fs.exists(path)) await $.fs.remove(path)
    return next(e)
  })

  on('command.run', { command: 'sessions' }, async $ => {
    await openPane($)

    return { text: 'Sessions pane opened.' }
  })

  on('ui.close', { id: PANE }, async ($, e, next) => {
    isOpen = false
    tick?.cancel()
    tick = null

    return next(e)
  })

  on('ui.render', { component: 'Pane', requestId: PANE }, async ($, e) => {
    const ui = $.ui.resolve(e)
    const { Box, Text } = ui
    const list = await read($, rows)
    const note: Notice = await read($, notice)
    const at = await read($, now)
    const open = await read($, expanded)
    const waiting = list.filter(needsYou).sort((a, b) => b.waitingAt - a.waitingAt)
    const rest = list.filter(row => !waiting.includes(row))

    return (
      <Box flexDirection="column">
        <Text dimColor>
          {list.length} live{waiting.length ? ` · ${waiting.length} need you` : ''} · click a
          repo to open it, a session to focus its tab
        </Text>
        {note && <Text color={note.isError ? 'red' : 'green'}>{note.text}</Text>}
        {list.length === 0 && <Text dimColor>No live sessions found.</Text>}
        {waiting.length > 0 && <Text color="yellow">Needs you</Text>}
        {waiting.map(row => sessionRow($, ui, row, at, ''))}
        {waiting.length > 0 && rest.length > 0 && <Text dimColor>All sessions</Text>}
        {groupByRepo(rest).map(group => repoGroup($, ui, group, at, open.includes(group.repo)))}
      </Box>
    )
  })
}
