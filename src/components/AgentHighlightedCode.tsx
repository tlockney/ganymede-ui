import { useEffect, useState, type ReactNode } from 'react';
import type { HighlightRun } from '../lib/code-highlight';

type Props = {
  readonly code: string;
  /** The fence's info word (`ts`, `python`, ...); empty means plain text. */
  readonly info: string;
};

/** The last completed highlight, and the exact code and fence it is for. */
type HighlightResult = {
  readonly code: string;
  readonly info: string;
  readonly runs: readonly HighlightRun[] | null;
};

function runsInto(runs: readonly HighlightRun[]): ReactNode {
  return runs.map((run, index) =>
    run.className ? (
      <span key={index} className={run.className}>
        {run.text}
      </span>
    ) : (
      run.text
    ),
  );
}

/**
 * A fenced code block's `<code>` contents, highlighted with the notebook's
 * own grammar and theme (#1139). The first render is plain text; when the
 * lazy grammar arrives the runs replace it. Unknown languages, failed
 * parses and very long fences stay plain.
 *
 * While a streaming fence grows, the previous run set stays on screen as its
 * unchanged prefix and the new tail renders after it as plain text, so the
 * block does not flash unhighlighted on every chunk. The previous runs are
 * only ever shown for text they actually cover; a result computed for other
 * code is discarded.
 *
 * Renders text and spans — never `innerHTML` — so a streaming reply cannot
 * inject markup through a fence. The highlighter loads with the grammar, so
 * the agent panel's first render does not pull in CodeMirror.
 */
export function AgentHighlightedCode({ code, info }: Props) {
  const [result, setResult] = useState<HighlightResult | null>(null);

  useEffect(() => {
    let cancelled = false;
    import('../lib/code-highlight')
      .then(({ highlightCodeRuns, resolveCodeLanguage }) => {
        const spec = resolveCodeLanguage(info);
        if (!spec) return null;
        return highlightCodeRuns(code, spec);
      })
      .then(runs => {
        if (!cancelled) setResult({ code, info, runs });
      })
      .catch(() => {
        if (!cancelled) setResult({ code, info, runs: null });
      });
    return () => {
      cancelled = true;
    };
  }, [code, info]);

  // The result for exactly this text wins; otherwise the previous result is
  // reused only as a prefix of the text now on screen.
  if (result && result.code === code && result.info === info) {
    return <code>{result.runs ? runsInto(result.runs) : code}</code>;
  }
  if (result?.runs && result.info === info && code.startsWith(result.code)) {
    return (
      <code>
        {runsInto(result.runs)}
        {code.slice(result.code.length)}
      </code>
    );
  }
  return <code>{code}</code>;
}
