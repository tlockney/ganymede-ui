import React from 'react';
import ReactDOM from 'react-dom/client';
import { registerSW } from 'virtual:pwa-register';
import { App } from './App';
import { ShortcutsSheet } from './components/ShortcutsSheet';
import { startTheme } from './lib/app-theme';
import { startCodeFont } from './lib/code-font';
import { startCrashReports } from './lib/crash-reports';
import { untrackRequestStatuses } from './lib/kernel-status';
import { appCommands, exposeHooks, requestAppCommands } from './lib/native';
import { registerAppCommands } from './lib/shortcuts';

import './styles/app.css';
import './styles/jupyter.css';

registerSW({ immediate: true });
// Before any kernel connects: a debug or interrupt request's statuses
// aren't the kernel's (#485).
untrackRequestStatuses();
// The UI theme and appearance (#856): the app's choice, or this browser's.
startTheme();
// The code font (#354): the app's choice, or this browser's.
startCodeFont();
// Only when the user turned reports on (#319); otherwise the SDK isn't loaded.
void startCrashReports();

// The Apple apps' Settings › Shortcuts (#332) shows only the shortcuts.
const shortcutsOnly = new URLSearchParams(window.location.search).get('view') === 'shortcuts';
if (shortcutsOnly) {
  document.documentElement.classList.add('shortcuts-only');
  // The app lists its own commands here too (#1169), so their keys can be
  // set: it answers this request with an `app-commands` command, as it
  // does a notebook page's palette. A browser has no app to ask.
  exposeHooks({
    save: async () => false,
    command: async (id, arg) => {
      if (id !== 'app-commands') return false;
      const list = appCommands(arg);
      if (!list) return false;
      registerAppCommands(list);
      return true;
    },
    call: async () => undefined,
  });
  requestAppCommands();
}

ReactDOM.createRoot(document.getElementById('root') as HTMLElement).render(
  <React.StrictMode>
    {shortcutsOnly ? <ShortcutsSheet embedded onClose={() => {}} /> : <App />}
  </React.StrictMode>,
);
