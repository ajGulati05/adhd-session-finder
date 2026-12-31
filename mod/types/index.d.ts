export type SessionRow = {
  pid: number
  sessionId: string
  name: string
  repo: string
  branch: string
  cwd: string
  status: string
  isSelf: boolean
  startedAt: number
  activeAt: number
  lastPrompt: string
  /** What the session waits for, from its own state file: '' when it is working or unknown. */
  waiting: '' | 'permission' | 'done'
  waitingAt: number
  waitingText: string
  /** The waitingAt value the person last saw, from the shared seen file. */
  seenAt: number
  /** The Ghostty terminal id that focused this session last time, or ''. */
  tabId: string
}

export type Notice = { text: string; isError: boolean } | null

declare module 'claude-code' {
  interface PluginState {
    'session-finder': {
      rows: Shaped<SessionRow[]>
      notice: Notice
      now: number
      expanded: string[]
    }
  }
}
