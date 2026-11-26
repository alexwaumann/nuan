import { EventEmitter } from "node:events";

/**
 * In-process job tracking: one background job per message at a time, a small
 * concurrency cap, and change notifications for SSE subscribers.
 */
export class Jobs {
  private readonly active = new Map<string, Promise<void>>();
  private readonly events = new EventEmitter();
  private running = 0;
  private readonly waiting: (() => void)[] = [];

  constructor(private readonly concurrency = 3) {
    this.events.setMaxListeners(0);
  }

  isBusy(messageId: string) {
    return this.active.has(messageId);
  }

  /** Start `fn` in the background for this message. Returns false if one is already running. */
  start(messageId: string, fn: () => Promise<void>): boolean {
    if (this.active.has(messageId)) return false;
    const p = (async () => {
      await this.acquire();
      try {
        await fn();
      } catch (err) {
        console.error(`[jobs] ${messageId}:`, (err as Error).message);
      } finally {
        this.release();
        this.active.delete(messageId);
        this.changed(messageId);
      }
    })();
    this.active.set(messageId, p);
    return true;
  }

  /** Wait for a message's job to finish (tests, shutdown). */
  async settle(messageId: string) {
    await this.active.get(messageId);
  }

  async settleAll() {
    await Promise.all([...this.active.values()]);
  }

  changed(messageId: string) {
    this.events.emit(messageId);
  }

  subscribe(messageId: string, fn: () => void): () => void {
    this.events.on(messageId, fn);
    return () => this.events.off(messageId, fn);
  }

  private async acquire() {
    if (this.running < this.concurrency) {
      this.running++;
      return;
    }
    await new Promise<void>((r) => this.waiting.push(r));
    this.running++;
  }

  private release() {
    this.running--;
    this.waiting.shift()?.();
  }
}
