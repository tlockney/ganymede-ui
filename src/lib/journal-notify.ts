/**
 * Journal notifications (#1391): when the app tells the person that the
 * agent in a journal asked them something, or finished. The decision is
 * here, apart from React and from how a notification is shown
 * (`journal-notify-deliver.ts`).
 *
 * Thomas's rules (#697, 2026-11-20): on by default when the agent asks a
 * question or makes an `@` request back; "Notify when finished" is an
 * opt-in per journal; never for the journal the person is looking at.
 */

import { sourceOf, type JournalCellData } from './journal';

const isRecord = (v: unknown): v is Record<string, unknown> =>
  !!v && typeof v === 'object' && !Array.isArray(v);

/** Whether `cell` carries agent provenance (`metadata.ganymede.agent`). */
function writtenByAgent(cell: JournalCellData): boolean {
  const ganymede = isRecord(cell.metadata) ? cell.metadata.ganymede : undefined;
  return isRecord(ganymede) && isRecord(ganymede.agent);
}

/** The non-blank lines of Markdown outside fenced code, trimmed. */
function proseLines(markdown: string): string[] {
  const out: string[] = [];
  let fence: string | undefined;
  for (const raw of markdown.split(/\r\n|\r|\n/)) {
    const line = raw.trim();
    const mark = /^(```|~~~)/.exec(line)?.[1];
    if (fence) {
      if (mark === fence) fence = undefined;
    } else if (mark) {
      fence = mark;
    } else if (line !== '') {
      out.push(line);
    }
  }
  return out;
}

/**
 * Whether an agent's cell asks the person something. The journal marks an
 * ask in Markdown the agent wrote (a note; never code it ran or a step it
 * recorded): its last line ends with `?` (a question), or a line starts
 * with an `@` mention (`@thomas can you check…`, the request-back form of
 * the person's own `@agent`). Fenced code is ignored.
 */
export function isAgentAsk(cell: JournalCellData): boolean {
  if (cell.cell_type !== 'markdown' || !writtenByAgent(cell)) return false;
  const lines = proseLines(sourceOf(cell));
  if (lines.length === 0) return false;
  return /[?？]$/.test(lines[lines.length - 1]!) || lines.some(l => /^@[\p{L}\p{N}_-]+/u.test(l));
}

/** What a notification says of an ask: the first line, cut to fit. */
export function askBody(cell: JournalCellData, max = 140): string {
  const first =
    sourceOf(cell)
      .split(/\r\n|\r|\n/)
      .map(l => l.replace(/^#+\s*/, '').trim())
      .find(l => l !== '') ?? '';
  const chars = [...first];
  return chars.length > max ? `${chars.slice(0, max - 1).join('')}…` : first;
}

/** What happened in a journal. */
export type NotifyEvent =
  /** A cell appeared or changed. */
  | { type: 'cell'; cell: JournalCellData }
  /**
   * The agent's session ended: the last agent left the room. `key` tells
   * one ending from another (the same one reported twice has the same key).
   */
  | { type: 'finished'; key: string };

/** What the decision knows. */
export type NotifyState = {
  /** The "Notify when the agent asks" setting. */
  askEnabled: boolean;
  /** This journal's "Notify when finished" opt-in. */
  finishedOptIn: boolean;
  /** The person is looking at this journal: shown, and the page focused. */
  viewing: boolean;
  /** The ids of the cells that were there when the journal opened: history. */
  history: ReadonlySet<string>;
  /** The keys of what was notified already: a cell's id, or `finished:<key>`. */
  notified: ReadonlySet<string>;
};

/** What to do: say it, or why not (the reason is for tests and logs). */
export type NotifyDecision =
  | { notify: true; key: string; kind: 'ask' | 'finished' }
  | {
      notify: false;
      reason:
        'not-an-ask' | 'no-id' | 'history' | 'duplicate' | 'viewing' | 'disabled' | 'no-opt-in';
    };

const no = (reason: Extract<NotifyDecision, { notify: false }>['reason']): NotifyDecision => ({
  notify: false,
  reason,
});

/** Whether to notify for `event`, given `state`. The caller records `key` in `notified` when it does. */
export function shouldNotify(event: NotifyEvent, state: NotifyState): NotifyDecision {
  if (event.type === 'finished') {
    const key = `finished:${event.key}`;
    if (!state.finishedOptIn) return no('no-opt-in');
    if (state.notified.has(key)) return no('duplicate');
    if (state.viewing) return no('viewing');
    return { notify: true, key, kind: 'finished' };
  }
  const { cell } = event;
  if (!isAgentAsk(cell)) return no('not-an-ask');
  // Without an id the same cell can't be told from itself the next time.
  if (cell.id === undefined) return no('no-id');
  if (state.history.has(cell.id)) return no('history');
  if (state.notified.has(cell.id)) return no('duplicate');
  if (!state.askEnabled) return no('disabled');
  if (state.viewing) return no('viewing');
  return { notify: true, key: cell.id, kind: 'ask' };
}
