import { act, render, screen, waitFor } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { resetReferenceIndexForTests } from '../lib/reference-index';
import { MAX_EXAMPLE_BYTES } from '../lib/reference-frame';
import { ReferencePane } from './ReferencePane';

const INDEX = {
  pages: [
    {
      id: 'jupyter',
      label: 'jupyter',
      title: 'jupyter reference',
      packageName: 'p',
      packageVersion: '1.0.0',
      entries: [],
    },
    {
      id: 'host',
      label: 'Host API',
      title: 'Host API reference',
      packageName: 'p',
      packageVersion: '1.0.0',
      entries: [],
    },
  ],
};

/** What the frame's window is, as far as the pane can tell. */
function fakeFrameWindow() {
  return {
    location: { replace: vi.fn() },
    dispatchEvent: vi.fn(),
    focus: vi.fn(),
    __ganymedeReference: { setInsertEnabled: vi.fn() },
  };
}

let frameWindow: ReturnType<typeof fakeFrameWindow>;

beforeEach(() => {
  resetReferenceIndexForTests();
  vi.stubGlobal('fetch', async () => new Response(JSON.stringify(INDEX)));
  frameWindow = fakeFrameWindow();
  vi.spyOn(HTMLIFrameElement.prototype, 'contentWindow', 'get').mockImplementation(
    () => frameWindow as unknown as WindowProxy,
  );
});

afterEach(() => {
  vi.unstubAllGlobals();
  vi.restoreAllMocks();
});

function renderPane(props: Partial<Parameters<typeof ReferencePane>[0]> = {}) {
  const handlers = { onInsert: vi.fn(() => true), onClose: vi.fn() };
  const initial = {
    target: { page: 'jupyter', anchor: 'jupyter-display' },
    scheme: 'light' as const,
    insertEnabled: true,
    ...handlers,
    ...props,
  };
  const utils = render(<ReferencePane {...initial} />);
  const frame = () => screen.getByTitle('API Reference') as HTMLIFrameElement;
  const rerender = (next: Partial<Parameters<typeof ReferencePane>[0]>) =>
    utils.rerender(<ReferencePane {...initial} {...next} />);
  return { ...handlers, frame, rerender, unmount: utils.unmount };
}

function post(data: unknown, init: { origin?: string; source?: unknown } = {}) {
  act(() => {
    window.dispatchEvent(
      new MessageEvent('message', {
        data,
        origin: init.origin ?? window.location.origin,
        source: ('source' in init ? init.source : frameWindow) as MessageEventSource,
      }),
    );
  });
}

const example = (over: Record<string, unknown> = {}) => ({
  type: 'ganymede-reference-example',
  action: 'insert',
  code: 'go()',
  language: 'typescript',
  ...over,
});

describe('ReferencePane (#1178)', () => {
  it('shows a header with the page and Close, over one frame of reference.html', async () => {
    const { frame, onClose } = renderPane();
    expect(screen.getByRole('region', { name: 'API Reference' })).toBeInTheDocument();
    expect(screen.getByRole('heading', { name: 'API Reference' })).toBeInTheDocument();
    expect(
      await screen.findByText('jupyter', { selector: '.reference-page-label' }),
    ).toBeInTheDocument();
    expect(frame().getAttribute('src')).toBe(
      'reference.html?page=jupyter&theme=light#jupyter-display',
    );
    expect(frame()).toHaveAttribute('allow', 'clipboard-write');
    await userEvent.click(screen.getByRole('button', { name: 'Close' }));
    expect(onClose).toHaveBeenCalledTimes(1);
  });

  it('with no page names the first one, and follows the page the frame says it shows', async () => {
    renderPane({ target: {} });
    expect(
      await screen.findByText('jupyter', { selector: '.reference-page-label' }),
    ).toBeInTheDocument();
    post({ type: 'ganymede-reference-page', page: 'host' });
    expect(screen.getByText('Host API', { selector: '.reference-page-label' })).toBeInTheDocument();
  });

  it('reuses the one frame: another entry navigates it, even the same one again', () => {
    const { frame, rerender } = renderPane();
    const first = frame();
    rerender({ target: { page: 'host', anchor: 'host-files-read' } });
    expect(screen.getAllByTitle('API Reference')).toHaveLength(1);
    expect(frame()).toBe(first);
    expect(frameWindow.location.replace).toHaveBeenLastCalledWith(
      new URL('reference.html?page=host&theme=light#host-files-read', document.baseURI).href,
    );
    // The first address is the frame's own `src`; it isn't set again.
    expect(first.getAttribute('src')).toBe(
      'reference.html?page=jupyter&theme=light#jupyter-display',
    );

    // The same pick again is a new object: it goes there again.
    rerender({ target: { page: 'host', anchor: 'host-files-read' } });
    expect(frameWindow.location.replace).toHaveBeenCalledTimes(2);
  });

  it('follows the app’s scheme without reloading the frame', () => {
    const { rerender } = renderPane();
    expect(frameWindow.dispatchEvent).not.toHaveBeenCalled();
    rerender({ scheme: 'dark' });
    expect(frameWindow.dispatchEvent).toHaveBeenCalledTimes(1);
    const event = frameWindow.dispatchEvent.mock.calls[0]![0] as CustomEvent;
    expect(event.type).toBe('ganymede-theme');
    expect(event.detail).toBe('dark');
    expect(frameWindow.location.replace).not.toHaveBeenCalled();
    // A later navigation uses the scheme then.
    rerender({ scheme: 'dark', target: { page: 'host' } });
    expect(frameWindow.location.replace).toHaveBeenLastCalledWith(
      new URL('reference.html?page=host&theme=dark', document.baseURI).href,
    );
  });

  it('keeps the page on the app’s scheme when the stored theme changes or the frame loads', async () => {
    const { frame, rerender } = renderPane();
    // The app went dark after the frame was made with ?theme=light.
    rerender({ scheme: 'dark' });
    frameWindow.dispatchEvent.mockClear();

    // The page's own storage handler drops what it was told; the pane says it again after.
    act(() => {
      window.dispatchEvent(new StorageEvent('storage', { key: 'ganymede-ui:theme' }));
    });
    await waitFor(() => expect(frameWindow.dispatchEvent).toHaveBeenCalledTimes(1));
    const event = frameWindow.dispatchEvent.mock.calls[0]![0] as CustomEvent;
    expect(event.type).toBe('ganymede-theme');
    expect(event.detail).toBe('dark');

    // A cleared storage (key null) too; another key, not.
    frameWindow.dispatchEvent.mockClear();
    act(() => {
      window.dispatchEvent(new StorageEvent('storage', { key: 'something-else' }));
      window.dispatchEvent(new StorageEvent('storage', { key: null }));
    });
    await waitFor(() => expect(frameWindow.dispatchEvent).toHaveBeenCalledTimes(1));

    // A navigation of the frame loads its address's scheme again.
    frameWindow.dispatchEvent.mockClear();
    act(() => {
      frame().dispatchEvent(new Event('load'));
    });
    expect((frameWindow.dispatchEvent.mock.calls.at(-1)![0] as CustomEvent).detail).toBe('dark');
  });

  it('tells the page whether Insert works: when it loads, when it renders, and when that changes', () => {
    const { frame, rerender } = renderPane({ insertEnabled: false });
    const set = frameWindow.__ganymedeReference.setInsertEnabled;
    expect(set).toHaveBeenLastCalledWith(false);
    set.mockClear();

    act(() => {
      frame().dispatchEvent(new Event('load'));
    });
    expect(set).toHaveBeenLastCalledWith(false);
    expect(frameWindow.focus).toHaveBeenCalledTimes(1);

    rerender({ insertEnabled: true });
    expect(set).toHaveBeenLastCalledWith(true);

    // Its buttons exist once it has drawn a page.
    set.mockClear();
    post({ type: 'ganymede-reference-page', page: 'jupyter' });
    expect(set).toHaveBeenCalledWith(true);

    // The focus moves in once, not on every load.
    act(() => {
      frame().dispatchEvent(new Event('load'));
    });
    expect(frameWindow.focus).toHaveBeenCalledTimes(1);
  });

  describe('messages from the frame', () => {
    it('inserts the example and closes the view', () => {
      const { onInsert, onClose } = renderPane();
      post(example());
      expect(onInsert).toHaveBeenCalledWith('go()', 'typescript');
      expect(onClose).toHaveBeenCalledTimes(1);
    });

    it('stays when the notebook could not take it', () => {
      const onInsert = vi.fn(() => false);
      const { onClose } = renderPane({ onInsert });
      post(example());
      expect(onInsert).toHaveBeenCalledTimes(1);
      expect(onClose).not.toHaveBeenCalled();
    });

    it('refuses a message from another origin', () => {
      const { onInsert, onClose } = renderPane();
      post(example(), { origin: 'https://evil.test' });
      expect(onInsert).not.toHaveBeenCalled();
      expect(onClose).not.toHaveBeenCalled();
    });

    it('refuses a message from a window that is not the frame', () => {
      const { onInsert } = renderPane();
      post(example(), { source: window });
      post(example(), { source: fakeFrameWindow() });
      post(example(), { source: null });
      expect(onInsert).not.toHaveBeenCalled();
    });

    it('refuses a message of the wrong shape or past 100 KB', () => {
      const { onInsert } = renderPane();
      post(null);
      post('insert');
      post(example({ action: 'run' }));
      post(example({ code: 7 }));
      post(example({ code: '' }));
      post(example({ language: undefined }));
      post(example({ code: 'x'.repeat(MAX_EXAMPLE_BYTES + 1) }));
      post(example({ code: '€'.repeat(Math.ceil(MAX_EXAMPLE_BYTES / 3) + 1) }));
      expect(onInsert).not.toHaveBeenCalled();
    });

    it('does not insert for Copy, which the page does itself, or while no notebook can take it', () => {
      const { onInsert, rerender } = renderPane();
      post(example({ action: 'copy' }));
      expect(onInsert).not.toHaveBeenCalled();
      rerender({ insertEnabled: false });
      post(example());
      expect(onInsert).not.toHaveBeenCalled();
    });

    it('stops listening when closed', () => {
      const { onInsert, unmount } = renderPane();
      unmount();
      post(example());
      expect(onInsert).not.toHaveBeenCalled();
    });
  });
});
