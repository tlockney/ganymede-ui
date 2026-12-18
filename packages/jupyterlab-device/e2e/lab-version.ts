// Picks the newest JupyterLab from `ganymede info --json`'s `lab_versions`,
// whatever order the list comes in (#1501).

/** Splits `4.7.0rc1` into its release numbers and pre-release tag. */
function parse(version: string): { nums: number[]; pre: string } {
  const m = /^(\d+(?:\.\d+)*)(.*)$/.exec(version);
  if (!m) return { nums: [], pre: version };
  return { nums: m[1].split('.').map(Number), pre: m[2] };
}

/** Negative when `a` is older than `b`, positive when newer. */
export function compareVersions(a: string, b: string): number {
  const pa = parse(a);
  const pb = parse(b);
  for (let i = 0; i < Math.max(pa.nums.length, pb.nums.length); i++) {
    const d = (pa.nums[i] ?? 0) - (pb.nums[i] ?? 0);
    if (d !== 0) return d;
  }
  // A release is newer than its pre-releases (4.7.0 > 4.7.0rc1).
  if (pa.pre === pb.pre) return 0;
  if (pa.pre === '') return 1;
  if (pb.pre === '') return -1;
  return pa.pre < pb.pre ? -1 : 1;
}

/** The newest version in `versions`, or undefined when it is empty. */
export function newestVersion(versions: readonly string[]): string | undefined {
  return versions.reduce<string | undefined>(
    (best, v) => (best === undefined || compareVersions(v, best) > 0 ? v : best),
    undefined,
  );
}
