import { execFile } from "node:child_process";
import { promisify } from "node:util";
import type { Plugin } from "@opencode/plugin";

interface CheckpointOptions {
  readonly run: (sessionID: string) => Promise<void>;
  readonly warn: () => void;
  readonly debounceMs?: number;
  readonly retryMs?: number;
}

/**
 * Upload the latest idle session without overlapping transfers.
 */
export const createCheckpoints = ({ run, warn, debounceMs = 10_000, retryMs = 60_000 }: CheckpointOptions) => {
  let pending: string | undefined;
  let running = false;
  let stopped = false;
  let timer: ReturnType<typeof setTimeout> | undefined;

  const schedule = (delay: number): void => {
    clearTimeout(timer);
    if (stopped) return;
    timer = setTimeout(() => { void flush(); }, delay);
    timer.unref();
  };

  const flush = async (): Promise<void> => {
    if (running || stopped || !pending) return;
    clearTimeout(timer);
    const sessionID = pending;
    pending = undefined;
    running = true;
    let failed = false;
    try {
      await run(sessionID);
    } catch {
      pending ??= sessionID;
      failed = true;
      warn();
    } finally {
      running = false;
      if (pending) schedule(failed ? retryMs : debounceMs);
    }
  };

  return {
    idle: (sessionID: string): void => {
      pending = sessionID;
      schedule(debounceMs);
    },
    flush,
    stop: (): void => {
      stopped = true;
      clearTimeout(timer);
    },
  };
};

const executeFile = promisify(execFile);

export default {
  id: "opencode-remote-checkpoints",
  setup: async (ctx: Plugin.Context): Promise<Plugin.Cleanup> => {
    const command = ctx.options.command;
    if (typeof command !== "string" || !command.startsWith("/")) {
      throw new Error("opencode-remote-checkpoints requires an absolute command path");
    }
    const checkpoints = createCheckpoints({
      run: async (sessionID) => {
        // The command checks the repository allowlist and the session's idle
        // status again. An event alone is not authority to export a repository.
        await executeFile(command, ["push", "--automatic", "--session", sessionID], {
          cwd: ctx.location.directory,
          timeout: 300_000,
          maxBuffer: 1024 * 1024,
        });
      },
      warn: () => {
        console.warn("[opencode-remote-checkpoints] Upload failed; retrying in 60 seconds. Run wt sandbox push --session ID for details. Remote work is unchanged.");
      },
    });
    const controller = new AbortController();
    const events = (async (): Promise<void> => {
      try {
        for await (const event of ctx.event.subscribe({ types: ["session.idle"], signal: controller.signal })) {
          try {
            const session = await ctx.session.get({ sessionID: event.data.sessionID });
            if (session.parentID || session.location.directory !== ctx.location.directory) continue;
            checkpoints.idle(session.id);
          } catch {
            // Deleting a session after its idle event must not stop the listener.
            console.warn("[opencode-remote-checkpoints] Could not inspect idle session; skipped checkpoint.");
          }
        }
      } catch (error) {
        if (!controller.signal.aborted) console.warn("[opencode-remote-checkpoints] Event subscription failed", error);
      }
    })();
    return async (): Promise<void> => {
      checkpoints.stop();
      controller.abort();
      await events;
    };
  },
};
