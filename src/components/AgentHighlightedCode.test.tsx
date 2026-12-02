import '../test/notebook-env';
import { render, waitFor } from '@testing-library/react';
import { describe, expect, it } from 'vitest';
import { AgentHighlightedCode } from './AgentHighlightedCode';

describe('AgentHighlightedCode', () => {
  it('starts as plain text and then colors a known language', async () => {
    const code = 'const answer = 42;';
    const { container } = render(<AgentHighlightedCode code={code} info="ts" />);

    // Plain text immediately, before the lazy grammar has loaded.
    expect(container.querySelectorAll('code span')).toHaveLength(0);
    expect(container.querySelector('code')?.textContent).toBe(code);

    await waitFor(() => {
      expect(container.querySelectorAll('code span').length).toBeGreaterThan(0);
    });
    expect(container.querySelector('code')?.textContent).toBe(code);
  });

  it('leaves unknown languages and plain-text labels as one text node', async () => {
    for (const info of ['definitely-not-a-language', 'text', '']) {
      const { container, unmount } = render(<AgentHighlightedCode code="hello" info={info} />);
      await Promise.resolve();
      expect(container.querySelectorAll('code span')).toHaveLength(0);
      expect(container.querySelector('code')?.textContent).toBe('hello');
      unmount();
    }
  });

  it('leaves very long fences plain', async () => {
    const code = 'const x = 1;'.repeat(2000);
    const { container } = render(<AgentHighlightedCode code={code} info="ts" />);
    await Promise.resolve();
    expect(container.querySelectorAll('code span')).toHaveLength(0);
    expect(container.querySelector('code')?.textContent).toBe(code);
  });

  it('never renders HTML from the fence', async () => {
    const code = '<img src=x onerror="alert(1)">\nconst x = 1;';
    const { container } = render(<AgentHighlightedCode code={code} info="ts" />);
    await waitFor(() => {
      expect(container.querySelectorAll('code span').length).toBeGreaterThan(0);
    });
    expect(container.querySelector('img')).toBeNull();
    expect(container.querySelector('code')?.textContent).toBe(code);
  });
});
