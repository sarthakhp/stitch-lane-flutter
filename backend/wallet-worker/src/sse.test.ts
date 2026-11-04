import { describe, expect, it } from 'vitest';
import { SseUsageTracker } from './sse';

const chunk = (obj: unknown) => `data: ${JSON.stringify(obj)}\r\n\r\n`;

describe('SseUsageTracker', () => {
  it('keeps the last usage seen', () => {
    const t = new SseUsageTracker();
    t.feed(chunk({ candidates: [], usageMetadata: { promptTokenCount: 10 } }));
    t.feed(chunk({ candidates: [], usageMetadata: { promptTokenCount: 10, candidatesTokenCount: 5 } }));
    expect(t.usage).toEqual({ promptTokenCount: 10, candidatesTokenCount: 5 });
  });

  it('reads a line split across network chunks', () => {
    const t = new SseUsageTracker();
    const line = chunk({ usageMetadata: { promptTokenCount: 7, candidatesTokenCount: 3 } });
    for (const part of [line.slice(0, 9), line.slice(9, 30), line.slice(30)]) t.feed(part);
    expect(t.usage?.candidatesTokenCount).toBe(3);
  });

  it('reads a last line with no trailing newline once finished', () => {
    const t = new SseUsageTracker();
    t.feed(`data: ${JSON.stringify({ usageMetadata: { promptTokenCount: 1 } })}`);
    expect(t.usage).toBeUndefined();
    t.finish();
    expect(t.usage?.promptTokenCount).toBe(1);
  });

  it('ignores junk and chunks without usage', () => {
    const t = new SseUsageTracker();
    t.feed('data: {not json}\n\n: comment\n\n');
    t.feed(chunk({ candidates: [{ content: { parts: [{ text: 'hi' }] } }] }));
    expect(t.usage).toBeUndefined();
  });
});
