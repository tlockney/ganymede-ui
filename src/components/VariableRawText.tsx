import { useEffect, useState, type CSSProperties, type ReactNode } from 'react';
import { hasAnsi, parseAnsi, type AnsiColor, type AnsiRun } from '../lib/ansi';
import type { HighlightRun } from '../lib/code-highlight';

type Props = {
  readonly text: string;
  /** `json` text is syntax highlighted; anything else shows its ANSI colors, if it has any. */
  readonly kind: 'json' | 'plain' | 'fallback';
};

/** Same limit as `MAX_HIGHLIGHTED_CODE_LENGTH`, kept here so CodeMirror stays a lazy chunk. */
const MAX_HIGHLIGHTED_LENGTH = 20_000;

type Highlighted = { readonly text: string; readonly runs: readonly HighlightRun[] | null };

function runClass(run: AnsiRun): string | undefined {
  const names: string[] = [];
  if (run.fg && 'index' in run.fg) names.push(`gn-ansi-fg-${run.fg.index}`);
  if (run.bg && 'index' in run.bg) names.push(`gn-ansi-bg-${run.bg.index}`);
  if (run.bold) names.push('gn-ansi-bold');
  if (run.dim) names.push('gn-ansi-dim');
  if (run.italic) names.push('gn-ansi-italic');
  if (run.underline) names.push('gn-ansi-underline');
  return names.length > 0 ? names.join(' ') : undefined;
}

function rgbOf(color: AnsiColor | undefined): string | undefined {
  return color && 'rgb' in color ? color.rgb : undefined;
}

function runStyle(run: AnsiRun): CSSProperties | undefined {
  const color = rgbOf(run.fg);
  const background = rgbOf(run.bg);
  if (!color && !background) return undefined;
  return { ...(color ? { color } : {}), ...(background ? { backgroundColor: background } : {}) };
}

/** `text` with its SGR colors and styles as spans: text and elements, never `innerHTML`. */
export function AnsiText({ text }: { readonly text: string }): ReactNode {
  return parseAnsi(text).map((run, index) => {
    const className = runClass(run);
    const style = runStyle(run);
    return className || style ? (
      <span key={index} className={className} style={style}>
        {run.text}
      </span>
    ) : (
      run.text
    );
  });
}

/**
 * The Raw view's text (#1196). JSON is highlighted with the notebook's own highlighter, as
 * agent code fences are (#1139): plain until the lazy grammar arrives, and plain above
 * `MAX_HIGHLIGHTED_LENGTH`. Other text shows the terminal colors a kernel put in it.
 * Text without either renders as it is.
 */
export function VariableRawText({ text, kind }: Props): ReactNode {
  const highlight = kind === 'json' && text.length > 0 && text.length <= MAX_HIGHLIGHTED_LENGTH;
  const [result, setResult] = useState<Highlighted | null>(null);

  useEffect(() => {
    if (!highlight) return;
    // A later text or an unmount makes this result stale; it is dropped, not shown.
    let cancelled = false;
    import('../lib/code-highlight')
      .then(({ highlightCodeRuns, mountSyntaxHighlightStyles, resolveCodeLanguage }) => {
        mountSyntaxHighlightStyles();
        const spec = resolveCodeLanguage('json');
        return spec ? highlightCodeRuns(text, spec) : null;
      })
      .then(runs => {
        if (!cancelled) setResult({ text, runs });
      })
      .catch(() => {
        if (!cancelled) setResult({ text, runs: null });
      });
    return () => {
      cancelled = true;
    };
  }, [highlight, text]);

  if (highlight) {
    if (result && result.text === text && result.runs) {
      return result.runs.map((run, index) =>
        run.className ? (
          <span key={index} className={run.className}>
            {run.text}
          </span>
        ) : (
          run.text
        ),
      );
    }
    return text;
  }
  return hasAnsi(text) ? <AnsiText text={text} /> : text;
}
