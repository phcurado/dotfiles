import { execFile } from "node:child_process";
import { createHash, randomBytes } from "node:crypto";
import { unlinkSync } from "node:fs";
import { mkdir, realpath } from "node:fs/promises";
import { createServer, type Socket } from "node:net";
import { homedir } from "node:os";
import { join } from "node:path";
import { createInterface } from "node:readline";
import { promisify } from "node:util";

const execFileAsync = promisify(execFile);

async function resolveScope(cwd: string): Promise<string> {
  if (process.env.PI_REVIEW_SCOPE) return process.env.PI_REVIEW_SCOPE;
  const block = process.env.REX_BLOCK;
  if (block) {
    try {
      const bin = process.env.REX_BIN_DIR ? join(process.env.REX_BIN_DIR, "rex") : "rex";
      const { stdout } = await execFileAsync(bin, ["api", "call", "-s", block, "session.list_blocks", "{}"], { timeout: 1000 });
      const me = (JSON.parse(stdout)?.blocks || []).find((b: any) => b?.block_id === block);
      const win = me?.window_id || me?.label?.match(/^(?:pi|term):(window:.+)$/)?.[1];
      if (typeof win === "string" && win) return win;
    } catch {}
  }
  return realpath(cwd);
}

export type AskRequest = {
  id: number;
  file: string;
  side: string;
  first: number;
  last: number;
  question: string;
  excerpt: string;
};

export type DraftSnapshot = {
  verdicts: Record<string, "approved" | "disapproved">;
  index: number;
  notes: { path: string; side: string; first: number; last: number; lines: string[] }[];
  edits?: Record<string, string>;
};

export type ServerEvent =
  | { type: "answer_delta"; id: number; delta: string }
  | { type: "answer_done"; id: number }
  | { type: "answer_error"; id: number; error: string }
  | { type: "file_added"; index: number; file: object }
  | { type: "file_updated"; index: number; file: object }
  | { type: "turn_done" };

export type Decision =
  | { action: "cancel" }
  | { action: "submit"; approved: { index: number; content: string }[]; disapproved: number[]; feedback?: string };

export type Channel = {
  decision: Promise<Decision>;
  broadcast: (event: ServerEvent) => void;
};

export type ChannelHandlers = {
  ready: () => void;
  getProposal: () => object;
  onDraft: (draft: DraftSnapshot) => void;
  onAsk: (req: AskRequest, emit: (ev: ServerEvent) => void, sig: AbortSignal) => Promise<void>;
};

// Private bidirectional NDJSON Unix socket per active review.
export function openChannel(cwd: string, signal: AbortSignal, handlers: ChannelHandlers): Channel {
  const clients = new Set<Socket>();
  const asks = new Set<AbortController>();
  let settled = false;
  let resolveDecision!: (d: Decision) => void;
  const result = new Promise<Decision>((r) => { resolveDecision = r; });

  const broadcast = (ev: ServerEvent) => {
    const line = JSON.stringify(ev) + "\n";
    for (const c of clients) if (!c.destroyed && c.writable) c.write(line);
  };

  const finish = (d: Decision) => {
    if (settled) return;
    settled = true;
    for (const a of asks) a.abort();
    asks.clear();
    resolveDecision(d);
  };

  const decision = (async () => {
    const dir = join(process.env.XDG_STATE_HOME || join(homedir(), ".local/state"), "step-review");
    await mkdir(dir, { recursive: true, mode: 0o700 });
    const root = await realpath(cwd);
    const scope = await resolveScope(cwd);
    const id = randomBytes(3).toString("hex");
    const sockPath = join(dir, `${createHash("sha256").update(scope).digest("hex").slice(0, 16)}-${process.pid}-${id}.sock`);
    const onAbort = () => finish({ action: "cancel" });

    const server = createServer((socket) => {
      clients.add(socket);
      let activeAsk: AbortController | undefined;
      const send = (ev: ServerEvent) => { if (!socket.destroyed && socket.writable) socket.write(JSON.stringify(ev) + "\n"); };

      socket.on("close", () => {
        clients.delete(socket);
        if (activeAsk) { activeAsk.abort(); asks.delete(activeAsk); }
      });
      socket.on("error", () => socket.destroy());

      createInterface({ input: socket }).on("line", (line) => {
        if (!line.trim() || settled) return;
        let msg: Record<string, any>;
        try { msg = JSON.parse(line); } catch { socket.destroy(); return; }

        if (msg.action === "ask" && typeof msg.id === "number" && typeof msg.question === "string") {
          if (activeAsk) { activeAsk.abort(); asks.delete(activeAsk); }
          const ctrl = new AbortController();
          activeAsk = ctrl;
          asks.add(ctrl);
          const req: AskRequest = {
            id: msg.id,
            file: String(msg.file || ""),
            side: String(msg.side || "proposal"),
            first: Number(msg.first) || 1,
            last: Number(msg.last) || 1,
            question: msg.question,
            excerpt: String(msg.excerpt || ""),
          };
          void handlers.onAsk(req, send, ctrl.signal)
            .catch((e) => { if (!ctrl.signal.aborted) send({ type: "answer_error", id: req.id, error: String(e?.message || e) }); })
            .finally(() => { if (activeAsk === ctrl) activeAsk = undefined; asks.delete(ctrl); });
          return;
        }

        if (msg.action === "ask_cancel") {
          if (activeAsk) { activeAsk.abort(); asks.delete(activeAsk); activeAsk = undefined; }
          return;
        }

        if (msg.action === "draft" && msg.draft && typeof msg.draft === "object") {
          handlers.onDraft(msg.draft as DraftSnapshot);
          return;
        }

        if (msg.action === "cancel") return finish({ action: "cancel" });

        if (msg.action === "submit") {
          const approved = Array.isArray(msg.approved)
            ? msg.approved.filter((x: any) => typeof x?.index === "number" && typeof x?.content === "string")
            : [];
          const disapproved = Array.isArray(msg.disapproved)
            ? msg.disapproved.filter((x: any) => typeof x === "number")
            : [];
          const feedback = typeof msg.feedback === "string" && msg.feedback.trim() ? msg.feedback.trim() : undefined;
          return finish({ action: "submit", approved, disapproved, feedback });
        }

        socket.destroy();
      });

      socket.write(JSON.stringify({ type: "proposal", root, ...handlers.getProposal() }) + "\n");
    });

    const onExit = () => { try { unlinkSync(sockPath); } catch {} };
    try {
      signal.throwIfAborted();
      signal.addEventListener("abort", onAbort, { once: true });
      await new Promise<void>((res, rej) => { server.once("error", rej); server.listen(sockPath, res); });
      process.once("exit", onExit);
      signal.throwIfAborted();
      handlers.ready();
      return await result;
    } finally {
      process.off("exit", onExit);
      signal.removeEventListener("abort", onAbort);
      for (const a of asks) a.abort();
      for (const c of clients) c.destroy();
      if (server.listening) await new Promise<void>((res) => server.close(() => res()));
    }
  })();

  return { decision, broadcast };
}
