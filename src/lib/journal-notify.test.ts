import { describe, expect, it } from 'vitest';
import type { JournalCellData } from './journal';
import { askBody, isAgentAsk, shouldNotify, type NotifyState } from './journal-notify';

const agentMeta = { ganymede: { agent: { by: 'claude-code', mode: 'note' } } };
const ask = (id: string, source = 'Which file should I use?'): JournalCellData => ({
  id,
  cell_type: 'markdown',
  source,
  metadata: agentMeta,
});

const state = (over: Partial<NotifyState> = {}): NotifyState => ({
  askEnabled: true,
  finishedOptIn: false,
  viewing: false,
  history: new Set(),
  notified: new Set(),
  ...over,
});

describe('isAgentAsk', () => {
  it('reads a question, an @ request back and nothing else the agent writes', () => {
    expect(isAgentAsk(ask('a'))).toBe(true);
    expect(isAgentAsk(ask('a', '@thomas can you check the units\nthen say go'))).toBe(true);
    expect(isAgentAsk(ask('a', 'The fit is done. Next, the plot.'))).toBe(false);
    // A question mark inside fenced code isn't the agent asking.
    expect(isAgentAsk(ask('a', 'Ran it:\n```\nx = a if b else c?\n```'))).toBe(false);
    expect(isAgentAsk({ ...ask('a'), cell_type: 'code' })).toBe(false);
  });

  it('is not a person’s own question or @agent request', () => {
    expect(
      isAgentAsk({ id: 'p', cell_type: 'markdown', source: '@agent why?', metadata: {} }),
    ).toBe(false);
  });
});

describe('isAgentAsk, fenced code', () => {
  it('ignores an @decorator inside a ``` fence', () => {
    expect(isAgentAsk(ask('a', 'Ran it:\n```python\n@cache\ndef f(): ...\n```\nDone.'))).toBe(
      false,
    );
  });

  it('ignores a ? line inside an unclosed fence', () => {
    expect(isAgentAsk(ask('a', 'Trying:\n```\nwhy is this None?'))).toBe(false);
  });

  it('ignores a ? line and an @ line inside a ~~~ fence', () => {
    expect(isAgentAsk(ask('a', 'Trying:\n~~~\nwhy is this None?\n~~~'))).toBe(false);
    expect(isAgentAsk(ask('a', 'Trying:\n~~~\n@cache\n~~~\nDone.'))).toBe(false);
  });

  it('closes a fence only with its own marker, and reads prose after it', () => {
    expect(isAgentAsk(ask('a', '```\n~~~\nx?\n```\nWhich file?'))).toBe(true);
    expect(isAgentAsk(ask('a', '```\n~~~\nx?\n```\nDone.'))).toBe(false);
  });

  it('does not take a line that starts with an npm scope for a mention', () => {
    expect(isAgentAsk(ask('a', '@types/node is out of date.\nUpdated.'))).toBe(false);
    expect(isAgentAsk(ask('a', '@angular/core pinned.'))).toBe(false);
    expect(isAgentAsk(ask('a', '@thomas, can you check?\nThen say go.'))).toBe(true);
    expect(isAgentAsk(ask('a', '@thomas: check the units\nthen say go'))).toBe(true);
    expect(isAgentAsk(ask('a', '@thomas'))).toBe(true);
  });
});

describe('askBody', () => {
  it('is the question line without heading marks, cut to fit', () => {
    expect(askBody(ask('a', '## Which one?'))).toBe('Which one?');
    expect(askBody(ask('a', `${'x'.repeat(300)}?`)).length).toBe(140);
  });

  it('is the asking line, not the first line of the cell', () => {
    expect(askBody(ask('a', '## Fit finished\nThe fit took 3 s.\nShould I plot it?'))).toBe(
      'Should I plot it?',
    );
    expect(askBody(ask('a', 'Fit finished.\n@thomas can you check the units\nthen say go'))).toBe(
      '@thomas can you check the units',
    );
  });

  it('does not use a line from fenced code', () => {
    expect(askBody(ask('a', '```\nx?\n```\nWhich file?'))).toBe('Which file?');
  });
});

describe('shouldNotify', () => {
  it('notifies when the agent asks', () => {
    expect(shouldNotify({ type: 'cell', cell: ask('c1') }, state())).toEqual({
      notify: true,
      key: 'c1',
      kind: 'ask',
    });
  });

  it('does not notify for a cell that is not an ask', () => {
    const cell = ask('c1', 'Done.');
    expect(shouldNotify({ type: 'cell', cell }, state())).toEqual({
      notify: false,
      reason: 'not-an-ask',
    });
  });

  it('does not notify when the setting is off', () => {
    expect(shouldNotify({ type: 'cell', cell: ask('c1') }, state({ askEnabled: false }))).toEqual({
      notify: false,
      reason: 'disabled',
    });
  });

  it('notifies when the agent finishes, with the journal opted in', () => {
    expect(shouldNotify({ type: 'finished', key: '1' }, state({ finishedOptIn: true }))).toEqual({
      notify: true,
      key: 'finished:1',
      kind: 'finished',
    });
  });

  it('does not notify when the agent finishes, without the opt-in', () => {
    expect(shouldNotify({ type: 'finished', key: '1' }, state())).toEqual({
      notify: false,
      reason: 'no-opt-in',
    });
  });

  it('does not notify for the journal being viewed, ask or finish', () => {
    expect(shouldNotify({ type: 'cell', cell: ask('c1') }, state({ viewing: true }))).toEqual({
      notify: false,
      reason: 'viewing',
    });
    expect(
      shouldNotify({ type: 'finished', key: '1' }, state({ viewing: true, finishedOptIn: true })),
    ).toEqual({ notify: false, reason: 'viewing' });
  });

  it('does not notify twice for one cell or one ending', () => {
    expect(
      shouldNotify({ type: 'cell', cell: ask('c1') }, state({ notified: new Set(['c1']) })),
    ).toEqual({ notify: false, reason: 'duplicate' });
    expect(
      shouldNotify(
        { type: 'finished', key: '1' },
        state({ finishedOptIn: true, notified: new Set(['finished:1']) }),
      ),
    ).toEqual({ notify: false, reason: 'duplicate' });
  });

  it('does not notify for history loaded on open', () => {
    expect(
      shouldNotify({ type: 'cell', cell: ask('c1') }, state({ history: new Set(['c1']) })),
    ).toEqual({ notify: false, reason: 'history' });
  });

  it('does not notify for an ask without an id', () => {
    const cell = { ...ask('x'), id: undefined };
    expect(shouldNotify({ type: 'cell', cell }, state())).toEqual({
      notify: false,
      reason: 'no-id',
    });
  });
});
