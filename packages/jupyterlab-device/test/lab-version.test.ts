// The extension e2e runs against the newest installed JupyterLab, whatever
// order `ganymede info --json` lists them in (#1501).
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { compareVersions, newestVersion } from '../e2e/lab-version.ts';

test('picks the newest whether the list is newest or oldest first', () => {
  assert.equal(newestVersion(['4.7.0', '4.6.7']), '4.7.0');
  assert.equal(newestVersion(['4.6.7', '4.7.0']), '4.7.0');
  assert.equal(newestVersion(['4.6.7', '4.10.0', '4.7.0']), '4.10.0');
});

test('an empty list has no newest', () => {
  assert.equal(newestVersion([]), undefined);
});

test('a release is newer than its pre-releases', () => {
  assert.equal(newestVersion(['4.7.0rc1', '4.7.0', '4.7.0a2']), '4.7.0');
  assert.ok(compareVersions('4.7.0rc1', '4.7.0a2') > 0);
  assert.ok(compareVersions('4.7.0rc1', '4.6.9') > 0);
  assert.equal(compareVersions('4.7', '4.7.0'), 0);
});
