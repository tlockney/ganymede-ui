/**
 * Vega-Lite and Vega outputs (ganymede#1096): charts from altair (server
 * Python or Pyodide) and any kernel that emits `application/vnd.vegalite.v5+json`,
 * `.v6+json`, or `application/vnd.vega.v5+json`, `.v6+json`.
 *
 * JupyterLab's own `@jupyterlab/vega5-extension` pins vega 5 and vega-lite 5
 * (and vega-embed), which would bundle a second copy of both next to the vega 6
 * the app already carries for `jupyter.chart`. So this renders with the app's
 * vega and vega-lite directly: the spec compiles to an SVG string, and the
 * SVG shows as an `<img>` through the same renderer that draws SVG outputs,
 * so it follows the theme's text color and runs no script. Both libraries are
 * imported on the first chart, not at startup, and nothing is fetched from a
 * CDN. A spec that loads data from a URL (`data.url`) fetches it only when the
 * output is trusted.
 */
import type { IRenderMimeRegistry } from '@jupyterlab/rendermime';
import { MimeModel } from '@jupyterlab/rendermime';
import type { IRenderMime } from '@jupyterlab/rendermime-interfaces';
import { Widget } from '@lumino/widgets';
import { ImageSVG } from './output-frames';

export const VEGA_LITE_MIMES = [
  'application/vnd.vegalite.v5+json',
  'application/vnd.vegalite.v6+json',
];
export const VEGA_MIMES = ['application/vnd.vega.v5+json', 'application/vnd.vega.v6+json'];

/**
 * Text, axes and grid take the page's text color (`currentColor`, which the
 * SVG's `color` sets), so a chart reads in both themes. A spec's own `config`
 * wins over these.
 */
export const THEME_CONFIG = {
  background: null,
  title: { color: 'currentColor', subtitleColor: 'currentColor' },
  axis: {
    domainColor: 'currentColor',
    tickColor: 'currentColor',
    labelColor: 'currentColor',
    titleColor: 'currentColor',
    gridColor: 'currentColor',
    gridOpacity: 0.2,
  },
  legend: { labelColor: 'currentColor', titleColor: 'currentColor' },
  header: { labelColor: 'currentColor', titleColor: 'currentColor' },
  view: { stroke: 'currentColor', strokeOpacity: 0.3 },
  style: { 'guide-label': { fill: 'currentColor' }, 'guide-title': { fill: 'currentColor' } },
};

/** The spec from a mime bundle's value: an object, or the JSON text of one. */
function parseSpec(value: unknown): Record<string, unknown> {
  const spec = typeof value === 'string' ? JSON.parse(value) : value;
  if (!spec || typeof spec !== 'object' || Array.isArray(spec)) {
    throw new Error('The chart spec is not a JSON object.');
  }
  return spec as Record<string, unknown>;
}

/** `spec` drawn as an SVG string. */
export async function vegaToSVG(
  mimeType: string,
  value: unknown,
  trusted: boolean,
): Promise<string> {
  const spec = parseSpec(value);
  const [vega, vegaLite] = await Promise.all([import('vega'), import('vega-lite')]);
  const lite = mimeType.startsWith('application/vnd.vegalite.');
  const config = THEME_CONFIG as never;
  const vegaSpec = lite ? vegaLite.compile(spec as never, { config }).spec : spec;
  const runtime = vega.parse(vegaSpec as never, lite ? undefined : (config as never));
  // An untrusted output may not make the app fetch anything.
  const loader = vega.loader();
  if (!trusted) {
    loader.load = () => Promise.reject(new Error('Loading data needs a trusted notebook.'));
  }
  const view = new vega.View(runtime, { renderer: 'none', loader, logLevel: vega.Warn });
  try {
    return await view.toSVG();
  } finally {
    view.finalize();
  }
}

/** A Vega or Vega-Lite bundle as a chart; a spec that fails shows why. */
export class RenderedVega extends Widget implements IRenderMime.IRenderer {
  readonly mimeType: string;
  private _svg: ImageSVG;

  constructor(options: IRenderMime.IRendererOptions) {
    super();
    this.mimeType = options.mimeType;
    this.addClass('jp-RenderedVega');
    this._svg = new ImageSVG({ ...options, mimeType: 'image/svg+xml' });
    this.node.appendChild(this._svg.node);
  }

  async renderModel(model: IRenderMime.IMimeModel): Promise<void> {
    try {
      const svg = await vegaToSVG(this.mimeType, model.data[this.mimeType], model.trusted);
      if (this.isDisposed) return;
      this.node.querySelector('.jp-RenderedVega-error')?.remove();
      this._svg.node.hidden = false;
      await this._svg.renderModel(new MimeModel({ data: { 'image/svg+xml': svg }, trusted: true }));
    } catch (err) {
      if (this.isDisposed) return;
      this._svg.node.hidden = true;
      this.node.querySelector('.jp-RenderedVega-error')?.remove();
      const error = document.createElement('pre');
      error.className = 'jp-RenderedVega-error';
      error.textContent = `Cannot draw this chart: ${err instanceof Error ? err.message : String(err)}`;
      this.node.appendChild(error);
    }
  }

  override dispose(): void {
    this._svg.dispose();
    super.dispose();
  }
}

/** Adds the Vega and Vega-Lite renderers, just ahead of HTML as tables are. */
export function installVegaOutput(registry: IRenderMimeRegistry): void {
  const html = registry.getRank('text/html') ?? 50;
  registry.addFactory(
    {
      safe: true,
      mimeTypes: [...VEGA_LITE_MIMES, ...VEGA_MIMES],
      createRenderer: options => new RenderedVega(options),
    },
    html - 1,
  );
}
