/**
 * The help engine as the Mac app runs it (JavaScriptCore, no network, no Node).
 * Bundled by scripts/gen-help-bundle.sh into one script that sets `TemroHelp`.
 */
import { answerLocally, validatePack } from '../packages/engine/src/index.ts';
import type { KnowledgePack } from '../packages/contracts/src/sdk-types.ts';

let pack: KnowledgePack | null = null;

/** Loads the pack; returns the launcher greeting and starter questions as JSON. */
export function load(json: string): string {
  pack = validatePack(JSON.parse(json));
  return JSON.stringify({ greeting: pack.launcher.greeting, suggestions: pack.launcher.suggestions, supportUrl: pack.supportUrl });
}

/** Answers one typed question; returns plain JSON the Swift side decodes. */
export function ask(question: string): string {
  if (!pack) throw new Error('Help pack not loaded');
  const local = answerLocally(pack, { question, context: {}, requestId: 'mac' });
  const r = local.result;
  return JSON.stringify({
    kind: r.kind,
    topic: local.topic,
    match: local.match,
    title: r.workflow ? r.workflow.title : null,
    text: r.answer,
    steps: r.steps.map((s) => s.instruction),
    suggestions: r.suggestions ?? [],
    supportUrl: r.fallback ? r.fallback.url : null,
    handoff: r.handoff === true || local.match === 'handoff',
  });
}
