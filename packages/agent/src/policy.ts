// Approval mode and safety-valve policy for the built-in agent (#1121).
//
// Kept free of Pi runtime imports so unit tests stay fast and Rollup keeps it
// inside the lazy `agent-*` chunk.

import {
  clampMaxAutoRuns,
  DEFAULT_APPROVAL_MODE,
  DEFAULT_MAX_AUTO_RUNS,
  type AgentSettings,
} from './settings';
import type { ApprovalMode, ApprovalScope, SafetyValveNotice } from './types';

/** Number of consecutive execution failures before auto-mode pauses for confirmation. */
export const MAX_CONSECUTIVE_ERRORS = 3;

const SCOPE_ORDER: readonly ApprovalScope[] = ['kernel', 'file_write', 'shell'];

/** Maps a mutating tool name to its per-session approval risk scope. */
export function scopeForTool(toolName: string): ApprovalScope | undefined {
  switch (toolName) {
    case 'kernel_execute':
    case 'notebook_run_cells':
      return 'kernel';
    case 'file_write':
      return 'file_write';
    case 'shell_run':
      return 'shell';
    default:
      return undefined;
  }
}

/** Whether `mode` permits auto-approving tools in `scope` (before safety valves). */
export function modeAllowsScope(mode: ApprovalMode, scope: ApprovalScope): boolean {
  if (mode === 'full') return true;
  if (mode === 'notebook') return scope === 'kernel';
  return false;
}

/** Whether `mode` permits auto-applying `notebook_edit` without inline Accept/Reject (before safety valves). */
export function modeAllowsAutoEdit(mode: ApprovalMode): boolean {
  return mode === 'notebook' || mode === 'full';
}

const MAX_SHELL_INSPECT_DEPTH = 6;
const MAX_WRAPPER_UNWRAP = 16;

interface ShellSegment {
  words: string[];
  redirects: string[];
}

interface ParsedShell {
  pipelines: ShellSegment[][];
  substitutions: string[];
}

function readBalancedSubshell(input: string, start: number): { content: string; end: number } {
  let depth = 1;
  let i = start;
  let inSingle = false;
  let inDouble = false;
  while (i < input.length && depth > 0) {
    const ch = input[i]!;
    if (inSingle) {
      if (ch === "'") inSingle = false;
      i++;
      continue;
    }
    if (inDouble) {
      if (ch === '\\' && i + 1 < input.length) {
        i += 2;
        continue;
      }
      if (ch === '"') inDouble = false;
      else if (ch === '$' && input[i + 1] === '(') {
        depth++;
        i += 2;
        continue;
      }
      i++;
      continue;
    }
    if (ch === '\\' && i + 1 < input.length) {
      i += 2;
      continue;
    }
    if (ch === "'") {
      inSingle = true;
      i++;
    } else if (ch === '"') {
      inDouble = true;
      i++;
    } else if (ch === '$' && input[i + 1] === '(') {
      depth++;
      i += 2;
    } else if (ch === '(') {
      depth++;
      i++;
    } else if (ch === ')') {
      depth--;
      if (depth === 0) return { content: input.slice(start, i), end: i + 1 };
      i++;
    } else {
      i++;
    }
  }
  return { content: input.slice(start, i), end: i };
}

function readBacktick(input: string, start: number): { content: string; end: number } {
  let content = '';
  let i = start;
  while (i < input.length) {
    const ch = input[i]!;
    if (ch === '\\' && i + 1 < input.length) {
      const next = input[i + 1]!;
      content += next === '`' || next === '\\' || next === '$' ? next : '\\' + next;
      i += 2;
      continue;
    }
    if (ch === '`') return { content, end: i + 1 };
    content += ch;
    i++;
  }
  return { content, end: i };
}

/**
 * Splits a shell command line into pipeline groups of simple commands while
 * respecting single/double quotes, backslash escapes, redirections, and
 * `$()` / backtick command substitutions.
 */
function parseShellPipelines(input: string): ParsedShell {
  const pipelines: ShellSegment[][] = [];
  const substitutions: string[] = [];
  let currentPipeline: ShellSegment[] = [];
  let currentWords: string[] = [];
  let currentRedirects: string[] = [];
  let word = '';
  let hasWord = false;
  let expectRedirectTarget = false;

  const flushWord = () => {
    if (!hasWord) return;
    if (expectRedirectTarget) {
      currentRedirects.push(word);
      expectRedirectTarget = false;
    } else {
      currentWords.push(word);
    }
    word = '';
    hasWord = false;
  };

  const flushSegment = () => {
    flushWord();
    if (currentWords.length > 0 || currentRedirects.length > 0) {
      currentPipeline.push({ words: currentWords, redirects: currentRedirects });
      currentWords = [];
      currentRedirects = [];
    }
    expectRedirectTarget = false;
  };

  const flushPipeline = () => {
    flushSegment();
    if (currentPipeline.length > 0) {
      pipelines.push(currentPipeline);
      currentPipeline = [];
    }
  };

  for (let i = 0; i < input.length;) {
    const ch = input[i]!;

    if (ch === ' ' || ch === '\t' || ch === '\r') {
      flushWord();
      i++;
      continue;
    }

    if (ch === '#' && !hasWord) {
      while (i < input.length && input[i] !== '\n') i++;
      continue;
    }

    if (ch === "'") {
      hasWord = true;
      i++;
      while (i < input.length && input[i] !== "'") {
        word += input[i]!;
        i++;
      }
      if (i < input.length) i++;
      continue;
    }

    if (ch === '"') {
      hasWord = true;
      i++;
      while (i < input.length && input[i] !== '"') {
        const inner = input[i]!;
        if (inner === '\\' && i + 1 < input.length) {
          const next = input[i + 1]!;
          if (next === '\n') {
            i += 2;
          } else if (next === '"' || next === '\\' || next === '$' || next === '`') {
            word += next;
            i += 2;
          } else {
            word += '\\' + next;
            i += 2;
          }
        } else if (inner === '$' && input[i + 1] === '(') {
          const sub = readBalancedSubshell(input, i + 2);
          substitutions.push(sub.content);
          word += `$(${sub.content})`;
          i = sub.end;
        } else if (inner === '`') {
          const sub = readBacktick(input, i + 1);
          substitutions.push(sub.content);
          word += `\`${sub.content}\``;
          i = sub.end;
        } else {
          word += inner;
          i++;
        }
      }
      if (i < input.length) i++;
      continue;
    }

    if (ch === '\\') {
      if (i + 1 < input.length) {
        if (input[i + 1] === '\n') {
          i += 2;
        } else {
          word += input[i + 1]!;
          hasWord = true;
          i += 2;
        }
      } else {
        i++;
      }
      continue;
    }

    if (ch === '$' && input[i + 1] === '(') {
      const sub = readBalancedSubshell(input, i + 2);
      substitutions.push(sub.content);
      word += `$(${sub.content})`;
      hasWord = true;
      i = sub.end;
      continue;
    }

    if (ch === '`') {
      const sub = readBacktick(input, i + 1);
      substitutions.push(sub.content);
      word += `\`${sub.content}\``;
      hasWord = true;
      i = sub.end;
      continue;
    }

    if (ch === '\n' || ch === ';' || ch === '(' || ch === ')') {
      flushPipeline();
      i++;
      continue;
    }

    if (ch === '&') {
      if (input[i + 1] === '&') {
        flushPipeline();
        i += 2;
      } else if (input[i + 1] === '>') {
        flushWord();
        expectRedirectTarget = true;
        i += input[i + 2] === '>' ? 3 : 2;
      } else {
        flushPipeline();
        i++;
      }
      continue;
    }

    if (ch === '|') {
      if (input[i + 1] === '|') {
        flushPipeline();
        i += 2;
      } else if (input[i + 1] === '&') {
        flushSegment();
        i += 2;
      } else {
        flushSegment();
        i++;
      }
      continue;
    }

    if (ch === '>') {
      if (hasWord && /^\d+$/.test(word)) {
        // File-descriptor prefix like `1>` or `2>>`.
        word = '';
        hasWord = false;
      } else {
        flushWord();
      }
      i++;
      if (input[i] === '>' || input[i] === '|') {
        i++;
      }
      if (input[i] === '&') {
        // FD duplication such as `2>&1` or `>&-`, not a file path target.
        i++;
        while (i < input.length && /[0-9-]/.test(input[i]!)) i++;
      } else {
        expectRedirectTarget = true;
      }
      continue;
    }

    word += ch;
    hasWord = true;
    i++;
  }

  flushPipeline();
  return { pipelines, substitutions };
}

function baseCommand(word: string): string {
  const slash = word.lastIndexOf('/');
  return slash >= 0 ? word.slice(slash + 1) : word;
}

function isEnvAssignment(word: string): boolean {
  return /^[A-Za-z_][A-Za-z0-9_]*=/.test(word);
}

function isSensitiveWriteTarget(target: string): boolean {
  if (target === '/dev/null' || target === '/dev/stdout' || target === '/dev/stderr') {
    return false;
  }
  return (
    /^\/(?:etc|usr|bin|sbin|System|Library|var|dev)\//.test(target) ||
    /^(?:~|\$HOME|\$\{HOME\})\/\./.test(target)
  );
}

const PRIVILEGE_COMMANDS = new Set(['sudo', 'su', 'doas', 'pkexec']);
const DELETE_COMMANDS = new Set(['rm', 'rmdir', 'unlink', 'shred', 'srm']);
const SYSTEM_COMMANDS = new Set([
  'mkfs',
  'fdisk',
  'parted',
  'shutdown',
  'reboot',
  'halt',
  'poweroff',
  'killall',
  'pkill',
]);
const SHELL_COMMANDS = new Set(['sh', 'bash', 'zsh', 'dash', 'ksh', 'fish']);
const REMOTE_PIPE_INTERPRETER =
  /^(?:sh|bash|zsh|dash|ksh|fish|python\d*(?:\.\d+)?|node|perl|ruby)$/;
const KILL_FORCE_SIGNALS = new Set(['9', 'KILL', 'SIGKILL']);

const GIT_VALUE_OPTIONS = new Set([
  '-C',
  '-c',
  '--git-dir',
  '--work-tree',
  '--namespace',
  '--super-prefix',
  '--config-env',
  '--exec-path',
  '--list-cmds',
]);

const GIT_FLAG_OPTIONS = new Set([
  '-p',
  '-P',
  '--paginate',
  '--no-pager',
  '--bare',
  '--no-replace-objects',
  '--literal-pathspecs',
  '--glob-pathspecs',
  '--noglob-pathspecs',
  '--icase-pathspecs',
  '--no-optional-locks',
]);

type UnwrapResult =
  | { kind: 'destructive'; reason: string }
  | { kind: 'noop' }
  | { kind: 'command'; cmd: string; args: string[]; extraScripts: string[] };

/** Strips leading env assignments and transparent command wrappers (path, env, nice, timeout, xargs, ...). */
function unwrapCommandWords(words: string[]): UnwrapResult {
  const extraScripts: string[] = [];
  let i = 0;

  for (let steps = 0; steps < MAX_WRAPPER_UNWRAP && i < words.length; steps++) {
    while (i < words.length && isEnvAssignment(words[i]!)) i++;
    if (i >= words.length) return { kind: 'noop' };

    const cmd = baseCommand(words[i]!);
    if (!cmd) return { kind: 'noop' };
    if (PRIVILEGE_COMMANDS.has(cmd)) {
      return { kind: 'destructive', reason: 'elevates privileges' };
    }

    if (cmd === 'command') {
      i++;
      while (i < words.length && words[i]!.startsWith('-')) {
        const flag = words[i]!;
        i++;
        if (flag === '--') break;
        // `command -v` / `command -V` only inspects availability and does not execute.
        if (flag.includes('v') || flag.includes('V')) return { kind: 'noop' };
      }
      continue;
    }

    if (cmd === 'builtin' || cmd === 'nohup') {
      i++;
      if (words[i] === '--') i++;
      continue;
    }

    if (cmd === 'exec') {
      i++;
      while (i < words.length && words[i]!.startsWith('-')) {
        const flag = words[i]!;
        i++;
        if (flag === '--') break;
        if (flag === '-a' && i < words.length) i++;
      }
      continue;
    }

    if (cmd === 'time') {
      i++;
      while (i < words.length && words[i]!.startsWith('-')) {
        const flag = words[i]!;
        i++;
        if (flag === '--') break;
        if ((flag === '-f' || flag === '-o') && i < words.length) i++;
      }
      continue;
    }

    if (cmd === 'nice') {
      i++;
      while (i < words.length && words[i]!.startsWith('-')) {
        const flag = words[i]!;
        i++;
        if (flag === '--') break;
        if ((flag === '-n' || flag === '--adjustment') && i < words.length) i++;
      }
      continue;
    }

    if (cmd === 'ionice') {
      i++;
      while (i < words.length && words[i]!.startsWith('-')) {
        const flag = words[i]!;
        i++;
        if (flag === '--') break;
        if (
          (flag === '-c' || flag === '-n' || flag === '-p' || flag === '-P' || flag === '-u') &&
          i < words.length
        ) {
          i++;
        }
      }
      continue;
    }

    if (cmd === 'stdbuf') {
      i++;
      while (i < words.length && words[i]!.startsWith('-')) {
        const flag = words[i]!;
        i++;
        if (flag === '--') break;
        if ((flag === '-i' || flag === '-o' || flag === '-e') && i < words.length) i++;
      }
      continue;
    }

    if (cmd === 'env') {
      i++;
      while (i < words.length) {
        const tok = words[i]!;
        if (tok === '--') {
          i++;
          break;
        }
        if (tok === '-S' || tok === '--split-string') {
          if (i + 1 < words.length) extraScripts.push(words[i + 1]!);
          i += 2;
          continue;
        }
        if (tok.startsWith('--split-string=')) {
          extraScripts.push(tok.slice('--split-string='.length));
          i++;
          continue;
        }
        if (tok === '-u' || tok === '-C' || tok === '--unset' || tok === '--chdir') {
          i += 2;
          continue;
        }
        if (tok.startsWith('-') && tok !== '-') {
          i++;
          continue;
        }
        if (isEnvAssignment(tok)) {
          i++;
          continue;
        }
        break;
      }
      continue;
    }

    if (cmd === 'timeout') {
      i++;
      while (i < words.length && words[i]!.startsWith('-')) {
        const flag = words[i]!;
        i++;
        if (flag === '--') break;
        if (
          (flag === '-k' || flag === '-s' || flag === '--kill-after' || flag === '--signal') &&
          i < words.length
        ) {
          i++;
        }
      }
      // Skip mandatory positional <duration> argument (e.g. `5`, `10s`).
      if (i < words.length) i++;
      continue;
    }

    if (cmd === 'xargs') {
      i++;
      while (i < words.length && words[i]!.startsWith('-')) {
        const flag = words[i]!;
        i++;
        if (flag === '--') break;
        if (
          (flag === '-n' ||
            flag === '-P' ||
            flag === '-L' ||
            flag === '-I' ||
            flag === '-J' ||
            flag === '-s' ||
            flag === '-d' ||
            flag === '-E' ||
            flag === '-e' ||
            flag === '-a' ||
            flag === '--max-args' ||
            flag === '--max-procs' ||
            flag === '--replace' ||
            flag === '--delimiter' ||
            flag === '--eof' ||
            flag === '--arg-file') &&
          i < words.length
        ) {
          i++;
        }
      }
      continue;
    }

    return { kind: 'command', cmd, args: words.slice(i + 1), extraScripts };
  }

  return extraScripts.length > 0
    ? { kind: 'command', cmd: '', args: [], extraScripts }
    : { kind: 'noop' };
}

function extractShellInlineScript(args: string[]): string | null {
  for (let i = 0; i < args.length; i++) {
    const arg = args[i]!;
    if (arg === '--') return null;
    if (!arg.startsWith('-') && !arg.startsWith('+')) return null;
    if (/^-[a-zA-Z]*c$/.test(arg)) {
      return args[i + 1] ?? null;
    }
    // Options like `-o pipefail`, `-euo pipefail`, `+o errexit`, or `--rcfile path` take one argument.
    if (/^[-+][a-zA-Z]*o$/.test(arg) || arg === '--rcfile' || arg === '--init-file') {
      i++;
    }
  }
  return null;
}

function isForceKill(args: string[]): boolean {
  for (let i = 0; i < args.length; i++) {
    const arg = args[i]!;
    if (arg === '--') break;
    const upper = arg.toUpperCase();
    if (upper === '-9' || upper === '-KILL' || upper === '-SIGKILL') return true;
    if (arg === '-s' || arg === '--signal') {
      const next = (args[i + 1] ?? '').toUpperCase();
      if (KILL_FORCE_SIGNALS.has(next)) return true;
      i++;
      continue;
    }
    if (arg.startsWith('-s') && arg.length > 2) {
      if (KILL_FORCE_SIGNALS.has(arg.slice(2).toUpperCase())) return true;
    }
    if (arg.startsWith('--signal=')) {
      if (KILL_FORCE_SIGNALS.has(arg.slice('--signal='.length).toUpperCase())) return true;
    }
  }
  return false;
}

function isDestructiveGit(args: string[]): boolean {
  let i = 0;
  while (i < args.length) {
    const arg = args[i]!;
    if (GIT_VALUE_OPTIONS.has(arg)) {
      i += 2;
      continue;
    }
    if (
      GIT_FLAG_OPTIONS.has(arg) ||
      arg.startsWith('--git-dir=') ||
      arg.startsWith('--work-tree=') ||
      arg.startsWith('--namespace=') ||
      arg.startsWith('--exec-path=') ||
      arg.startsWith('--config-env=') ||
      arg.startsWith('--super-prefix=') ||
      /^-C.+/.test(arg) ||
      /^-c.+/.test(arg)
    ) {
      i++;
      continue;
    }
    break;
  }

  const sub = args[i];
  if (!sub) return false;
  const subArgs = args.slice(i + 1);
  if (sub === 'push' || sub === 'rm' || sub === 'restore' || sub === 'filter-branch') {
    return true;
  }
  if (sub === 'reset') {
    return subArgs.includes('--hard');
  }
  if (sub === 'clean') {
    return subArgs.some(a => a === '--force' || /^-[a-zA-Z]*f/.test(a));
  }
  if (sub === 'branch') {
    return (
      subArgs.includes('-D') ||
      (subArgs.some(a => a === '-d' || a === '--delete') &&
        subArgs.some(a => a === '-f' || a === '--force'))
    );
  }
  if (sub === 'checkout') {
    return subArgs.some(a => a === '--' || a === '.' || a === '--force' || /^-[a-zA-Z]*f/.test(a));
  }
  if (sub === 'switch') {
    return subArgs.some(a => a === '-f' || a === '--force' || a === '--discard-changes');
  }
  if (sub === 'stash') {
    return subArgs[0] === 'drop' || subArgs[0] === 'clear';
  }
  return false;
}

function inspectCommandWords(
  words: string[],
  depth: number,
): { reason: string | null; cmd: string } {
  const unwrapped = unwrapCommandWords(words);
  if (unwrapped.kind === 'destructive') return { reason: unwrapped.reason, cmd: '' };
  if (unwrapped.kind === 'noop') return { reason: null, cmd: '' };

  for (const script of unwrapped.extraScripts) {
    const nested = inspectShellCommand(script, depth + 1);
    if (nested) return { reason: nested, cmd: unwrapped.cmd };
  }

  const { cmd, args } = unwrapped;
  if (!cmd) return { reason: null, cmd: '' };

  if (SHELL_COMMANDS.has(cmd)) {
    const script = extractShellInlineScript(args);
    if (script !== null) {
      const nested = inspectShellCommand(script, depth + 1);
      if (nested) return { reason: nested, cmd };
    }
  }

  if (cmd === 'eval' && args.length > 0) {
    const nested = inspectShellCommand(args.join(' '), depth + 1);
    if (nested) return { reason: nested, cmd };
  }

  if (DELETE_COMMANDS.has(cmd)) {
    return { reason: 'deletes files', cmd };
  }
  if (cmd === 'truncate') {
    return { reason: 'truncates or overwrites files', cmd };
  }
  if (cmd === 'find') {
    if (args.includes('-delete')) {
      return { reason: 'deletes files with find -delete', cmd };
    }
    for (let i = 0; i < args.length; i++) {
      const arg = args[i]!;
      if (arg === '-exec' || arg === '-execdir' || arg === '-ok' || arg === '-okdir') {
        const subWords: string[] = [];
        for (i = i + 1; i < args.length; i++) {
          if (args[i] === ';' || args[i] === '+') break;
          subWords.push(args[i]!);
        }
        if (subWords.length > 0 && depth < MAX_SHELL_INSPECT_DEPTH) {
          const nested = inspectCommandWords(subWords, depth + 1);
          if (nested.reason) return { reason: nested.reason, cmd };
        }
      }
    }
  }

  if (SYSTEM_COMMANDS.has(cmd) || cmd.startsWith('mkfs.')) {
    return { reason: 'modifies system state or terminates processes', cmd };
  }

  if (cmd.toLowerCase() === 'diskutil') {
    const first = (args[0] ?? '').toLowerCase();
    const second = (args[1] ?? '').toLowerCase();
    if (
      first.startsWith('erase') ||
      first.startsWith('unmount') ||
      first === 'eject' ||
      (first === 'apfs' && second.startsWith('delete'))
    ) {
      return { reason: 'modifies disks or volumes', cmd };
    }
  }

  if (cmd === 'dd' && args.some(a => a.startsWith('if=') || a.startsWith('of='))) {
    return { reason: 'writes raw disk or device data', cmd };
  }

  if (cmd === 'kill' && isForceKill(args)) {
    return { reason: 'force-terminates processes', cmd };
  }

  if (cmd === 'git' && isDestructiveGit(args)) {
    return { reason: 'performs a destructive or remote git operation', cmd };
  }

  if (
    (cmd === 'chmod' || cmd === 'chown') &&
    args.some(a => a === '--recursive' || /^-[a-zA-Z]*R/.test(a))
  ) {
    return { reason: 'changes permissions or ownership recursively', cmd };
  }

  if (cmd === 'tee') {
    let optionsEnded = false;
    for (const arg of args) {
      if (!optionsEnded && arg === '--') {
        optionsEnded = true;
        continue;
      }
      if (!optionsEnded && arg.startsWith('-') && arg !== '-') continue;
      if (isSensitiveWriteTarget(arg)) {
        return { reason: 'writes to system or dotfile paths', cmd };
      }
    }
  }

  return { reason: null, cmd };
}

function inspectShellCommand(command: string, depth: number): string | null {
  if (depth > MAX_SHELL_INSPECT_DEPTH || !command.trim()) return null;
  const parsed = parseShellPipelines(command);

  for (const sub of parsed.substitutions) {
    const nested = inspectShellCommand(sub, depth + 1);
    if (nested) return nested;
  }

  for (const pipeline of parsed.pipelines) {
    let sawRemoteDownload = false;
    for (const segment of pipeline) {
      for (const target of segment.redirects) {
        if (isSensitiveWriteTarget(target)) {
          return 'writes to system or dotfile paths';
        }
      }
      const result = inspectCommandWords(segment.words, depth);
      if (result.reason) return result.reason;
      if (sawRemoteDownload && REMOTE_PIPE_INTERPRETER.test(result.cmd)) {
        return 'pipes remote content into a shell or interpreter';
      }
      if (result.cmd === 'curl' || result.cmd === 'wget') {
        sawRemoteDownload = true;
      }
    }
  }

  return null;
}

/**
 * Best-effort check for high-impact or destructive `shell_run` commands that
 * require explicit one-time confirmation even in Full auto mode.
 * Returns a human-readable reason phrase when matched, or `null` otherwise.
 * Applies to `shell_run` only (kernel code and notebook cells are not parsed).
 */
export function detectDestructiveShellCommand(command: string): string | null {
  return inspectShellCommand(command, 0);
}

export type PolicyDecision =
  | { autoApprove: true; scope?: ApprovalScope }
  | { autoApprove: false; scope?: ApprovalScope; safetyValve?: SafetyValveNotice };

export interface PolicyContext {
  trusted: boolean;
}

/**
 * Mutable per-session approval state shared between `AgentSessionController`
 * and `createNotebookExtension`'s `beforeTool` hook (#1121).
 */
export class ApprovalPolicy {
  private defaultMode: ApprovalMode;
  private sessionModeOverride: ApprovalMode | undefined;
  private maxRuns: number;
  private sessionScopes = new Set<ApprovalScope>();
  private autoRuns = 0;
  private errorStreak = 0;

  constructor(options: { approvalMode?: ApprovalMode; maxAutoRuns?: number } = {}) {
    this.defaultMode = options.approvalMode ?? DEFAULT_APPROVAL_MODE;
    this.maxRuns = clampMaxAutoRuns(options.maxAutoRuns ?? DEFAULT_MAX_AUTO_RUNS);
  }

  get effectiveMode(): ApprovalMode {
    return this.sessionModeOverride ?? this.defaultMode;
  }

  get maxAutoRuns(): number {
    return this.maxRuns;
  }

  get autoRunCount(): number {
    return this.autoRuns;
  }

  get consecutiveErrors(): number {
    return this.errorStreak;
  }

  /** Ordered list of extra tool scopes granted for this session. */
  scopes(): ApprovalScope[] {
    return SCOPE_ORDER.filter(s => this.sessionScopes.has(s));
  }

  /** True when the effective mode is auto or any tool scope is granted for the session. */
  isAnyAutoEnabled(): boolean {
    return this.effectiveMode !== 'ask' || this.sessionScopes.size > 0;
  }

  /** Evaluates whether a tool call may run automatically or requires user approval. */
  evaluateTool(
    toolName: string,
    args: Record<string, unknown>,
    ctx: PolicyContext,
  ): PolicyDecision {
    const scope = scopeForTool(toolName);
    if (!scope) return { autoApprove: true };

    if (!ctx.trusted) {
      return {
        autoApprove: false,
        scope,
        safetyValve: {
          reason: 'untrusted_notebook',
          message:
            'Safety valve: this notebook is untrusted. Trust the notebook to enable auto-run.',
          canContinueAuto: false,
        },
      };
    }

    if (toolName === 'shell_run' && typeof args.command === 'string') {
      const danger = detectDestructiveShellCommand(args.command);
      if (danger) {
        return {
          autoApprove: false,
          scope,
          safetyValve: {
            reason: 'destructive_command',
            message: `Safety valve: command ${danger}.`,
            canContinueAuto: false,
          },
        };
      }
    }

    const wantsAuto = modeAllowsScope(this.effectiveMode, scope) || this.sessionScopes.has(scope);
    if (!wantsAuto) {
      return { autoApprove: false, scope };
    }

    if (this.errorStreak >= MAX_CONSECUTIVE_ERRORS) {
      return {
        autoApprove: false,
        scope,
        safetyValve: {
          reason: 'consecutive_errors',
          message: `Safety valve: ${this.errorStreak} executions failed in a row.`,
          canContinueAuto: true,
        },
      };
    }

    if (this.autoRuns >= this.maxRuns) {
      return {
        autoApprove: false,
        scope,
        safetyValve: {
          reason: 'budget_exceeded',
          message: `Safety valve: reached ${this.maxRuns} auto-runs on this request.`,
          canContinueAuto: true,
        },
      };
    }

    return { autoApprove: true, scope };
  }

  /** Whether `notebook_edit` can auto-apply without queuing an inline Accept/Reject card. */
  canAutoApproveEdit(ctx: PolicyContext): boolean {
    if (!ctx.trusted) return false;
    if (!modeAllowsAutoEdit(this.effectiveMode)) return false;
    if (this.errorStreak >= MAX_CONSECUTIVE_ERRORS) return false;
    if (this.autoRuns >= this.maxRuns) return false;
    return true;
  }

  /** Records one auto-approved execution against the per-turn budget. */
  recordAutoRun(): void {
    this.autoRuns += 1;
  }

  /** Records the outcome of an executed mutating tool call for the error circuit breaker. */
  recordExecutionResult(ok: boolean): void {
    if (ok) {
      this.errorStreak = 0;
    } else {
      this.errorStreak += 1;
    }
  }

  /** Resets per-turn safety-valve counters when the user submits a new prompt. */
  onNewTurn(): void {
    this.autoRuns = 0;
    this.errorStreak = 0;
  }

  /** Resets soft safety-valve counters when the user explicitly chooses Continue auto-run. */
  continueAutoRun(): void {
    this.autoRuns = 0;
    this.errorStreak = 0;
  }

  /** Grants per-session auto-approval for one specific tool risk scope. */
  grantSessionScope(scope: ApprovalScope): void {
    this.sessionScopes.add(scope);
  }

  /** Overrides the approval mode for the current session (e.g., from the header mode pill). */
  setSessionMode(mode: ApprovalMode): void {
    this.sessionModeOverride = mode;
    this.sessionScopes.clear();
    this.autoRuns = 0;
    this.errorStreak = 0;
  }

  /** Syncs default mode and auto-run budget after Settings change. */
  syncSettings(
    next: Pick<AgentSettings, 'approvalMode' | 'maxAutoRuns'>,
    previous?: Pick<AgentSettings, 'approvalMode' | 'maxAutoRuns'>,
  ): void {
    this.defaultMode = next.approvalMode;
    this.maxRuns = clampMaxAutoRuns(next.maxAutoRuns);
    if (previous && next.approvalMode !== previous.approvalMode) {
      this.sessionModeOverride = undefined;
      this.sessionScopes.clear();
      this.autoRuns = 0;
      this.errorStreak = 0;
    }
  }

  /** Clears all session overrides, grants, and counters (e.g., on New conversation or disable). */
  reset(): void {
    this.sessionModeOverride = undefined;
    this.sessionScopes.clear();
    this.autoRuns = 0;
    this.errorStreak = 0;
  }
}
