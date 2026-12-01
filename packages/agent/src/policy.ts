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

interface DestructiveShellRule {
  pattern: RegExp;
  reason: string;
}

const DESTRUCTIVE_SHELL_RULES: readonly DestructiveShellRule[] = [
  {
    pattern: /(?:^|[;&|(\n`])\s*(?:(?:command|builtin|env)\s+)?(?:rm|rmdir|unlink|shred|srm)\b/,
    reason: 'deletes files',
  },
  {
    pattern: /\bfind\b[^\n]*\s-delete\b/,
    reason: 'deletes files with find -delete',
  },
  {
    pattern: /\b(?:xargs|-exec)\b[^\n]*\brm\b/,
    reason: 'deletes files',
  },
  {
    pattern: /(?:^|[;&|(\n`])\s*(?:sudo|su|doas|pkexec)\b/,
    reason: 'elevates privileges',
  },
  {
    pattern:
      /(?:^|[;&|(\n`])\s*(?:mkfs(?:\.[A-Za-z0-9_]+)?|fdisk|parted|shutdown|reboot|halt|poweroff|killall|pkill)\b/,
    reason: 'modifies system state or terminates processes',
  },
  {
    pattern: /(?:^|[;&|(\n`])\s*diskutil\s+(?:erase\w*|unmount\w*|eject|apfs\s+delete\w*)\b/i,
    reason: 'modifies disks or volumes',
  },
  {
    pattern: /(?:^|[;&|(\n`])\s*dd\b[^\n]*\bif=/,
    reason: 'writes raw disk or device data',
  },
  {
    pattern: /(?:^|[;&|(\n`])\s*kill\s+[^\n]*(?:-9\b|-SIGKILL\b|-KILL\b)/,
    reason: 'force-terminates processes',
  },
  {
    pattern:
      /(?:^|[;&|(\n`])\s*git\s+(?:push\b|rm\b|reset\s+--hard\b|clean\b[^\n]*\s-[a-zA-Z]*f|branch\s+-D\b|checkout\s+--\s|restore\b|filter-branch\b)/,
    reason: 'performs a destructive or remote git operation',
  },
  {
    pattern:
      /\b(?:curl|wget)\b[^\n]*\|\s*(?:env\s+)?(?:sh|bash|zsh|dash|fish|python\d*|node|perl|ruby)\b/,
    reason: 'pipes remote content into a shell or interpreter',
  },
  {
    pattern: /(?:^|[;&|(\n`])\s*(?:chmod|chown)\b[^\n]*(?:\s-[a-zA-Z]*R\b|--recursive\b)/,
    reason: 'changes permissions or ownership recursively',
  },
  {
    pattern: /(?:>>?|tee(?:\s+-a)?)\s*(?:\/(?:etc|usr|bin|sbin|System|Library|var|dev)\/|~\/\.)/,
    reason: 'writes to system or dotfile paths',
  },
];

/**
 * Checks whether a shell command matches high-impact/destructive patterns that
 * must always require explicit one-time confirmation even in Full auto mode.
 * Returns a human-readable reason phrase when matched, or `null` when safe.
 */
export function detectDestructiveShellCommand(command: string): string | null {
  for (const rule of DESTRUCTIVE_SHELL_RULES) {
    if (rule.pattern.test(command)) return rule.reason;
  }
  return null;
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
