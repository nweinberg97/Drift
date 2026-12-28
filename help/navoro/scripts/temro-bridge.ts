/**
 * The help engine as the Mac app runs it (JavaScriptCore, no network, no Node).
 * Bundled by scripts/gen-help-bundle.sh into one script that sets `TemroHelp`.
 */
import { answerLocally, validatePack } from '../packages/engine/src/index.ts';
import type { KnowledgePack } from '../packages/contracts/src/sdk-types.ts';

let pack: KnowledgePack | null = null;

/** Loads the pack; returns the greeting, starter questions, browse groups and step targets as JSON. */
export function load(json: string): string {
  pack = validatePack(JSON.parse(json));
  return JSON.stringify({
    greeting: pack.launcher.greeting,
    suggestions: pack.launcher.suggestions,
    supportUrl: pack.supportUrl,
    browse: pack.browse ?? { popular: [], groups: [] },
    targets: pack.targets ?? {},
  });
}

/** A how-to or a problem by its exact title (from Browse), in the same shape as ask(). */
export function topic(title: string): string {
  if (!pack) throw new Error('Help pack not loaded');
  const w = pack.workflows.find((x) => x.title === title);
  if (w) {
    return JSON.stringify({
      kind: 'workflow', topic: `How to ${w.title.charAt(0).toLowerCase()}${w.title.slice(1)}`, match: 'workflow', title: w.title,
      text: w.summary, steps: w.steps.map((st) => st.instruction), targets: w.steps.map((st) => st.targetKey ?? ''),
      suggestions: [], supportUrl: null, handoff: false,
    });
  }
  const e = pack.items.find((x) => x.kind === 'known_error' && x.title === title);
  if (e) {
    return JSON.stringify({
      kind: 'troubleshooting', topic: `Troubleshooting: ${e.title}`, match: 'error', title: null,
      text: e.body, steps: [], targets: [], suggestions: [], supportUrl: null, handoff: false,
    });
  }
  return ask(title);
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
    targets: r.workflow ? (pack.workflows.find((w) => w.id === r.workflow!.id)?.steps.map((st) => st.targetKey ?? '') ?? []) : [],
    suggestions: r.suggestions ?? [],
    supportUrl: r.fallback ? r.fallback.url : null,
    handoff: r.handoff === true || local.match === 'handoff',
  });
}
