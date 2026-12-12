import type { AgentToolResult, ExtensionAPI, ExtensionContext } from "@earendil-works/pi-coding-agent";
import { createEditToolDefinition, createWriteToolDefinition, withFileMutationQueue } from "@earendil-works/pi-coding-agent";
import { Type } from "typebox";
import { constants } from "node:fs";
import { access, mkdir, readFile, writeFile } from "node:fs/promises";
import { homedir } from "node:os";
import { dirname, isAbsolute, join, relative } from "node:path";
import { openChannel, type Channel, type Decision, type DraftSnapshot } from "./review/channel.ts";
import { createQA } from "./review/qa.ts";

const STATE_PATH = join(homedir(), ".pi/agent/review-state.json");

type Mode = "on" | "off";
type Change = { path: string; relPath: string; reason: string; original: string | null; proposed: string };
type Draft = { files: Change[]; ready: boolean; turnDone: boolean; savedDraft?: DraftSnapshot; controller: AbortController; channel: Channel };

type ReviewState =
  | { kind: "idle" }
  | { kind: "collecting"; draft: Draft; done: Promise<void>; hadPrior: boolean }
  | { kind: "awaiting"; draft: Draft; done: Promise<void> }
  | { kind: "applying"; draft: Draft; done: Promise<void> };

async function snapshot(path: string): Promise<string | null> {
  try { return await readFile(path, "utf8"); }
  catch (e) { if ((e as NodeJS.ErrnoException).code === "ENOENT") return null; throw e; }
}

async function loadMode(): Promise<Mode> {
  const raw = await snapshot(STATE_PATH);
  const state = JSON.parse(raw || "{}");
  return state.mode === "off" || state.enabled === false ? "off" : "on";
}

async function applyFiles(entries: { file: Change; content: string }[], signal: AbortSignal) {
  const verify = async (f: Change) => {
    signal.throwIfAborted();
    if (await snapshot(f.path) !== f.original) throw new Error(`${f.relPath} changed on disk. Re-read before editing.`);
  };
  await Promise.all(entries.map((e) => verify(e.file)));
  for (const { file, content } of entries) {
    await withFileMutationQueue(file.path, async () => {
      await verify(file);
      await mkdir(dirname(file.path), { recursive: true });
      signal.throwIfAborted();
      await writeFile(file.path, content, file.original === null ? { flag: "wx" } : {});
    });
  }
}

export default function (pi: ExtensionAPI) {
  if (process.env.PI_SUBAGENT_CHILD === "1") return;

  let mode: Mode = "on";
  let state: ReviewState = { kind: "idle" };
  let turnFailed = false;

  const isActive = (draft: Draft) => state.kind !== "idle" && state.draft === draft;
  const stageEnabled = (ctx: ExtensionContext) => ctx.mode === "tui" && mode === "on";
  const serialize = (f: Change) => ({ path: f.relPath, reason: f.reason, original: f.original, proposed: f.proposed });

  function showWidget(ctx: ExtensionContext, draft: Draft) {
    const n = draft.files.length;
    const target = n === 1 ? draft.files[0].relPath : `${n} files`;
    const key = process.env.REX_BLOCK ? "Ctrl-a r (or Space ar)" : "Space ar";
    ctx.ui.setWidget("edit-review", [`${key} to review ${target} in Neovim`]);
    ctx.ui.setStatus("review", `review ${n}`);
  }

  async function cancelReview(notifyChat: boolean): Promise<boolean> {
    if (state.kind === "idle" || state.kind === "applying") return false;
    const { draft, done } = state;
    draft.controller.abort();
    await done;
    if (notifyChat) {
      pi.sendMessage({ customType: "review-cancelled", content: "Review cancelled. Nothing applied.", display: true }, { triggerTurn: false });
    }
    return true;
  }

  async function handleDecision(draft: Draft, reply: Decision) {
    if (reply.action === "cancel") {
      return { content: "Review rejected. Nothing applied. Wait for instructions.", triggerTurn: false };
    }
    const approved: { file: Change; content: string }[] = [];
    const seen = new Set<number>();
    for (const item of reply.approved) {
      const f = draft.files[item.index];
      if (f && !seen.has(item.index)) { seen.add(item.index); approved.push({ file: f, content: item.content }); }
    }
    if (approved.length && isActive(draft)) {
      state = { kind: "applying", draft, done: (state as Exclude<ReviewState, { kind: "idle" }>).done };
      await applyFiles(approved, draft.controller.signal);
    }

    const disapproved = reply.disapproved.filter((i) => !seen.has(i) && draft.files[i]).map((i) => draft.files[i].relPath);
    const edited = approved.filter((e) => e.content !== e.file.proposed).map((e) => e.file.relPath);
    const parts: string[] = [];
    if (approved.length) {
      parts.push(`Approved and applied: ${approved.map((e) => e.file.relPath).join(", ")}.${edited.length ? ` User edited: ${edited.join(", ")}. Re-read.` : ""}`);
    } else {
      parts.push("Nothing applied.");
    }
    if (disapproved.length) parts.push(`Disapproved (not applied): ${disapproved.join(", ")}.`);
    if (reply.feedback) parts.push(`Review comments:\n${reply.feedback}`);

    const triggerTurn = !!reply.feedback || approved.length > 0;
    if (!triggerTurn) parts.push("Wait for instructions.");
    return { content: parts.join("\n"), triggerTurn };
  }

  function startDraft(ctx: ExtensionContext, first: Change) {
    const files: Change[] = [first];
    const controller = new AbortController();
    const qa = createQA(ctx, () => files.map(serialize));
    let draft!: Draft;
    const channel = openChannel(ctx.cwd, controller.signal, {
      ready: () => {
        draft.ready = true;
        if (isActive(draft)) showWidget(ctx, draft);
      },
      getProposal: () => ({ turnDone: draft.turnDone, files: files.map(serialize), draft: draft.savedDraft }),
      onDraft: (saved) => { if (isActive(draft)) draft.savedDraft = saved; },
      onAsk: qa,
    });
    draft = { files, ready: false, turnDone: false, controller, channel };
    pi.events.emit("pi:approval", { active: true });
    const done = (async () => {
      try {
        const reply = await channel.decision;
        if (!isActive(draft) || controller.signal.aborted) return;
        const { content, triggerTurn } = await handleDecision(draft, reply);
        if (!isActive(draft)) return;
        pi.sendMessage({ customType: "step-review", content, display: true }, { triggerTurn, deliverAs: "followUp" });
      } catch (err) {
        if (!isActive(draft) || controller.signal.aborted) return;
        const msg = err instanceof Error ? err.message : String(err);
        ctx.ui.notify(`Review failed: ${msg}`, "error");
        pi.sendMessage({ customType: "review-error", content: `Review apply failed: ${msg} Nothing was applied.`, display: true }, { triggerTurn: false });
      } finally {
        if (isActive(draft)) {
          state = { kind: "idle" };
          pi.events.emit("pi:approval", { active: false });
          ctx.ui.setWidget("edit-review", undefined);
          ctx.ui.setStatus("review", `review ${mode}`);
        }
      }
    })();
    state = { kind: "collecting", draft, done, hadPrior: false };
  }

  function stage(ctx: ExtensionContext, file: Change) {
    if (state.kind === "idle") return startDraft(ctx, file);
    if (state.kind === "awaiting") {
      state.draft.turnDone = false;
      state = { kind: "collecting", draft: state.draft, done: state.done, hadPrior: true };
    }
    if (state.kind !== "collecting") return;
    const { draft } = state;
    const idx = draft.files.findIndex((f) => f.path === file.path);
    if (idx >= 0) {
      const ex = draft.files[idx];
      ex.proposed = file.proposed;
      if (file.reason && file.reason !== ex.reason) ex.reason = file.reason;
      if (draft.savedDraft?.verdicts) delete draft.savedDraft.verdicts[ex.relPath];
      if (draft.savedDraft?.edits) delete draft.savedDraft.edits[ex.relPath];
      draft.channel.broadcast({ type: "file_updated", index: idx, file: serialize(ex) });
    } else {
      draft.files.push(file);
      draft.channel.broadcast({ type: "file_added", index: draft.files.length - 1, file: serialize(file) });
    }
    if (draft.ready) showWidget(ctx, draft);
  }

  pi.on("session_start", async (_e, ctx) => {
    mode = await loadMode();
    ctx.ui.setWidget("edit-review", undefined);
    ctx.ui.setStatus("review", `review ${mode}`);
  });
  pi.on("turn_start", () => { turnFailed = false; });
  pi.on("session_before_switch", () => cancelReview(false));
  pi.on("session_before_fork", () => cancelReview(false));
  pi.on("session_tree", () => cancelReview(false));
  pi.on("session_shutdown", () => cancelReview(false));

  pi.on("turn_end", async (event) => {
    const failed = turnFailed;
    turnFailed = false;
    if (state.kind !== "collecting") return;
    const { draft, done, hadPrior } = state;
    if (event.outcome !== "completed") {
      if (!hadPrior) await cancelReview(false);
      else {
        state = { kind: "awaiting", draft, done };
        draft.turnDone = true;
        draft.channel.broadcast({ type: "turn_done" });
      }
      return;
    }
    if (failed) {
      if (!hadPrior) await cancelReview(false);
      else {
        state = { kind: "awaiting", draft, done };
        draft.turnDone = true;
        draft.channel.broadcast({ type: "turn_done" });
      }
      return {
        continue: true,
        entries: [...event.entries, { type: "custom_message", customType: "review-error", content: "An edit failed. Fix and propose again.", display: true }],
      };
    }
    state = { kind: "awaiting", draft, done };
    draft.turnDone = true;
    draft.channel.broadcast({ type: "turn_done" });
  });

  const options = [
    { value: "on", label: "on", description: "Review edits in Neovim" },
    { value: "off", label: "off", description: "Apply edits without review" },
    { value: "cancel", label: "cancel", description: "Discard pending review" },
  ];

  pi.registerCommand("review", {
    description: "Edit review: on, off, or cancel",
    getArgumentCompletions: (p) => options.filter((o) => o.value.startsWith(p.trim().toLowerCase())),
    handler: async (args, ctx) => {
      let arg = args.trim();
      if (!arg && ctx.hasUI) {
        const picked = await ctx.ui.select(`Review mode (${mode})`, [
          `on${mode === "on" ? " (current)" : ""} — review edits in Neovim`,
          `off${mode === "off" ? " (current)" : ""} — auto-apply edits`,
          ...(state.kind !== "idle" ? ["cancel — discard pending review"] : []),
        ]);
        if (!picked) return;
        arg = picked.split(/\s+/)[0];
      }
      if (arg === "cancel") {
        if (!await cancelReview(true)) ctx.ui.notify("No pending review to cancel.", "info");
        return;
      }
      if (arg !== "on" && arg !== "off") return ctx.ui.notify("Usage: /review [on|off|cancel]", "error");
      if (arg === "on" && (!ctx.isIdle() || state.kind !== "idle")) return ctx.ui.notify("Finish the current run or cancel the pending review first.", "warning");
      mode = arg;
      if (mode === "off") await cancelReview(true);
      await writeFile(STATE_PATH, JSON.stringify({ mode }) + "\n", "utf8");
      ctx.ui.setStatus("review", `review ${mode}`);
    },
  });

  async function runReviewed<T>(
    ctx: ExtensionContext,
    reason: string | undefined,
    execute: (save: (p: string, c: string) => Promise<void>, read: (p: string) => Promise<Buffer>) => Promise<AgentToolResult<T>>,
  ): Promise<AgentToolResult<T>> {
    if (!stageEnabled(ctx)) return execute((p, c) => writeFile(p, c, "utf8"), (p) => readFile(p));
    if (state.kind === "applying") throw new Error("Applying approved edits. Try again in a moment.");

    const findStaged = (path: string) =>
      state.kind === "collecting" || state.kind === "awaiting" ? state.draft.files.find((f) => f.path === path) : undefined;

    let source: Buffer | undefined;
    const save = async (path: string, proposed: string) => {
      const staged = findStaged(path);
      const original = staged ? staged.original : (source ? source.toString("utf8") : await snapshot(path));
      const rel = relative(ctx.cwd, path);
      const relPath = rel && !rel.startsWith("..") && !isAbsolute(rel) ? rel : path;
      stage(ctx, { path, relPath, reason: reason?.trim() || "", original, proposed });
    };

    let usedStaged = false;
    let result: AgentToolResult<T>;
    try {
      result = await execute(save, async (path) => {
        const staged = findStaged(path);
        if (staged) { usedStaged = true; return Buffer.from(staged.proposed, "utf8"); }
        source = await readFile(path);
        return source;
      });
    } catch (err) {
      // If editing an already-staged file against disk content (after reading from disk), retry against disk.
      if (!usedStaged) { turnFailed = true; throw err; }
      source = undefined;
      try {
        result = await execute(save, async (path) => {
          source = await readFile(path);
          return source;
        });
      } catch (retryErr) {
        turnFailed = true;
        throw retryErr;
      }
    }

    return {
      ...result,
      content: [{ type: "text", text: state.kind === "idle" ? "Cancelled, not written." : "Staged for review in Neovim (not on disk yet). Stop here until reviewed, or revise/add edits if the user asks." }],
      terminate: true,
    };
  }

  const reasonField = { reason: Type.Optional(Type.String({ description: "Short 1-line reason why this file changes" })) };
  const guidelines = [
    "Order `edit`/`write` calls in logical reading order (contracts/core before callers/tests) and add a brief 1-line `reason` per file.",
    "Call `edit`/`write` directly in their own tool batch when possible so review opens cleanly without extra commentary. Wait for approval before dependent edits or tests.",
    "For temporary scratch scripts or test outputs, use `bash` with a temp directory instead of `write` so code review stays focused on real edits.",
  ];

  const edit = createEditToolDefinition(process.cwd());
  const write = createWriteToolDefinition(process.cwd());
  pi.registerTool({
    ...edit,
    parameters: Type.Object({ ...edit.parameters.properties, ...reasonField }),
    promptGuidelines: [...(edit.promptGuidelines ?? []), ...guidelines],
    execute: (id, params, signal, onUpdate, ctx) =>
      runReviewed(ctx, params.reason, (save, read) =>
        createEditToolDefinition(ctx.cwd, {
          operations: { readFile: read, access: (p) => access(p, constants.R_OK | constants.W_OK), writeFile: save },
        }).execute(id, params, signal, onUpdate, ctx)),
  });
  pi.registerTool({
    ...write,
    parameters: Type.Object({ ...write.parameters.properties, ...reasonField }),
    execute: (id, params, signal, onUpdate, ctx) =>
      runReviewed(ctx, params.reason, (save) =>
        createWriteToolDefinition(ctx.cwd, {
          operations: { mkdir: async (d) => { if (!stageEnabled(ctx)) await mkdir(d, { recursive: true }); }, writeFile: save },
        }).execute(id, params, signal, onUpdate, ctx)),
  });
}
