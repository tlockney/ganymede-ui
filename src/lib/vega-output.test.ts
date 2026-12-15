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
});
