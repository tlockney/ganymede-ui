import '../test/notebook-env';
import { afterEach, describe, expect, it, vi } from 'vitest';
import type { Contents } from '@jupyterlab/services';
import { MimeModel } from '@jupyterlab/rendermime';
import type { IRenderMime } from '@jupyterlab/rendermime-interfaces';

// An altair-shaped bundle drawn through the app's registry, in jsdom.
const { createRendermime } = await import('./jupyterlab');
const { VEGA_LITE_MIMES, VEGA_MIMES } = await import('./vega-output');

const rendermime = createRendermime('Io.ipynb', {} as unknown as Contents.IManager);
const renderers: IRenderMime.IRenderer[] = [];
const V5 = 'application/vnd.vegalite.v5+json';

const altair = {
  $schema: 'https://vega.github.io/schema/vega-lite/v5.20.1.json',
  config: { view: { continuousWidth: 300, continuousHeight: 300 } },
  data: { name: 'data-1' },
  datasets: {
    'data-1': [
      { a: 'x', b: 1 },
      { a: 'y', b: 2 },
    ],
  },
  mark: { type: 'bar' },
  encoding: { x: { field: 'a', type: 'nominal' }, y: { field: 'b', type: 'quantitative' } },
};

async function render(mime: string, value: unknown, trusted = true) {
  const renderer = rendermime.createRenderer(mime);
  renderers.push(renderer);
  document.body.appendChild(renderer.node);
  await renderer.renderModel(new MimeModel({ data: { [mime]: value as never }, trusted }));
  return renderer.node;
}

afterEach(() => {
  for (const r of renderers.splice(0)) {
    r.node.remove();
    r.dispose();
  }
});

describe('Vega-Lite and Vega output', () => {
  it('names the mime types the registry renders', () => {
    for (const mime of [...VEGA_LITE_MIMES, ...VEGA_MIMES]) {
      expect(rendermime.preferredMimeType({ [mime]: {}, 'text/plain': 'x' }, 'any')).toBe(mime);
    }
  });

  it('draws an altair v5 bundle as an image, not JSON', async () => {
    const node = await render(V5, altair);
    expect(node.textContent).not.toContain('Cannot draw');
    expect(node.querySelector('img')).not.toBeNull();
    expect(node.textContent).not.toContain('"mark"');
  });

  it('accepts the spec as JSON text', async () => {
    const node = await render(V5, JSON.stringify(altair));
    expect(node.querySelector('img')).not.toBeNull();
  });

  it('draws a Vega spec', async () => {
    const node = await render('application/vnd.vega.v5+json', {
      $schema: 'https://vega.github.io/schema/vega/v5.json',
      width: 100,
      height: 50,
      marks: [
        {
          type: 'rect',
          encode: {
            enter: {
              x: { value: 0 },
              y: { value: 0 },
              width: { value: 40 },
              height: { value: 20 },
              fill: { value: 'red' },
            },
          },
        },
      ],
    });
    expect(node.querySelector('img')).not.toBeNull();
  });

  it('renders SVG with the theme text color, not fixed colors', async () => {
    const { vegaToSVG } = await import('./vega-output');
    const svg = await vegaToSVG(V5, altair, true);
    expect(svg.startsWith('<svg')).toBe(true);
    expect(svg).toContain('<path');
    expect(svg).toContain('currentColor');
    expect(svg).not.toContain('fill="white"');
  });

  it('says why a spec cannot be drawn', async () => {
    const node = await render(V5, { mark: 'nope' });
    expect(node.querySelector('.jp-RenderedVega-error')!.textContent).toContain('Cannot draw');
    expect(node.querySelector('img')?.hidden ?? true).toBe(true);
  });

  it("fetches a spec's data URL only for a trusted output", async () => {
    const fetched: string[] = [];
    const fetch = vi.spyOn(globalThis, 'fetch').mockImplementation(async url => {
      fetched.push(String(url));
      return new Response('[{"a":"x","b":1}]');
    });
    const spec = { ...altair, data: { url: 'http://127.0.0.1:1/data.json' }, datasets: undefined };
    await render(V5, spec, false);
    expect(fetched).toEqual([]);
    await render(V5, spec, true);
    expect(fetched).toEqual(['http://127.0.0.1:1/data.json']);
    fetch.mockRestore();
  });

  it('draws with no code generation, as under a CSP without unsafe-eval', async () => {
    // The default expression compiler uses `new Function`; Quick Look's
    // preview.html forbids it, and untrusted expressions must not run.
    const spec = {
      ...altair,
      transform: [{ calculate: 'datum.b * 2', as: 'c' }, { filter: 'datum.c > 0' }],
      encoding: { x: { field: 'a', type: 'nominal' }, y: { field: 'c', type: 'quantitative' } },
    };
    const RealFunction = globalThis.Function;
    const blocked = vi.fn(() => {
      throw new EvalError('Code generation from strings disallowed');
    });
    // Constructing a Function (also via `Function.prototype.constructor`) throws.
    globalThis.Function = new Proxy(RealFunction, { construct: blocked, apply: blocked });
    try {
      const node = await render(V5, spec);
      expect(node.textContent).not.toContain('Cannot draw');
      expect(node.querySelector('img')).not.toBeNull();
      const vegaNode = await render('application/vnd.vega.v5+json', {
        width: 50,
        height: 50,
        signals: [{ name: 's', update: 'width * 2' }],
        marks: [
          { type: 'rect', encode: { enter: { width: { signal: 's' }, height: { value: 5 } } } },
        ],
      });
      expect(vegaNode.textContent).not.toContain('Cannot draw');
      expect(vegaNode.querySelector('img')).not.toBeNull();
    } finally {
      globalThis.Function = RealFunction;
    }
  });

  it('does not load an image mark for an untrusted output', async () => {
    const fetched: string[] = [];
    const fetch = vi.spyOn(globalThis, 'fetch').mockImplementation(async url => {
      fetched.push(String(url));
      return new Response('x');
    });
    const spec = {
      width: 50,
      height: 50,
      marks: [
        {
          type: 'image',
          encode: { enter: { url: { value: 'http://127.0.0.1:1/pic.png' }, width: { value: 9 } } },
        },
      ],
    };
    await render('application/vnd.vega.v5+json', spec, false);
    expect(fetched).toEqual([]);
    fetch.mockRestore();
  });

  it('clears the error when a good spec follows a bad one on the same renderer', async () => {
    const renderer = rendermime.createRenderer(V5);
    renderers.push(renderer);
    document.body.appendChild(renderer.node);
    const model = (value: unknown) =>
      new MimeModel({ data: { [V5]: value as never }, trusted: true });
    await renderer.renderModel(model({ mark: 'nope' }));
    expect(renderer.node.querySelector('.jp-RenderedVega-error')).not.toBeNull();
    await renderer.renderModel(model(altair));
    expect(renderer.node.querySelector('.jp-RenderedVega-error')).toBeNull();
    const img = renderer.node.querySelector('img');
    expect(img).not.toBeNull();
    expect(img!.hidden).toBe(false);
    expect(img!.closest('[hidden]')).toBeNull();
  });

  it('does nothing when disposed before the chart resolves', async () => {
    const renderer = rendermime.createRenderer(V5);
    document.body.appendChild(renderer.node);
    const pending = renderer.renderModel(
      new MimeModel({ data: { [V5]: altair as never }, trusted: true }),
    );
    renderer.dispose();
    await expect(pending).resolves.toBeUndefined();
    expect(renderer.node.querySelector('img')).toBeNull();
    expect(renderer.node.querySelector('.jp-RenderedVega-error')).toBeNull();
    renderer.node.remove();
  });

  it('ignores an older render that finishes after a newer one', async () => {
    let release!: () => void;
    const gate = new Promise<void>(resolve => (release = resolve));
    const fetch = vi.spyOn(globalThis, 'fetch').mockImplementation(async () => {
      await gate;
      return new Response('[{"a":"x","b":1}]');
    });
    const renderer = rendermime.createRenderer(V5);
    renderers.push(renderer);
    document.body.appendChild(renderer.node);
    const model = (value: unknown) =>
      new MimeModel({ data: { [V5]: value as never }, trusted: true });
    // The first spec waits on a slow data URL; the second draws at once.
    const slow = renderer.renderModel(
      model({ ...altair, data: { url: 'http://127.0.0.1:1/slow.json' }, datasets: undefined }),
    );
    await renderer.renderModel(model(altair));
    const src = renderer.node.querySelector('img')!.src;
    expect(src).not.toBe('');
    release();
    await slow;
    expect(renderer.node.querySelector('img')!.src).toBe(src);
    expect(renderer.node.querySelectorAll('img')).toHaveLength(1);
    fetch.mockRestore();
  });
});
