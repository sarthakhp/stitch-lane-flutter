import type { GeminiUsage } from './pricing';

/**
 * Reads Gemini's `alt=sse` stream as it passes through and remembers the last
 * `usageMetadata` it carried, which is the full usage of the call. Billing
 * comes from this, so it must never miss one split across network chunks.
 */
export class SseUsageTracker {
  private buffer = '';
  usage: GeminiUsage | undefined;

  feed(text: string): void {
    this.buffer += text;
    let newline: number;
    while ((newline = this.buffer.indexOf('\n')) >= 0) {
      const line = this.buffer.slice(0, newline).replace(/\r$/, '');
      this.buffer = this.buffer.slice(newline + 1);
      this.readLine(line);
    }
  }

  /** Call once the stream has ended, for a final line with no trailing newline. */
  finish(): void {
    if (this.buffer.length > 0) this.readLine(this.buffer.replace(/\r$/, ''));
    this.buffer = '';
  }

  private readLine(line: string): void {
    if (!line.startsWith('data:')) return;
    const payload = line.slice(5).trim();
    if (!payload || payload === '[DONE]') return;
    try {
      const usage = (JSON.parse(payload) as { usageMetadata?: GeminiUsage }).usageMetadata;
      if (usage) this.usage = usage;
    } catch {
      // A malformed line is skipped; the next chunk carries usage again.
    }
  }
}
