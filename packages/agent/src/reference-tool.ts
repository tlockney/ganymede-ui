// Read-only access to the bundled cell API reference for the built-in agent
// (#1158): the same `jupyter`, widgets/comms and `device` pages Help > API
// Reference shows, at the package versions this app ships, offline.
//
// The pages reach the agent as data (`NotebookExtensionOptions.reference`),
// so this package never imports `virtual:reference-docs`. Parsing is plain
// Markdown heading scanning: entries are the `##` and `###` headings outside
// fenced code, each section running to the next heading of its level or
// higher. Nothing here writes or runs anything, so it needs no approval,
// like `skill_read`.

import { defineTool } from '@earendil-works/pi-durable';
import { obj, opt, str } from '@earendil-works/pi-schema';
import { clip, fail, text, MAX_TEXT } from './output';
import type { ReferencePage } from './types';

/** One `##` or `###` section of a reference page. */
export interface ReferenceEntry {
  /** The heading text without backticks or a trailing `{#anchor}`. */
  name: string;
  level: 2 | 3;
  /** The heading line and its section, trimmed. */
  body: string;
}

/** A reference page split into its intro and entries. */
export interface ParsedReferencePage {
  intro: string;
  entries: ReferenceEntry[];
}

const NOT_BUNDLED = 'The API reference is not bundled in this build.';

const READ_ENTRY = 'Read an entry with reference_read(page, entry).';

const READ_SINGLE = 'Read single entries with reference_read(page, entry).';

/** A nested (`parent > child`) entry list is used only when it stays this short. */
const MAX_NESTED_NAMES = 240;

const HEADING_RE = /^(#{1,6})[ \t]+(.+?)\s*$/;

/** A fenced code block's opening line: up to three spaces, then ``` or ~~~. */
const FENCE_RE = /^ {0,3}(`{3,}|~{3,})/;

/** A section break: a heading of any level up to `###`. */
interface Heading {
  line: number;
  level: number;
  name: string;
}

/** A heading's name: no backticks, no trailing `{#anchor}` or closing `#`s. */
export function headingName(raw: string): string {
  return raw
    .replace(/[ \t]+#+[ \t]*$/, '')
    .replace(/[ \t]*\{#[^}]*\}[ \t]*$/, '')
    .replace(/`/g, '')
    .trim();
}

function fenceClose(fence: string): RegExp {
  return new RegExp(`^ {0,3}${fence[0] === '`' ? '`' : '~'}{${fence.length},}[ \\t]*$`);
}

/**
 * Splits a reference page into its intro and its `##` / `###` entries, as the
 * app bundles it. Headings inside fenced code blocks are left as code.
 */
export function parseReferencePage(markdown: string): ParsedReferencePage {
  const lines = markdown.split(/\r?\n/);
  const headings: Heading[] = [];
  let fence: string | undefined;

  for (let i = 0; i < lines.length; i++) {
    const line = lines[i]!;
    if (fence) {
      if (fenceClose(fence).test(line)) fence = undefined;
      continue;
    }
    const open = FENCE_RE.exec(line);
    if (open) {
      fence = open[1]!;
      continue;
    }
    const match = HEADING_RE.exec(line);
    if (!match) continue;
    const level = match[1]!.length;
    if (level > 3) continue;
    headings.push({ line: i, level, name: headingName(match[2]!) });
  }

  const entryHeadings = headings.filter(heading => heading.level >= 2);
  const firstEntry = entryHeadings[0]?.line ?? lines.length;

  const entries = entryHeadings.map(heading => {
    const at = headings.indexOf(heading);
    const next = headings[at + 1];
    const end = next && next.level <= heading.level ? next.line : lines.length;
    return {
      name: heading.name,
      level: heading.level as 2 | 3,
      body: lines.slice(heading.line, end).join('\n').trimEnd(),
    };
  });

  return { intro: introText(lines.slice(0, firstEntry)), entries };
}

/** The intro: before the first entry, without leading comments or a `#` title. */
function introText(lines: string[]): string {
  let start = 0;
  while (
    start < lines.length &&
    (lines[start]!.trim() === '' || /^<!--[\s\S]*-->$/.test(lines[start]!.trim()))
  ) {
    start++;
  }
  if (start < lines.length && /^#[ \t]+/.test(lines[start]!)) start++;
  return lines.slice(start).join('\n').trim();
}

/** An entry name without its arguments, e.g. `jupyter.table` for a call signature. */
function calleeName(name: string): string {
  const at = name.indexOf('(');
  return (at < 0 ? name : name.slice(0, at)).trim();
}

/** An entry name without a leading `jupyter.` or `device.` namespace. */
function bareName(name: string): string {
  return name.replace(/^(?:jupyter|device)\./, '');
}

function unique(values: readonly string[]): string[] {
  return [...new Set(values)];
}

/** The forms an entry name matches as: with and without its arguments and namespace. */
function nameForms(name: string): string[] {
  return unique([name, calleeName(name), bareName(name), bareName(calleeName(name))]);
}

/** The forms a query matches as: as written, and without an argument list. */
function queryForms(query: string): string[] {
  return unique([query, calleeName(query)]);
}

/**
 * How well `query` matches `name`, lower is better: exact (0),
 * case-insensitive (1), then a case-insensitive prefix (2). A query without
 * the namespace matches an entry that has one, so `table` finds
 * `jupyter.table(value, options?)`.
 */
function matchTier(query: string, name: string): 0 | 1 | 2 | undefined {
  const queries = queryForms(query);
  const names = nameForms(name);
  if (queries.some(q => names.some(n => q === n))) return 0;
  const loweredQueries = queries.map(q => q.toLowerCase());
  const loweredNames = names.map(n => n.toLowerCase());
  if (loweredQueries.some(q => loweredNames.some(n => q === n))) return 1;
  if (loweredQueries.some(q => loweredNames.some(n => n.startsWith(q)))) return 2;
  return undefined;
}

/** The entries that match best on their page, at the winning tier. */
function bestMatches(entries: readonly ReferenceEntry[], query: string): ReferenceEntry[] {
  let best: 0 | 1 | 2 | undefined;
  let matches: ReferenceEntry[] = [];
  for (const entry of entries) {
    const tier = matchTier(query, entry.name);
    if (tier === undefined) continue;
    if (best === undefined || tier < best) {
      best = tier;
      matches = [entry];
    } else if (tier === best) {
      matches.push(entry);
    }
  }
  return matches;
}

function names(entries: readonly ReferenceEntry[]): string {
  return entries.map(entry => entry.name).join(', ');
}

/** `parent > child` for a `###` entry under its `##`, else the name. */
function nestedNames(entries: readonly ReferenceEntry[]): string[] {
  const out: string[] = [];
  let parent: string | undefined;
  for (const entry of entries) {
    if (entry.level === 2) {
      parent = entry.name;
      out.push(entry.name);
    } else {
      out.push(parent ? `${parent} > ${entry.name}` : entry.name);
    }
  }
  return out;
}

/** The names for the no-argument index: nested when short, else flat. */
export function entryNamesLine(entries: readonly ReferenceEntry[]): string {
  const nested = nestedNames(entries).join(', ');
  return nested.length <= MAX_NESTED_NAMES ? nested : names(entries);
}

interface ParsedPage {
  page: ReferencePage;
  intro: string;
  entries: ReferenceEntry[];
}

function parsedPages(pages: readonly ReferencePage[]): ParsedPage[] {
  return pages.map(page => ({ page, ...parseReferencePage(page.markdown) }));
}

/** The no-argument answer: every page with its entries, then how to read one. */
export function referenceIndex(pages: readonly ParsedPage[]): string {
  const body = pages
    .map(({ page, entries }) =>
      [
        `${page.id}: ${page.title} (${page.packageName} ${page.packageVersion})`,
        entryNamesLine(entries),
      ].join('\n'),
    )
    .join('\n\n');
  const full = `${body}\n\n${READ_ENTRY}`;
  if (full.length <= MAX_TEXT) return full;
  // Keep the closing line after clip's note, inside MAX_TEXT.
  return `${clip(body, MAX_TEXT - READ_ENTRY.length - 45)}\n\n${READ_ENTRY}`;
}

/** A page's intro and its entry names, `###` entries indented. */
function pageAnswer({ intro, entries }: ParsedPage): string {
  const list = entries
    .map(entry => (entry.level === 3 ? `  ${entry.name}` : entry.name))
    .join('\n');
  const body = intro ? `${intro}\n\nEntries:\n${list}` : `Entries:\n${list}`;
  if (body.length <= MAX_TEXT) return body;
  // Keep the whole answer, including clip's note and the line below, inside MAX_TEXT.
  return `${clip(body, MAX_TEXT - READ_SINGLE.length - 40)}\n${READ_SINGLE}`;
}

/** The close matches for a failed lookup: names containing `query`, or the first ten. */
function noEntry(where: string, query: string, all: readonly ReferenceEntry[]): string {
  const lowered = query.toLowerCase();
  const close = all
    .filter(entry => entry.name.toLowerCase().includes(lowered))
    .slice(0, 5)
    .map(entry => entry.name);
  if (close.length > 0) {
    return `No entry "${query}" on ${where}. Close matches: ${close.join(', ')}`;
  }
  return `No entry "${query}" on ${where}. Entries: ${all
    .slice(0, 10)
    .map(entry => entry.name)
    .join(', ')}`;
}

function ambiguous(query: string, matches: readonly ReferenceEntry[]): string {
  return `"${query}" matches several entries: ${names(matches)}. Pass one of them.`;
}

/** The preamble line announcing the reference, when this build bundles it. */
export function referencePreamble(pages: readonly ReferencePage[]): string | undefined {
  if (pages.length === 0) return undefined;
  return (
    'API reference: reference_read has the full jupyter, widgets and device APIs ' +
    `(pages: ${pages.map(page => page.id).join(', ')}).`
  );
}

/** The read-only `reference_read` tool (#1158). */
export function createReferenceTool(pages: readonly ReferencePage[] = []) {
  const parsed = parsedPages(pages);

  return defineTool({
    name: 'reference_read',
    description:
      'Read the bundled API reference for what notebook cells can call: the `jupyter` helpers ' +
      '(display, table, sql, chart, widget, params, result, host, prompt, ...), widgets and comms, ' +
      'and `device`, matching the versions this app ships. No arguments lists the pages and their ' +
      "entries; `page` gives a page's intro and entry list; `page` and `entry` give one entry in " +
      "full. Look an entry up before using a helper you aren't sure of.",
    parameters: obj({ page: opt(str()), entry: opt(str()) }),
    replay: 'safe',
    execute: async args => {
      if (parsed.length === 0) return fail(NOT_BUNDLED);
      const ids = parsed.map(candidate => candidate.page.id);

      if (args.page === undefined && args.entry === undefined) {
        return text(referenceIndex(parsed));
      }

      if (args.page === undefined) {
        const entry = args.entry!;
        const hits = parsed
          .map(candidate => ({ candidate, matches: bestMatches(candidate.entries, entry) }))
          .filter(hit => hit.matches.length > 0);
        if (hits.length === 0) {
          return fail(`No entry "${entry}" in the API reference. Pages: ${ids.join(', ')}.`);
        }
        if (hits.length > 1) {
          const pairs = hits.map(hit => `${hit.candidate.page.id}: ${names(hit.matches)}`);
          return fail(
            `"${entry}" matches entries on several pages. Pass page and entry: ${pairs.join('; ')}.`,
          );
        }
        const hit = hits[0]!;
        if (hit.matches.length > 1) return fail(ambiguous(entry, hit.matches));
        return text(clip(hit.matches[0]!.body));
      }

      const found = parsed.find(candidate => candidate.page.id === args.page);
      if (!found) return fail(`No reference page "${args.page}". Pages: ${ids.join(', ')}.`);

      if (args.entry === undefined) return text(pageAnswer(found));

      const matches = bestMatches(found.entries, args.entry);
      if (matches.length > 1) return fail(ambiguous(args.entry, matches));
      if (matches.length === 0) return fail(noEntry(found.page.id, args.entry, found.entries));
      return text(clip(matches[0]!.body));
    },
  });
}

export { NOT_BUNDLED };
