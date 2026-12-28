/**
 * On-device guidance engine. Answers a question from a knowledge pack and the
 * sanitized screen context, with no network and no model. Pure and synchronous:
 * it runs in the browser SDK (local mode) and is unit-tested in Node.
 *
 * It uses context in three ways:
 *   1. Visible error codes/messages on screen select the matching troubleshooting rule
 *      ("what's wrong?" next to a validation error).
 *   2. Workflows whose controls are on the current screen rank higher, so ambiguous
 *      questions resolve to what the user is looking at.
 *   3. (In the SDK) walkthroughs start at the step matching where the user already is.
 *
 * It never invents: every step and target comes from the pack, and when nothing in
 * the pack matches it says so instead of guessing.
 */
import type {
  Citation,
  GuidanceKind,
  GuidanceResult,
  GuidanceStep,
  GuidanceTarget,
  KnowledgePack,
  PackChunk,
  PackItem,
  PackMapping,
  PackWorkflow,
  SanitizedContext,
} from '../../contracts/src/sdk-types.ts';
import { bm25, tokenize, type Scored, KNOWN_WORDS } from './retrieve.ts';

export function normalizeLabel(label: string): string {
  return label.toLowerCase().replace(/[“”"'’]/g, '').replace(/\s+/g, ' ').trim();
}

export function slug(value: string): string {
  return value
    .toLowerCase()
    .normalize('NFKD')
    .replace(/[^a-z0-9]+/g, '-')
    .replace(/^-+|-+$/g, '')
    .slice(0, 60);
}

const PROCEDURAL = /\b(how|where|duplicate|copy|move|drag|mark|complete|finish|tick|search|track|repeat|plan|upload|attach|capture|rename|select|bring|restore|reset|wipe|show|switch|see|dictate|speak|record|format|organi[sz]e|empty|clear|unload|trash|archive|book|pin|file|put|keep|create|add|make|new|connect|set|setup|change|edit|update|invite|find|open|start|configure|enable|turn|schedule|build|use|delete|remove|download|import|export|send|save|write|bill|charge|remind|chase|nudge|resend|get|let|request|invoice)\b/i;
const TROUBLE = /\b(why|error|can'?t|cannot|won'?t|doesn'?t|didn'?t|did not|isn'?t|wasn'?t|never|keeps?|kept|stopped|fail(ed|ing|s)?|broken|wrong|problem|issue|stuck|denied|declined?|bounced?|rejected|fix|full|blocked|not (working|starting|showing|opening|hearing)|nothing happens?|says|said|message|too (big|large)|out of (space|room))\b/i;
/** Clicky Lite: "how do I use Taskly?", "how does Boardly work?", "what can Sedi do?" → an overview, not steps. */
const OVERVIEW = /\b(how (do|can|should|would) (i|you|we) use|how to use|how does .{2,30} work|how .{2,20} works|what('?s| is| are) .{2,30} for|what can (i do (in|with) )?.{0,30}do|tell me about|explain|overview|get(ting)? started|introduce|what does .{2,30} do|how do i start|where do i start|help me understand)\b/i;
const OVERVIEW_FILLER = new Set(tokenize('how do can should would you we use to does work works what is are for tell me about explain overview get getting started introduce start help understand app this thing tool tools'));
const DEFINITION = /\b(what\s+(is|are|does|do)|what'?s|mean(s|ing)?|define|definition|difference)\b/i;
/**
 * Problems a how-to guide can't solve: the user wants a person, money or account
 * changes, or reports something broken that the docs don't cover. These go straight
 * to support instead of a guessed answer.
 */
// Temro: bugs and crashes go to Report a bug (an intent), not a hand-off.
const HANDOFF = /\b((talk|speak|chat)\s+(to|with)\s+(a\s+|an\s+|your\s+)?(human|person|someone|agent|support|rep(resentative)?)|contact\s+(support|you|someone|a\s+human)|customer\s+(service|support)|real\s+person|refund|charged|overcharged|invoice\s+is\s+wrong|billing\s+(issue|problem)|cancel\s+my\s+(account|subscription)|delete\s+my\s+account|data\s+(is\s+)?(gone|lost|missing)|lost\s+(my\s+|all\s+(my\s+)?)?(data|work|everything|cards?|notes?|files?)|still\s+(broken|not\s+working|doesn'?t\s+work)|(didn'?t|doesn'?t|did\s+not)\s+help)\b/i;

/** Contact action for unsolved problems: a pre-filled email the user reviews and sends themselves. */
export function contactFallback(pack: Pick<KnowledgePack, 'application' | 'supportEmail' | 'supportUrl'>, question: string, context: SanitizedContext): GuidanceResult['fallback'] {
  const app = pack.application.name;
  if (pack.supportEmail && /^[^\s@<>()"]+@[^\s@<>()"]+\.[^\s@<>()"]+$/.test(pack.supportEmail)) {
    const subject = `Help with ${app}: ${question.slice(0, 80)}`;
    const body = [question, '', '—', context.route ? `Page: ${context.route}` : null, `Sent from ${app}'s in-app help. Edit anything before sending.`]
      .filter((line) => line !== null)
      .join('\n');
    return { label: 'Email support', url: `mailto:${pack.supportEmail}?subject=${encodeURIComponent(subject)}&body=${encodeURIComponent(body)}` };
  }
  if (pack.supportUrl && /^https?:\/\//.test(pack.supportUrl)) return { label: 'Contact support', url: pack.supportUrl };
  return { label: `Contact ${app}'s support team`, url: null };
}

interface Candidates {
  workflows: Array<Scored<PackWorkflow>>;
  errors: Array<Scored<PackItem>>;
  contextErrors: PackItem[];
  limits: Array<Scored<PackItem>>;
  concepts: Array<Scored<PackItem>>;
  chunks: Array<Scored<PackChunk>>;
}

function confidenceFrom(hit: { score: number; coverage: number }): number {
  return Math.round(Math.min(0.95, 0.3 + 0.5 * hit.coverage + 0.15 * Math.min(1, hit.score / 6)) * 100) / 100;
}

function excerpt(text: string, max = 220): string {
  const clean = text.replace(/\*\*/g, '').replace(/\s+/g, ' ').trim();
  return clean.length > max ? `${clean.slice(0, max - 1).trimEnd()}…` : clean;
}

function bestSentences(text: string, question: string, count = 2): string {
  const terms = new Set(tokenize(question));
  const sentences = text
    .replace(/\*\*/g, '')
    .replace(/^\s*[-*]\s+/gm, '')
    .replace(/([.!?])\s+/g, '$1\n')
    .split(/\n+/)
    .map((s) => s.trim())
    .filter((s) => s.length > 12);
  if (!sentences.length) return excerpt(text, 400);
  return sentences
    .map((sentence, index) => ({ sentence, index, score: tokenize(sentence).filter((token) => terms.has(token)).length }))
    .sort((a, b) => b.score - a.score || a.index - b.index)
    .slice(0, count)
    .sort((a, b) => a.index - b.index)
    .map((entry) => entry.sentence)
    .join(' ');
}

/** Ids of approved controls currently on screen (from the sanitized context). */
function onScreen(context: SanitizedContext): Set<string> {
  return new Set((context.elements ?? []).map((element) => element.navoroId));
}

function navoroIdOf(mapping: PackMapping | undefined): string | null {
  const strategy = mapping?.strategies.find((entry) => entry.type === 'navoro_id');
  return strategy ? strategy.value : null;
}

const VOCAB = new WeakMap<KnowledgePack, Set<string>>();
function vocabOf(pack: KnowledgePack): Set<string> {
  let v = VOCAB.get(pack);
  if (v) return v;
  v = new Set<string>();
  const add = (text: string | null | undefined) => { for (const t of tokenize(text ?? '')) v!.add(t); };
  for (const w of pack.workflows) { add(w.title); add(w.summary); (w.aliases ?? []).forEach(add); w.steps.forEach((st) => add(st.instruction)); }
  for (const i of pack.items) { add(i.title); add(i.body); ((i.data as { asked?: string[] }).asked ?? []).forEach(add); }
  for (const c of pack.chunks) { add(c.heading); add(c.text); }
  VOCAB.set(pack, v);
  return v;
}

function retrieve(pack: KnowledgePack, question: string, context: SanitizedContext, mappings: Map<string, PackMapping>): Candidates {
  const vocab = vocabOf(pack);
  // The app's own name ("can Sedi remind me…") says nothing about which task is meant.
  const appName = new RegExp(`\\b${pack.application.name.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}('?s)?\\b`, 'gi');
  // Temro: unless the name is all there is ("where is Temro?"): then it means the app.
  const withoutName = question.replace(appName, ' ');
  question = tokenize(withoutName).length ? withoutName : question.replace(appName, ' app ');
  const errorItems = pack.items.filter((item) => item.kind === 'known_error' || item.kind === 'troubleshooting');
  const visible = context.visibleErrors ?? [];
  const codes = visible.map((error) => error.code).filter((code): code is string => Boolean(code));
  const messages = visible.map((error) => error.message ?? '').filter(Boolean);
  const contextErrors = errorItems.filter((item) => {
    if (item.data.code && codes.includes(item.data.code)) return true;
    return messages.some((message) => normalizeLabel(message).includes(normalizeLabel(item.title)) || normalizeLabel(item.title).includes(normalizeLabel(message)));
  });

  // Context: favour workflows whose controls are on the current screen.
  const present = onScreen(context);
  const workflows = bm25(
    question,
    pack.workflows.map((workflow) => ({
      item: workflow,
      fields: [
        { text: workflow.title, weight: 3 },
        { text: (workflow.aliases ?? []).join(' '), weight: 2.5 },
        { text: workflow.summary, weight: 1 },
        { text: workflow.steps.map((step) => step.instruction).join(' '), weight: 0.5 },
      ],
    })),
    undefined,
    undefined,
    vocab,
  )
    .map((hit) => {
      // Clicky Lite: a question that contains a whole "Also asked as" phrase (or the title) is that task.
      const q = ` ${tokenize(question).join(' ')} `;
      const phrases = [hit.item.title, ...(hit.item.aliases ?? [])].map((a) => tokenize(a).join(' ')).filter((a) => a.includes(' '));
      const longest = Math.max(0, ...phrases.filter((a) => q.includes(` ${a} `)).map((a) => a.split(' ').length));
      if (longest > 0) hit = { ...hit, score: hit.score + 2.5 * longest, coverage: Math.max(hit.coverage, 0.9), phrase: true } as typeof hit;
      if (!present.size) return hit;
      const ids = hit.item.steps.map((step) => navoroIdOf(step.targetKey ? mappings.get(step.targetKey) : undefined)).filter(Boolean);
      const share = ids.length ? ids.filter((id) => present.has(id as string)).length / ids.length : 0;
      return { ...hit, score: hit.score * (1 + 0.2 * share) };
    })
    .sort((a, b) => b.score - a.score);
  // Clicky Lite: two tasks match the words equally ("remind me" fits "Add a reminder" and "Set up
  // Apple Reminders"): a general question means the general task, the one with the shorter title.
  if (workflows.length > 1) {
    const [first, second] = workflows as [Scored<PackWorkflow>, Scored<PackWorkflow>];
    const len = (w: PackWorkflow) => tokenize(w.title).length;
    const exact = (h: Scored<PackWorkflow>) => (h as { phrase?: boolean }).phrase === true;
    const qt = new Set(tokenize(question));
    const titleHits = (w: PackWorkflow) => tokenize(w.title).filter((t) => qt.has(t)).length;
    if (!exact(first) && second.coverage >= first.coverage && second.score >= first.score * 0.85 && len(second.item) < len(first.item) && titleHits(second.item) >= titleHits(first.item)) {
      workflows[0] = second;
      workflows[1] = first;
    }
  }

  return {
    workflows,
    errors: bm25(question, errorItems.map((item) => ({ item, fields: [{ text: item.title, weight: 3 }, { text: ((item.data as { asked?: string[] }).asked ?? []).join(' '), weight: 3 }, { text: item.body, weight: 1 }] })), undefined, undefined, vocab),
    contextErrors,
    // Only the title and "Also asked as" phrasings: body text mentions everyday words ("send", "invoice").
    limits: bm25(question, pack.items.filter((item) => item.kind === 'limitation').map((item) => ({ item, fields: [{ text: item.title, weight: 3 }, { text: (item.data.labels ?? []).join(' '), weight: 3 }] })), undefined, undefined, vocab),
    concepts: bm25(
      question,
      pack.items.filter((item) => item.kind === 'ui_concept').map((item) => ({ item, fields: [{ text: item.title, weight: 4 }, { text: item.body, weight: 0.5 }] })), undefined, undefined, vocab),
    chunks: bm25(question, pack.chunks.map((chunk) => ({ item: chunk, fields: [{ text: chunk.heading ?? '', weight: 2 }, { text: chunk.text, weight: 1 }] })), undefined, undefined, vocab),
  };
}

function toTarget(mapping: PackMapping | undefined): { target: GuidanceTarget | null; note: string | null } {
  if (!mapping) return { target: null, note: 'No interface control is mapped for this step.' };
  if (mapping.validation === 'broken') {
    return { target: null, note: `The control for this step (“${mapping.label}”) changed and is awaiting review, so it isn’t highlighted.` };
  }
  if (!mapping.strategies.length) return { target: null, note: 'No interface control is mapped for this step.' };
  return {
    target: { key: mapping.key, label: mapping.label, strategies: mapping.strategies, confidence: mapping.confidence, validation: mapping.validation },
    note: null,
  };
}

export function workflowSteps(workflow: PackWorkflow, mappings: Map<string, PackMapping>): GuidanceStep[] {
  return workflow.steps.map((step, index) => {
    const { target, note } = step.targetKey ? toTarget(mappings.get(step.targetKey)) : { target: null, note: null };
    return { index, title: step.title, instruction: step.instruction, target, targetNote: note };
  });
}

function singleTargetStep(mappings: Map<string, PackMapping>, labels: string[], nearNavoroId: string | null, title: string, instruction: string): GuidanceStep[] {
  let mapping: PackMapping | undefined;
  if (nearNavoroId) mapping = [...mappings.values()].find((entry) => navoroIdOf(entry) === nearNavoroId);
  for (const label of labels) {
    if (mapping) break;
    mapping = mappings.get(slug(label));
  }
  const { target, note } = toTarget(mapping);
  if (!target) return [];
  return [{ index: 0, title, instruction, target, targetNote: note }];
}

/** "How do I send an invoice?" style question for a workflow. */
export function workflowQuestion(workflow: PackWorkflow): string {
  return `How do I ${workflow.title.charAt(0).toLowerCase()}${workflow.title.slice(1)}?`;
}

/** Clicky Lite: the closest things to offer instead of a dead end (2-3 tappable questions). */
function suggestQuestions(pack: KnowledgePack, question: string, candidates: Candidates): string[] {
  const out: string[] = [];
  const add = (q: string) => {
    if (!out.includes(q) && out.length < 3) out.push(q);
  };
  const scored: Array<{ q: string; score: number }> = [
    ...candidates.workflows.slice(0, 3).map((hit) => ({ q: workflowQuestion(hit.item), score: hit.score })),
    ...candidates.concepts.slice(0, 2).map((hit) => ({ q: `What does “${hit.item.title}” mean?`, score: hit.score * 0.8 })),
    ...candidates.errors.slice(0, 1).map((hit) => ({ q: `Why: ${hit.item.title}?`, score: hit.score * 0.7 })),
  ].sort((a, b) => b.score - a.score);
  for (const entry of scored) add(entry.q);
  for (const s of pack.launcher.suggestions) add(s);
  void question;
  return out;
}

/** Damerau (optimal string alignment) distance, capped: enough for one or two typos. */
function editDistance(a: string, b: string, cap = 3): number {
  if (Math.abs(a.length - b.length) > cap) return cap + 1;
  const d: number[][] = Array.from({ length: a.length + 1 }, (_, i) => [i, ...Array(b.length).fill(0)]);
  for (let j = 1; j <= b.length; j += 1) d[0]![j] = j;
  for (let i = 1; i <= a.length; i += 1) {
    for (let j = 1; j <= b.length; j += 1) {
      const cost = a[i - 1] === b[j - 1] ? 0 : 1;
      let v = Math.min(d[i - 1]![j]! + 1, d[i]![j - 1]! + 1, d[i - 1]![j - 1]! + cost);
      if (i > 1 && j > 1 && a[i - 1] === b[j - 2] && a[i - 2] === b[j - 1]) v = Math.min(v, d[i - 2]![j - 2]! + 1);
      d[i]![j] = v;
    }
  }
  return d[a.length]![b.length]!;
}

const vocabCache = new WeakMap<KnowledgePack, Set<string>>();
const COMMON = new Set('how do does can where what why when who is are was the a an my me i to of in on for and or with it this that you your show find take open go see get make new add send set turn up off out help please want need about any all some one two its im dont cant wont isnt there here which page tab'.split(' '));

function packVocab(pack: KnowledgePack): Set<string> {
  let vocab = vocabCache.get(pack);
  if (vocab) return vocab;
  vocab = new Set<string>();
  const add = (text: string | undefined | null) => {
    for (const word of (text ?? '').toLowerCase().match(/[a-z]+/g) ?? []) if (word.length >= 3) vocab!.add(word);
  };
  add(pack.application.name);
  for (const w of pack.workflows) {
    add(w.title);
    add(w.summary);
    for (const a of w.aliases ?? []) add(a);
    for (const step of w.steps) add(step.instruction);
  }
  for (const item of pack.items) {
    add(item.title);
    add(item.body);
    for (const l of item.data.labels ?? []) add(l);
  }
  for (const m of pack.mappings) add(m.label);
  for (const p of pack.places ?? []) {
    add(p.label);
    for (const k of p.keywords ?? []) add(k);
  }
  for (const [k, v] of Object.entries(pack.synonyms ?? {})) {
    add(k);
    add(v);
  }
  vocabCache.set(pack, vocab);
  return vocab;
}

/**
 * Clicky Lite: tidy a question before matching. Lower-cases, fixes small typos against the
 * words in the app's docs ("invoce" → "invoice"), and applies the pack's synonyms
 * ("customer" → "client"). `extra` adds words seen on screen (labels, names).
 */
export function cleanQuestion(pack: KnowledgePack, question: string, extra: Iterable<string> = []): string {
  const vocab = new Set(packVocab(pack));
  for (const word of extra) if (word.length >= 3) vocab.add(word.toLowerCase());
  const synonyms = pack.synonyms ?? {};
  return question
    .toLowerCase()
    .replace(/[’‘]/g, "'")
    // Clicky Lite: conversational filler says nothing about the task ("undo... i mean how do i delete").
    .replace(/\b(i mean|i meant|sorry|oops|um+|uh+|hmm+|actually|wait|ok(ay)?|so)\b[.,!]*/g, ' ')
    .replace(/\.{2,}|…/g, ' ')
    .replace(/[a-z]+/g, (word) => {
      let fixed = word;
      if (word.length >= 4 && !vocab.has(word) && !COMMON.has(word) && !KNOWN_WORDS.has(word)) {
        const max = word.length >= 7 ? 2 : 1;
        let best: string | null = null;
        let bestD = max + 1;
        let tie = false;
        for (const candidate of vocab) {
          if (Math.abs(candidate.length - word.length) > max) continue;
          const d = editDistance(word, candidate, max);
          if (d < bestD) {
            bestD = d;
            best = candidate;
            tie = false;
          } else if (d === bestD && best && candidate !== best && candidate.slice(0, 4) !== best.slice(0, 4)) {
            tie = true;
          }
        }
        if (best && bestD <= max && !tie) fixed = best;
      }
      return synonyms[fixed] ?? fixed;
    });
}

export interface LocalAnswer {
  result: GuidanceResult;
  /** Short topic label (workflow / error / term title) for any on-device analytics the host keeps. */
  topic: string;
  match: 'handoff' | 'error' | 'term' | 'limit' | 'workflow' | 'concept' | 'chunk' | 'none';
  /** Share of the question's words the match covered (0-1). */
  coverage: number;
}

/**
 * Clicky Lite: the overview a question asks for. A tool or concept the docs describe in a
 * "Feature:" section ("how do I use Taskly"), or the app itself ("what can Sedi do"). The
 * question must be only about that subject; anything more specific is a task, not an overview.
 */
function overviewOf(pack: KnowledgePack, question: string): { id: string; sourceTitle: string; text: string; label: string | null } | null {
  const words = tokenize(question).filter((t) => !OVERVIEW_FILLER.has(t));
  const app = tokenize(pack.application.name);
  const features = pack.items.filter((item) => item.kind === 'feature');
  const subject = words.filter((t) => !app.includes(t));
  if (subject.length === 0) {
    const intro = pack.chunks[0];
    if (!intro) return null;
    const tools = features.map((f) => f.title).join(', ');
    return { id: intro.id, sourceTitle: intro.sourceTitle, label: null, text: `${intro.text.split('\n')[0]} Its parts: ${tools}. Ask me how to do anything, like the ideas below, and I’ll point at each button.` };
  }
  for (const f of features) {
    const ft = tokenize(f.title.replace(/^the\s+/i, ''));
    if (ft.length && ft.every((t) => subject.includes(t)) && subject.every((t) => ft.includes(t) || app.includes(t))) {
      const label = f.title.replace(/^the\s+/i, '');
      return { id: f.id, sourceTitle: f.sourceTitle, label: label.charAt(0).toUpperCase() + label.slice(1), text: `${f.title}: ${f.body}` };
    }
  }
  return null;
}

/** Temro: the first intent rule that fits the question names its topic. */
const intentCache = new WeakMap<object, { topic: string; re: RegExp; unless: RegExp | null; also: RegExp | null }[]>();
export function intentTopic(pack: KnowledgePack, ...questions: string[]): string | null {
  if (!pack.intents?.length) return null;
  let rules = intentCache.get(pack);
  if (!rules) {
    const expand = (s: string) => Object.entries(pack.intentDefs ?? {}).reduce((acc, [k, v]) => acc.split(`{${k}}`).join(v), s);
    const make = (s?: string) => { if (!s) return null; try { return new RegExp(expand(s), 'i'); } catch { return null; } };
    rules = pack.intents.flatMap((intent) => { const re = make(intent.pattern); return re ? [{ topic: intent.topic, re, unless: make(intent.unless), also: make(intent.also) }] : []; });
    intentCache.set(pack, rules);
  }
  const texts = questions.map((q) => ` ${q.toLowerCase().replace(/[‘’]/g, "'").replace(/\s+/g, ' ').trim()} `);
  for (const rule of rules) {
    if (texts.some((t) => rule.re.test(t) && !(rule.unless && rule.unless.test(t)) && (!rule.also || rule.also.test(t)))) return rule.topic;
  }
  return null;
}

export function answerLocally(
  pack: KnowledgePack,
  input: { question: string; context: SanitizedContext; requestId: string; sessionId?: string },
): LocalAnswer {
  const question = cleanQuestion(pack, input.question.trim().slice(0, 500));
  const context = input.context;
  const mappings = new Map(pack.mappings.map((mapping) => [mapping.key, mapping]));
  const candidates = retrieve(pack, question, context, mappings);
  // Temro: a request whose shape names a topic goes straight to it.
  // A question that contains one of the docs' own phrasings ("Also asked as") keeps that answer.
  // Compared word for word as written (no stemming or synonyms), so "set the time" doesn't claim "start timing".
  const words = (text: string) => ` ${text.toLowerCase().replace(/[‘’]/g, "'").replace(/[^a-z0-9'⌘⌥]+/g, ' ').trim()} `;
  const qWords = words(input.question);
  // A phrasing only settles the question when it is most of it: "start a timer by talking" is about voice.
  const filler = new Set('i a an the to my me it this that is are do does can could how what where please so um hey ok just in on of for with temro'.split(' '));
  const content = (text: string) => text.trim().split(' ').filter((w) => w && !filler.has(w)).length;
  const qContent = Math.max(1, content(qWords));
  const phraseScore = (phrases: string[]) => Math.max(0, ...phrases.map((phrase) => { const t = words(phrase); return t.trim().includes(' ') && qWords.includes(t) && content(t) / qContent >= 0.75 ? content(t) : 0; }));
  // The documented phrasing that covers the most of the question names the topic; otherwise the intent rules do.
  const documented = [
    ...pack.workflows.map((w) => ({ topic: w.title, score: phraseScore([w.title, ...(w.aliases ?? [])]) })),
    ...pack.items.filter((item) => item.kind === 'known_error').map((item) => ({ topic: item.title, score: phraseScore([item.title, ...((item.data as { asked?: string[] }).asked ?? [])]) + 0.5 })),
  ].filter((d) => d.score >= 1).sort((a, b) => b.score - a.score)[0];
  const intent = documented ? documented.topic : intentTopic(pack, input.question, question);
  if (intent === 'NONE') {
    // Temro: clearly not about the app ("write me a poem"). Say so instead of guessing.
    for (const list of [candidates.workflows, candidates.errors, candidates.contextErrors, candidates.limits, candidates.concepts, candidates.chunks] as unknown[][]) list.length = 0;
  } else if (intent) {
    const wf = pack.workflows.find((w) => w.title === intent);
    if (wf) {
      const hit = candidates.workflows.find((h) => h.item.id === wf.id);
      candidates.workflows.splice(0, candidates.workflows.length, { ...(hit ?? { score: 10 }), item: wf, score: Math.max(hit?.score ?? 0, 10), coverage: 1, phrase: true } as (typeof candidates.workflows)[number], ...candidates.workflows.filter((h) => h.item.id !== wf.id));
      candidates.errors.length = 0;
      candidates.limits.length = 0;
    }
    const item = pack.items.find((i) => i.title === intent && (i.kind === 'known_error' || i.kind === 'limitation'));
    if (item?.kind === 'known_error') {
      const rest = candidates.errors.filter((h) => h.item.id !== item.id);
      candidates.errors.splice(0, candidates.errors.length, { item, score: 10, coverage: 1 } as (typeof candidates.errors)[number], ...rest);
    } else if (item?.kind === 'limitation') {
      candidates.limits.splice(0, candidates.limits.length, { item, score: 10, coverage: 1 } as (typeof candidates.limits)[number]);
      candidates.workflows.length = 0;
    }
  }
  const intentError = intent !== null && candidates.errors[0]?.item.title === intent;
  const intentWorkflow = intent !== null && candidates.workflows[0]?.item.title === intent;

  let kind: GuidanceKind = 'unresolved';
  let answer = `I couldn't find that in ${pack.application.name}'s help, so I'd rather not guess. Try naming the feature, like sessions, breaks or the widget.`;
  let grounded = false;
  let confidence = 0;
  let workflow: PackWorkflow | null = null;
  let steps: GuidanceStep[] = [];
  let citations: Citation[] = [];
  let topic = 'Unmatched questions';
  /** Clicky Lite: which rule answered, so the SDK can weigh it against the on-screen finder. */
  let match: LocalAnswer['match'] = 'none';
  let overviewSuggestions: string[] | undefined;
  let coverage = 0;

  const topWorkflow = candidates.workflows[0];
  const topLimit = candidates.limits[0];
  // Clicky Lite: a bare glossary term ("net 30", "overdue") is a definition question.
  const qTokens = tokenize(question).join(' ');
  const howTo = /\b(how|can i|could i|show me|teach me|help me|where|is there)\b/i.test(question) && !DEFINITION.test(question);
  const exactConcept = qTokens && !howTo && !intentWorkflow && !intentError ? (candidates.concepts.find((hit) => tokenize(hit.item.title).join(' ') === qTokens)?.item ?? null) : null;
  const troubleIntent = TROUBLE.test(question);
  const contextError = candidates.contextErrors[0];
  const questionError = candidates.errors[0];
  // An error on screen only answers questions about a problem ("why", "what's wrong"),
  // vague ones ("help?"), or ones that match that error — never unrelated questions.
  // Vague = short and not clearly about any documented task ("help?", "what now").
  const vague = tokenize(question).length <= 3 && !(topWorkflow && topWorkflow.coverage >= 0.5);
  const handoffIntent = HANDOFF.test(question);
  // Clicky Lite: "resend the payment link" next to the error is a task, not "what's wrong?".
  const wantsTask = Boolean(topWorkflow && topWorkflow.coverage >= 0.75 && PROCEDURAL.test(question) && !troubleIntent);
  // Temro: a problem described in one of a fix's own phrasings ("open at login doesn't work")
  // is that fix, even when a how-to shares most of its words.
  const qJoined = ` ${tokenize(question).join(' ')} `;
  const phraseError = troubleIntent
    ? candidates.errors.find((hit) => [hit.item.title, ...((hit.item.data as { asked?: string[] }).asked ?? [])]
        .some((phrase) => { const t = tokenize(phrase).join(' '); return t.includes(' ') && qJoined.includes(` ${t} `); }))
    : undefined;
  const errorPick = handoffIntent
    ? null
    : intentError
    ? { item: candidates.errors[0]!.item, confidence: 0.9 }
    : phraseError
    ? { item: phraseError.item, confidence: 0.9 }
    : contextError && (troubleIntent || vague || (questionError?.item.id === contextError.id && !wantsTask))
    ? { item: contextError, confidence: 0.9 }
    : questionError && troubleIntent && questionError.coverage >= 0.4 &&
        // Clicky Lite: a how-to that matches better ("I can't see the tools") beats a loosely related error.
        !(topWorkflow && topWorkflow.coverage > questionError.coverage && topWorkflow.score >= questionError.score * 0.8) &&
        !(topWorkflow && (topWorkflow as { phrase?: boolean }).phrase === true && !questionError.item.title.toLowerCase().split(/\W+/).some((w) => w.length > 3 && /\b(blocked|full|limit|valid|reach|supported|space)\b/.test(w) && question.toLowerCase().includes(w)))
      ? { item: questionError.item, confidence: confidenceFrom(questionError) }
      : null;

  if (handoffIntent) {
    kind = 'unresolved';
    answer = `That one needs a person. I can only show you how to do things in ${pack.application.name}, so open the support page and we'll help.`;
    topic = 'Handed off to support';
    match = 'handoff';
  } else if (errorPick) {
    const data = errorPick.item.data;
    const description = errorPick.item.body.split('\n\n')[0] ?? '';
    const resolution = data.resolution ?? '';
    const near = (context.visibleErrors ?? []).find((error) => error.code && error.code === data.code)?.nearNavoroId ?? null;
    kind = 'troubleshooting';
    answer = [description, resolution].filter(Boolean).join(' ').trim();
    grounded = true;
    confidence = errorPick.confidence;
    steps = singleTargetStep(mappings, data.labels ?? [], near, 'Fix it here', resolution || description);
    citations = [{ sourceId: errorPick.item.id, sourceTitle: errorPick.item.sourceTitle, excerpt: excerpt(errorPick.item.body) }];
    topic = errorPick.item.title;
    match = 'error';
    coverage = errorPick.confidence;
  } else if (topLimit && topLimit.coverage >= 0.75 && topLimit.coverage > (topWorkflow?.coverage ?? 0) - 0.01 && !(topWorkflow && topWorkflow.coverage >= topLimit.coverage && topWorkflow.score > topLimit.score)) {
    // Clicky Lite: something the app can't do. Say so plainly and offer support.
    kind = 'unresolved';
    answer = `${pack.application.name} can't do that. ${topLimit.item.body}`.trim();
    grounded = true;
    confidence = confidenceFrom(topLimit);
    citations = [{ sourceId: topLimit.item.id, sourceTitle: topLimit.item.sourceTitle, excerpt: excerpt(topLimit.item.body) }];
    topic = topLimit.item.title;
    match = 'limit';
    coverage = topLimit.coverage;
  } else if (!intentWorkflow && OVERVIEW.test(question) && (overviewOf(pack, question) !== null)) {
    // Clicky Lite: an overview of a tool (or the whole app), pointing at the tool so they can open it.
    const ov = overviewOf(pack, question)!;
    kind = 'answer';
    answer = ov.text;
    grounded = true;
    confidence = 0.9;
    steps = ov.label ? singleTargetStep(mappings, [ov.label], null, `Here’s ${ov.label}`, `Open ${ov.label} here.`) : [];
    citations = [{ sourceId: ov.id, sourceTitle: ov.sourceTitle, excerpt: excerpt(ov.text) }];
    topic = ov.label ? `Overview: ${ov.label}` : 'Overview';
    match = 'term';
    coverage = 1;
    overviewSuggestions = ov.label ? undefined : pack.launcher.suggestions.slice(0, 4);
  } else if (exactConcept) {
    const label = exactConcept.data.label ?? exactConcept.title;
    kind = 'answer';
    answer = `${exactConcept.title}: ${exactConcept.body}`;
    grounded = true;
    confidence = 0.9;
    steps = singleTargetStep(mappings, [label], null, `Here’s “${label}”`, exactConcept.body);
    citations = [{ sourceId: exactConcept.id, sourceTitle: exactConcept.sourceTitle, excerpt: excerpt(exactConcept.body) }];
    topic = exactConcept.title;
    match = 'term';
    coverage = 1;
  } else if (
    topWorkflow && topWorkflow.coverage >= 0.5 && topWorkflow.score >= 1 &&
    (PROCEDURAL.test(question) || PROCEDURAL.test(tokenize(question).join(' ')) || topWorkflow.coverage >= 0.75) &&
    // Clicky Lite: "what's coming up next" is a documented way of asking for a task, not a definition.
    (!DEFINITION.test(question) || ((topWorkflow as { phrase?: boolean }).phrase === true && !/\b(mean(s|ing)?|define|definition|what (is|are) (a|an|the)?\s*\w+\s*\??$)/i.test(question)))
  ) {
    workflow = topWorkflow.item;
    steps = workflowSteps(workflow, mappings);
    const t = `${workflow.title.charAt(0).toLowerCase()}${workflow.title.slice(1)}`;
    const verbFirst = !/^(your|the|what|where|when|why|who|my|a|an)\b/i.test(workflow.title);
    const lead = `${verbFirst ? `Here's how to ${t}` : `Here's ${t.replace(/:.*$/, '')}`}:`;
    const prereq = workflow.prerequisites.length ? ` Before you start: ${workflow.prerequisites.join('; ')}.` : '';
    kind = 'workflow';
    answer = `${lead}${prereq}`;
    grounded = true;
    confidence = Math.min(confidenceFrom(topWorkflow), workflow.confidence + 0.05);
    citations = [{ sourceId: workflow.id, sourceTitle: workflow.sourceTitle, excerpt: excerpt(workflow.excerpt || workflow.summary) }];
    topic = workflow.title;
    match = 'workflow';
    coverage = topWorkflow.coverage;
  } else {
    const concept = candidates.concepts[0];
    const chunk = candidates.chunks[0];
    const sameTerm = concept ? tokenize(concept.item.title).join(' ') === tokenize(question).join(' ') : false;
    if (concept && concept.coverage >= 0.5 && (DEFINITION.test(question) || sameTerm)) {
      const label = concept.item.data.label ?? concept.item.title;
      kind = 'answer';
      answer = `${concept.item.title}: ${concept.item.body}`;
      grounded = true;
      confidence = confidenceFrom(concept);
      steps = singleTargetStep(mappings, [label], null, `Here’s “${label}”`, concept.item.body);
      citations = [{ sourceId: concept.item.id, sourceTitle: concept.item.sourceTitle, excerpt: excerpt(concept.item.body) }];
      topic = concept.item.title;
      match = 'concept';
      coverage = concept.coverage;
    } else if (chunk && chunk.coverage >= 0.5) {
      kind = 'answer';
      answer = bestSentences(chunk.item.text, question);
      grounded = true;
      confidence = confidenceFrom(chunk);
      citations = [{ sourceId: chunk.item.id, sourceTitle: chunk.item.sourceTitle, excerpt: excerpt(chunk.item.text) }];
      topic = chunk.item.heading ?? chunk.item.sourceTitle;
      match = 'chunk';
      coverage = chunk.coverage;
    }
  }

  // Always attached: the panel shows it up front when the answer is unresolved or
  // low-confidence, and after "Not helpful" otherwise.
  const fallback = contactFallback(pack, input.question.trim().slice(0, 500), context);

  const suggestions = overviewSuggestions ?? (kind === 'unresolved' && !handoffIntent && match !== 'limit' ? suggestQuestions(pack, question, candidates) : undefined);

  return {
    topic,
    match,
    coverage,
    result: {
      sessionId: input.sessionId ?? `local-${input.requestId}`,
      requestId: input.requestId,
      kind,
      answer: answer.slice(0, 1200),
      grounded,
      confidence,
      workflow: workflow ? { id: workflow.id, title: workflow.title } : null,
      steps,
      citations: citations.slice(0, 4),
      mode: 'local',
      fallback,
      ...(suggestions?.length ? { suggestions } : {}),
      ...(handoffIntent ? { handoff: true } : {}),
    },
  };
}
