// Stella on the desktop: one shared conversation, answered by a model the owner chose
// (Ollama on this computer, or a model on the paired Mac). Stella can explain, summarise and
// draft plans. She has no authority to act: plans she drafts are local drafts, and agent work
// happens only in Multi-Terminal sessions the owner sends explicitly.

import type { ChatMessage } from "../contracts/session";
import type { ChatTarget } from "./backend";
import type { ChatTurn, Settings } from "./state";

export const STELLA_SYSTEM_PROMPT = [
  "You are Stella, the owner's assistant inside NetRunner Desktop.",
  "Be brief, concrete and honest. Say when you do not know.",
  "You cannot take actions, run commands, send messages or change anything outside this conversation.",
  "When the owner wants work done, help them write a clear plan: starting conditions, ordered steps, how the result is checked independently, and when it is done.",
  "Never claim that something happened unless the conversation shows evidence for it.",
  "Never ask for passwords, tokens or other secrets.",
].join(" ");

const CONTEXT_TURNS = 24;
const CONTEXT_CHARS = 24_000;

/** The messages sent for the next reply: the system prompt and the most recent turns that fit. */
export function stellaMessages(turns: ChatTurn[]): ChatMessage[] {
  const picked: ChatMessage[] = [];
  let budget = CONTEXT_CHARS;
  for (const t of [...turns].reverse()) {
    if (t.role === "system" || t.failed || t.text.trim() === "") continue;
    if (picked.length >= CONTEXT_TURNS || t.text.length > budget) break;
    budget -= t.text.length;
    picked.unshift({ role: t.role === "owner" ? "user" : "assistant", content: t.text });
  }
  return [{ role: "system", content: STELLA_SYSTEM_PROMPT }, ...picked];
}

export type StellaRoute = { target: ChatTarget; model: string; label: string } | { problem: string };

/** Where Stella's next reply comes from, or why she cannot answer yet. */
export function stellaRoute(settings: Settings): StellaRoute {
  const model = settings.stella.model;
  if (settings.stella.source === "ollama") {
    if (!model) return { problem: "Choose an Ollama model for Stella in Connections." };
    return { target: { kind: "ollama", base: settings.ollamaBase }, model, label: `Ollama · ${model}` };
  }
  const gw = settings.gateways.find((g) => g.id === settings.stella.gatewayId);
  if (!gw) return { problem: "Pair a Mac and choose it for Stella in Connections." };
  if (!model) return { problem: `Choose a model on ${gw.name} for Stella in Connections.` };
  return { target: { kind: "gateway", base: gw.origin, gateway_id: gw.id }, model, label: `${gw.name} · ${model}` };
}

/**
 * Recognises a dictated plan in the owner's message ("plan: ..., then ..., done when ...").
 * Returns the parts for `spokenGraph`, or undefined when the message is not a plan request.
 */
export function planRequest(text: string): { title: string; steps: string; doneWhen: string; start: string } | undefined {
  const m = /^\s*(?:plan|new plan|make a plan)\s*[:\-–]\s*([\s\S]+)$/i.exec(text);
  if (!m) return undefined;
  const body = m[1]!;
  const done = /\b(?:done when|finished when|until)\b\s*([\s\S]+)$/i.exec(body);
  const stepsPart = done ? body.slice(0, done.index) : body;
  const doneWhen = (done?.[1] ?? "").trim().replace(/[.\s]+$/, "");
  const firstStep = stepsPart.split(/[;\n]| then /i)[0] ?? stepsPart;
  const title = firstStep.trim().replace(/[\s,.;:]+$/, "").slice(0, 60) || "New plan";
  return { title, steps: stepsPart, doneWhen, start: "" };
}
