## 2026-12-13, Flaky askThenSwitch App test (#1359)

`askThenSwitch` in `src/App.test.tsx` failed about 1 run in 20 to 40 with
`expected true to be false` on `expect(await ask()).toBe(false)`: the
command did not meet the Unsaved edits dialog.

**Cause.** `openMoons` waited for the pane to show `work/Moons.ipynb` and
then for an `^Edited` button. The pane shows the new path one render
before its controller reaches the app (`onController` runs in an effect).
In between, the app still holds Orbits' controller, which is dirty and
whose path is not the open one. The toolbar shows `Edited` from that
controller, so the wait was already satisfied, while `guardClose` (which
only saves a controller whose path is the open path) saw nothing to
save and let the command through. A test bug, not an app one: a person
cannot ask a command inside that one-effect gap, and the app is
right to ignore a controller for another notebook.

**Fix.** `openMoons` also waits for the `Moons` title button, which the
toolbar takes from the controller the app holds, before the `Edited`
wait. No retries and no longer timeouts. The app is unchanged.

**Runs** of `npx vitest run src/App.test.tsx -t "asked on the first server"`
(the four askThenSwitch tests), 40 runs each:

|                                 | Failing runs |
| ------------------------------- | ------------ |
| Before, idle machine            | 1 of 40      |
| Before, 4 busy loops on 4 cores | 1 of 40      |
| After, idle machine             | 0 of 40      |
| After, 4 busy loops on 4 cores  | 0 of 40      |
