import type { On } from 'claude-code'
import { expect, test } from 'claude-code/testing'

const PANE = {
  plugin: 'session-finder',
  component: 'Pane',
  requestId: 'session-finder',
  props: {
    title: 'Sessions',
    isFocused: false,
    bodyColumns: 100,
    placement: 'dock',
    scroll: { offset: 0, bodyRows: 40 },
    view: {},
  },
} as const

const COMMAND = {
  command: 'sessions',
  args: '',
  origin: { kind: 'composer' },
  presentation: { isFullscreen: false, columns: 120 },
} as const

const NOW = 1_000_000_000
const MINUTE = 60_000
const DAY = 24 * 60 * MINUTE

type Fixture = { pid: number; id: string; cwd: string; name: string; status: string; ago: number }

function session(f: Fixture) {
  return JSON.stringify({
    pid: f.pid,
    sessionId: f.id,
    cwd: f.cwd,
    name: f.name,
    status: f.status,
    startedAt: NOW - 3 * DAY,
    statusUpdatedAt: NOW - f.ago,
  })
}

function transcript(sessionId: string, prompt: string) {
  return [
    'cut-off half of an earlier line"}',
    JSON.stringify({ type: 'user', message: { content: 'older prompt' } }),
    JSON.stringify({ type: 'last-prompt', lastPrompt: 'older prompt', sessionId }),
    JSON.stringify({ type: 'last-prompt', lastPrompt: prompt, sessionId }),
    JSON.stringify({ type: 'assistant', message: { content: [] } }),
    '',
  ].join('\n')
}

function waiting(kind: string, ago: number, message = '') {
  return JSON.stringify({ waiting: kind, at: NOW - ago, message })
}

const BUG = 'Checkout bug'
const ASK = 'Claude needs your permission to use Bash'
const CODE = '/home/me/code'
const SESSIONS = '/home/me/.claude/sessions'
const STATE = '/home/me/.claude/session-finder'
const FIXTURES: Fixture[] = [
  { pid: 101, id: 'aaa', cwd: `${CODE}/docs`, name: 'Add dir command', status: 'busy', ago: 4 * MINUTE },
  { pid: 202, id: 'bbb', cwd: `${CODE}/data`, name: 'Database setup', status: 'idle', ago: 4 * MINUTE },
  { pid: 303, id: 'dead', cwd: `${CODE}/old`, name: 'Exited session', status: 'idle', ago: 4 * MINUTE },
  { pid: 505, id: 'eee', cwd: `${CODE}/shop`, name: BUG, status: 'idle', ago: 45 * MINUTE },
  { pid: 606, id: 'fff', cwd: `${CODE}/shop`, name: BUG, status: 'busy', ago: 4 * MINUTE },
  { pid: 707, id: 'ggg', cwd: `${CODE}/shop-wt/sub`, name: 'Checkout hotfix', status: 'busy', ago: 4 * MINUTE },
  { pid: 808, id: 'hhh', cwd: `${CODE}/api`, name: 'Review PR', status: 'idle', ago: 2 * MINUTE },
  { pid: 909, id: 'iii', cwd: `${CODE}/legacy`, name: 'Old work', status: 'idle', ago: 2 * DAY },
  { pid: 1010, id: 'jjj', cwd: `${CODE}/infra`, name: 'Terraform plan', status: 'busy', ago: MINUTE },
]

const BASE: Record<string, string> = {
  [`${SESSIONS}/404.json`]: '{ half-written',
  '/home/me/.claude/projects/-home-me-code-shop/eee.jsonl': transcript('eee', 'fix the cart total'),
  '/home/me/.claude/projects/-home-me-code-shop/fff.jsonl': transcript(
    'fff',
    'update the cart, checkout and receipt pages and then check that the totals still match',
  ),
  [`${CODE}/docs/.git/HEAD`]: 'ref: refs/heads/main\n',
  [`${CODE}/shop/.git/HEAD`]: 'ref: refs/heads/master\n',
  [`${CODE}/shop-wt/.git`]: `gitdir: ${CODE}/shop/.git/worktrees/shop-wt\n`,
  [`${CODE}/shop/.git/worktrees/shop-wt/HEAD`]: 'ref: refs/heads/fix-cart\n',
  [`${CODE}/legacy/.git/HEAD`]: '3f2a9c1d0b7e6a5f4e3d2c1b0a9f8e7d6c5b4a39\n',
  [`${STATE}/state/hhh.json`]: waiting('done', 2 * MINUTE),
  [`${STATE}/state/jjj.json`]: waiting('permission', MINUTE, ASK),
  [`${STATE}/state/fff.json`]: waiting('done', 10 * MINUTE),
  [`${STATE}/seen/fff`]: String(NOW - 10 * MINUTE),
  [`${STATE}/state/iii.json`]: '{ half-wri',
}
for (const f of FIXTURES) BASE[`${SESSIONS}/${f.pid}.json`] = session(f)
const DIRS = new Set([`${CODE}/docs/.git`, `${CODE}/shop/.git`, `${CODE}/legacy/.git`])

type Ran = { exitCode: number; stdout: string; stderr: string }

function ran(exitCode: number, stdout: string, stderr = '') {
  return { value: { exitCode, stdout, stderr, isStdoutTruncated: false, isStderrTruncated: false } }
}

function stubFs(on: On, files: Record<string, string>) {
  const file = (path: string): string => {
    const text = files[path]
    if (text === undefined) throw new Error(`no file ${path}`)
    return text
  }
  on('fs.list', () => ({
    value: Object.keys(files)
      .filter(path => path.startsWith(`${SESSIONS}/`))
      .map(path => ({ name: path.split('/').pop() ?? path, kind: 'file' as const, size: 1, mtimeMs: 0, isLink: false })),
  }))
  on('fs.exists', (_, e) => ({ value: e.path in files || DIRS.has(e.path) }))
  on('fs.stat', (_, e) => ({
    value: DIRS.has(e.path)
      ? { kind: 'dir' as const, size: 0, mtimeMs: 1, isLink: false }
      : { kind: 'file' as const, size: file(e.path).length, mtimeMs: 1, isLink: false },
  }))
  on('fs.read', (_, e) => {
    const text = file(e.path)
    const offset = e.offset ?? 0
    const length = e.length ?? text.length
    return { value: text.slice(offset, offset + length) }
  })
  on('fs.write', (_, e) => {
    files[e.path] = e.text
    return { value: undefined }
  })
  on('fs.remove', (_, e) => {
    delete files[e.path]
    return { value: undefined }
  })
}

function setup(on: On, osascript: Ran) {
  const calls: string[][] = []
  const files = { ...BASE }
  on('session.id', () => ({ value: 'bbb' }))
  on('command.register', () => ({ value: { command: 'sessions' } }))
  on('ui.open', () => ({ value: { isPlaced: true } }))
  on('clock.every', () => ({ value: undefined }))
  on('clock.now', () => ({ value: NOW }))
  on('session.start', (_, e) => ({ cwd: e.cwd }))
  stubFs(on, files)
  on('process.run', (_, e) => {
    calls.push([...e.argv])
    const [cmd] = e.argv
    if (cmd === 'printenv') return ran(0, '/home/me\n')
    if (cmd === 'ps') return ran(0, FIXTURES.filter(f => f.id !== 'dead').map(f => `  ${f.pid}`).join('\n'))
    return ran(osascript.exitCode, osascript.stdout, osascript.stderr)
  })
  return { calls, files }
}

function lastFocus(calls: string[][]) {
  return calls.filter(argv => argv[0] === 'osascript').at(-1)?.slice(2)
}

const OK = { exitCode: 0, stdout: 'ghostty T-1\n', stderr: '' }
const START = { cwd: '/', surface: 'terminal', isInteractive: true } as const

test('lists live sessions, skips dead and broken ones, focuses on press', async ($, on) => {
  const { calls } = setup(on, OK)
  await $.session.start(START)
  await $.command.run(COMMAND)

  for (const surface of ['terminal', 'desktop'] as const) {
    const ui = await $.ui.mount({ ...PANE, surface })
    expect((await ui.find({ type: 'Text', text: /live/ }))?.text).toContain('8 live · 2 need you')
    expect(await ui.find({ type: 'Text', text: /Exited session/ })).toBeUndefined()
    expect((await ui.find({ type: 'Text', text: /this one/ }))?.text).toContain('Database setup')

    await ui.press({ key: 'aaa' })
    expect(lastFocus(calls)?.slice(0, 3)).toEqual(['101', 'Add dir command', `${CODE}/docs`])
    expect((await ui.find({ type: 'Text', text: /Focused/ }))?.text).toBe('Focused: Add dir command')
    await ui.unmount()
  }
  const tabs = calls.filter(argv => argv[0] === 'osascript').map(argv => argv[5])
  expect(tabs).toEqual(['', 'T-1'])
})

test('rows show the git branch; a session without git or a transcript shows neither', async ($, on) => {
  setup(on, OK)
  await $.session.start(START)
  await $.command.run(COMMAND)

  const ui = await $.ui.mount({ ...PANE, surface: 'terminal' })
  const lines = (await ui.findAll({ type: 'Text', text: /active/ })).map(t => t.text)
  expect(lines).toContain('  ⎇ main · active 4m · started 3d')
  expect(lines).toContain('  active 4m · started 3d')
  expect(lines).toContain('  ⎇ 3f2a9c1 · active 2d · started 3d')
  await ui.unmount()
})

test('a worktree groups under its main repo with its own branch', async ($, on) => {
  const { calls } = setup(on, OK)
  await $.session.start(START)
  await $.command.run(COMMAND)

  const ui = await $.ui.mount({ ...PANE, surface: 'terminal' })
  expect((await ui.find({ type: 'Text', text: /shop/ }))?.text).toBe('▸ shop 3 sessions · 2 busy')
  expect((await ui.find({ type: 'Text', text: /×2/ }))?.text).toBe(`  ${BUG} ×2, Checkout hotfix`)
  expect(await ui.find({ type: 'Text', text: /fix-cart/ })).toBeUndefined()

  await ui.press({ key: 'repo:shop' })
  expect((await ui.find({ type: 'Text', text: /shop/ }))?.text).toBe('▾ shop 3 sessions · 2 busy')
  expect((await ui.find({ type: 'Text', text: /fix-cart/ }))?.text).toBe(
    '    ⎇ fix-cart · active 4m · started 3d',
  )
  expect((await ui.find({ type: 'Text', text: /fix the cart/ }))?.text).toBe(
    '    ⎇ master · active 45m · started 3d · “fix the cart total”',
  )
  const long = await ui.find({ type: 'Text', text: /update the cart/ })
  expect(long?.text).toContain('…”')
  expect(long?.text).not.toContain('older prompt')

  await ui.press({ key: 'eee' })
  expect(lastFocus(calls)?.slice(0, 2)).toEqual(['505', BUG])
  await ui.press({ key: 'fff' })
  expect(lastFocus(calls)?.slice(0, 2)).toEqual(['606', BUG])

  await ui.press({ key: 'repo:shop' })
  expect(await ui.find({ type: 'Text', text: /fix the cart/ })).toBeUndefined()
  await ui.unmount()
})

test('sessions waiting on you are listed first, newest first, until you see them', async ($, on) => {
  const { calls, files } = setup(on, OK)
  await $.session.start(START)
  await $.command.run(COMMAND)

  const ui = await $.ui.mount({ ...PANE, surface: 'terminal' })
  const texts = (await ui.findAll({ type: 'Text', text: /./ })).map(t => t.text)
  const at = (needle: string) => texts.findIndex(t => t.includes(needle))
  expect(at('Needs you')).toBeGreaterThan(-1)
  expect(at('Needs you')).toBeLessThan(at('Terraform plan'))
  expect(at('Terraform plan')).toBeLessThan(at('Review PR'))
  expect(texts[at('Terraform plan')]).toBe('◆ infra Terraform plan')
  expect(texts).toContain(`  needs permission: ${ASK} · active 1m · started 3d`)
  expect(texts[at('Database setup')]).toContain('○')

  await ui.press({ key: 'hhh' })
  expect(files[`${STATE}/seen/hhh`]).toBe(String(NOW - 2 * MINUTE))
  expect(files[`${STATE}/tabs/hhh`]).toBe('T-1')
  expect((await ui.find({ type: 'Text', text: /live/ }))?.text).toContain('8 live · 1 need you')
  expect((await ui.find({ type: 'Text', text: /api Review PR/ }))?.text).toBe('○ api Review PR')

  await ui.press({ key: 'hhh' })
  expect(lastFocus(calls)).toEqual(['808', 'Review PR', `${CODE}/api`, 'T-1'])
  await ui.unmount()
})

test('a session idle for more than a day is marked stale', async ($, on) => {
  setup(on, OK)
  await $.session.start(START)
  await $.command.run(COMMAND)

  const ui = await $.ui.mount({ ...PANE, surface: 'terminal' })
  expect((await ui.find({ type: 'Text', text: /Old work/ }))?.text).toBe('◌ legacy Old work')
  expect((await ui.find({ type: 'Text', text: /Add dir command/ }))?.text).toBe(
    '● docs Add dir command',
  )
  await ui.unmount()
})

test('a failed focus shows the error and leaves the session waiting', async ($, on) => {
  const { files } = setup(on, { exitCode: 1, stdout: '', stderr: 'No Ghostty tab has the title Review PR' })
  await $.session.start(START)
  await $.command.run(COMMAND)

  const ui = await $.ui.mount({ ...PANE, surface: 'terminal' })
  await ui.press({ key: 'hhh' })
  expect((await ui.find({ type: 'Text', text: /Could not focus/ }))?.text).toBe(
    'Could not focus "Review PR": No Ghostty tab has the title Review PR',
  )
  expect(files[`${STATE}/seen/hhh`]).toBeUndefined()
  expect((await ui.find({ type: 'Text', text: /live/ }))?.text).toContain('2 need you')
  await ui.unmount()
})

test('a session in another app brings that app forward and says so', async ($, on) => {
  const { files } = setup(on, { exitCode: 0, stdout: 'app Cursor\n', stderr: '' })
  await $.session.start(START)
  await $.command.run(COMMAND)

  const ui = await $.ui.mount({ ...PANE, surface: 'terminal' })
  await ui.press({ key: 'hhh' })
  expect((await ui.find({ type: 'Text', text: /Cursor/ }))?.text).toBe(
    'Brought Cursor to the front. It cannot focus one terminal.',
  )
  expect(files[`${STATE}/tabs/hhh`]).toBeUndefined()
  await ui.unmount()
})

test('the session records when it waits for permission, finishes, works and ends', async ($, on) => {
  const { files } = setup(on, OK)
  on('turn.start', (_, e) => ({ turnId: e.turnId }))
  on('turn.complete', (_, e) => ({ text: e.answer }))
  on('session.state', (_, e) => ({ status: e.status }))
  on('session.end', (_, e) => ({ sessionId: e.sessionId }))
  await $.session.start(START)
  const own = () => JSON.parse(files[`${STATE}/state/bbb.json`] ?? 'null') as Record<string, unknown> | null

  await $.turn.start({ text: 'deploy it', turnId: 't1' })
  expect(own()?.['waiting']).toBeNull()

  await $.session.state({ status: 'waiting', waitingFor: 'permission prompt' })
  expect(own()).toEqual({ waiting: 'permission', at: NOW, message: '' })
  await $.session.state({ status: 'busy' })
  expect(own()?.['waiting']).toBeNull()

  await $.session.state({ status: 'waiting', waitingFor: 'input needed' })
  expect(own()).toEqual({ waiting: 'permission', at: NOW, message: 'input needed' })
  await $.session.state({ status: 'idle' })
  expect(own()?.['waiting']).toBeNull()

  await $.session.state({ status: 'waiting', waitingFor: 'dialog open' })
  expect(own()?.['waiting']).toBeNull()

  const done = { answer: 'Deployed.', durationMs: 5, isAborted: false, turnId: 't1', reason: 'answer' } as const
  await $.turn.complete({ ...done, agentId: 'sub-1' })
  expect(own()?.['waiting']).toBeNull()
  await $.turn.complete(done)
  await $.session.state({ status: 'idle' })
  expect(own()).toEqual({ waiting: 'done', at: NOW, message: 'Deployed.' })

  await $.turn.complete({ ...done, isAborted: true, reason: 'aborted' })
  expect(own()?.['waiting']).toBeNull()

  await $.turn.complete(done)
  await $.turn.complete({ ...done, answer: '' })
  expect(own()?.['waiting']).toBeNull()

  await $.session.end({ reason: 'other', sessionId: 'bbb', resume: { id: 'bbb' } })
  expect(files[`${STATE}/state/bbb.json`]).toBeUndefined()
})
