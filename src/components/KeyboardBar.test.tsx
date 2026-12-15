import { act, render, screen } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import type { CommandRegistry } from '@lumino/commands';
import type { Notebook } from '@jupyterlab/notebook';
import { Signal } from '@lumino/signaling';
import { resetHeights } from '../lib/keyboard-bar';
import { IS_APPLE } from '../lib/apple-keys';
import { TOUCH_QUERY } from '../lib/useNarrow';
import { KeyboardBar } from './KeyboardBar';

class FakeViewport extends EventTarget {
  height = 800;
  offsetTop = 0;
  scale = 1;
}

let viewport: FakeViewport;
let coarse = true;

beforeEach(() => {
  viewport = new FakeViewport();
  coarse = true;
  vi.stubGlobal('visualViewport', viewport);
  vi.stubGlobal('innerHeight', 800);
  vi.stubGlobal('matchMedia', (query: string) => ({
    matches: query === TOUCH_QUERY && coarse,
  }));
  vi.stubGlobal('requestAnimationFrame', (f: FrameRequestCallback) => setTimeout(f, 0));
  vi.stubGlobal('cancelAnimationFrame', (id: number) => clearTimeout(id));
});

afterEach(() => {
  resetHeights();
  vi.unstubAllGlobals();
  document.body.replaceChildren();
});

function setup() {
  const host = document.createElement('div');
  const input = document.createElement('textarea');
  host.append(input);
  document.body.append(host);
  const notebook = {
    mode: 'edit',
    activeCell: { editor: { host, replaceSelection: vi.fn() } },
    stateChanged: new Signal({}),
  } as unknown as Notebook;
  const commands = { execute: vi.fn(async () => {}) } as unknown as CommandRegistry;
  render(<KeyboardBar notebook={notebook} commands={commands} />);
  return { notebook, commands, input };
}

const settle = () => act(() => new Promise(r => setTimeout(r, 5)));

async function keyboardComesUp(input: HTMLElement) {
  input.focus();
  viewport.height = 450;
  viewport.dispatchEvent(new Event('resize'));
  await settle();
}

describe('KeyboardBar', () => {
  it('shows above the on-screen keyboard while a cell is edited', async () => {
    const { input } = setup();
    expect(screen.queryByRole('toolbar')).toBeNull();
    await keyboardComesUp(input);
    expect(screen.getByRole('toolbar', { name: 'Keys' })).toHaveStyle({ top: '450px' });

    // Editing stops: the keyboard goes, and so does the bar.
    input.blur();
    await settle();
    expect(screen.queryByRole('toolbar')).toBeNull();
  });

  it('shows when the keyboard shrinks the app’s web view too', async () => {
    const { input } = setup();
    await settle();
    // The web view, and so the window, gets as short as the visible area.
    vi.stubGlobal('innerHeight', 450);
    await keyboardComesUp(input);
    expect(screen.getByRole('toolbar', { name: 'Keys' })).toHaveStyle({ top: '450px' });
  });

  it('shows when a cell is tapped straight from another text field', async () => {
    const { input } = setup();
    await settle();
    // The sidebar's search brings the keyboard up, which shrinks the web view.
    const search = document.createElement('input');
    document.body.append(search);
    vi.stubGlobal('innerHeight', 450);
    await keyboardComesUp(search);
    expect(screen.queryByRole('toolbar')).toBeNull();
    // The keyboard stays up as the focus moves into the cell.
    input.focus();
    await settle();
    expect(screen.getByRole('toolbar', { name: 'Keys' })).toHaveStyle({ top: '450px' });
    search.remove();
  });

  it('keeps the focus in the editor and runs the cell', async () => {
    const { input, commands } = setup();
    await keyboardComesUp(input);
    await userEvent.click(screen.getByRole('button', { name: 'Run the cell' }));
    expect(commands.execute).toHaveBeenCalledWith('run-and-advance');
    expect(document.activeElement).toBe(input);
  });

  it('stays away with a mouse or trackpad', async () => {
    coarse = false;
    const { input } = setup();
    await keyboardComesUp(input);
    expect(screen.queryByRole('toolbar')).toBeNull();
  });

  describe('modifier keys (#1378)', () => {
    // jsdom is not an Apple platform, so the bar has ctrl and alt.
    const ctrl = () => screen.getByRole('button', { name: 'Control' });
    const alt = () => screen.getByRole('button', { name: 'Alt' });

    /** The keydowns the editor gets, as [key, keyCode, ctrl, alt, meta]. */
    function listen(input: HTMLElement) {
      const seen: (string | number | boolean)[][] = [];
      const onKey = (e: KeyboardEvent) =>
        seen.push([e.key, e.keyCode, e.ctrlKey, e.altKey, e.metaKey]);
      input.addEventListener('keydown', onKey);
      return seen;
    }

    it('is not an Apple platform here', () => {
      expect(IS_APPLE).toBe(false);
    });

    it('latches on a tap and releases on another', async () => {
      const { input } = setup();
      await keyboardComesUp(input);
      expect(ctrl()).toHaveAttribute('aria-pressed', 'false');
      expect(screen.getByRole('button', { name: 'Run the cell' })).not.toHaveAttribute(
        'aria-pressed',
      );
      await userEvent.click(ctrl());
      expect(ctrl()).toHaveAttribute('aria-pressed', 'true');
      await userEvent.click(alt());
      expect(alt()).toHaveAttribute('aria-pressed', 'true');
      expect(ctrl()).toHaveAttribute('aria-pressed', 'true');
      await userEvent.click(ctrl());
      expect(ctrl()).toHaveAttribute('aria-pressed', 'false');
      expect(alt()).toHaveAttribute('aria-pressed', 'true');
    });

    it('sends the next bar key as one chord and releases', async () => {
      const { input } = setup();
      await keyboardComesUp(input);
      const seen = listen(input);
      await userEvent.click(ctrl());
      await userEvent.click(alt());
      await userEvent.click(screen.getByRole('button', { name: '/' }));
      expect(seen).toEqual([['/', 191, true, true, false]]);
      expect(ctrl()).toHaveAttribute('aria-pressed', 'false');
      expect(alt()).toHaveAttribute('aria-pressed', 'false');
      // The next key is plain.
      await userEvent.click(screen.getByRole('button', { name: 'Tab' }));
      expect(seen[1]).toEqual(['Tab', 9, false, false, false]);
    });

    it('releases when Run is tapped, which runs as usual', async () => {
      const { input, commands } = setup();
      await keyboardComesUp(input);
      await userEvent.click(ctrl());
      await userEvent.click(screen.getByRole('button', { name: 'Run the cell' }));
      expect(commands.execute).toHaveBeenCalledWith('run-and-advance');
      expect(ctrl()).toHaveAttribute('aria-pressed', 'false');
    });

    it('releases when the bar hides', async () => {
      const { input } = setup();
      await keyboardComesUp(input);
      await userEvent.click(ctrl());
      input.blur();
      await settle();
      expect(screen.queryByRole('toolbar')).toBeNull();
      await keyboardComesUp(input);
      expect(ctrl()).toHaveAttribute('aria-pressed', 'false');
    });

    it('leaves its own untrusted keydowns alone while latched', async () => {
      const { input } = setup();
      await keyboardComesUp(input);
      const seen = listen(input);
      await userEvent.click(ctrl());
      // A trusted event can't be made in jsdom, so this is ignored as one
      // of our own: the latch stays, and nothing is sent.
      window.dispatchEvent(new KeyboardEvent('keydown', { key: 'a', bubbles: true }));
      expect(seen).toEqual([]);
      expect(ctrl()).toHaveAttribute('aria-pressed', 'true');
    });
  });
});
