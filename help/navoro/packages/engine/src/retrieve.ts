/**
 * Lexical retrieval (BM25) over knowledge chunks and structured objects.
 * Runs in-process with no external index; adequate for per-application corpora
 * of a few thousand chunks. A vector index can be added behind the same
 * interface later (see docs/ARCHITECTURE.md).
 */

const STOPWORDS = new Set(
  'a an and are as at be but by can do does for from how i if in into is it its me my of on or our so that the their then there this to too was we what when where which who why will with you your should would could please want need get hi hey hello temro um uh quick question whats hows wheres whos thats theres heres wondering wonder tell know like trying try figure way go going about one ones thanks thank im ive id just really kind sort maybe also still something anything some any all every out up thing things stuff can down anywhere'.split(' '),
);

/** Light stemming so "reports"/"report", "creating"/"create" match. */
export function stem(token: string): string {
  if (token.length <= 3) return token;
  return token
    .replace(/tion$/, 't')
    .replace(/(ies)$/, 'y')
    .replace(/(ing|ed)$/, '')
    .replace(/(es|s)$/, '')
    .replace(/e$/, '');
}

/**
 * Clicky Lite: everyday words people use for app tasks, mapped onto one canonical word so
 * "get rid of", "trash" and "wipe" all meet "delete" in the docs. Applied to questions and
 * docs alike, so it only ever widens what matches.
 */
const PHRASES: Array<[RegExp, string]> = [
  // Temro's three shortcuts, however they're written.
  [/(\u2325|\boption\s*|\balt\s*|\bopt\s*)(\+\s*)?space(bar)?\b/g, ' optionspace launcher '],
  [/(\u2325|\boption\s*|\balt\s*|\bopt\s*)(\+\s*)?t\b/g, ' optiont '],
  [/(\u2325|\boption\s*|\balt\s*|\bopt\s*)(\+\s*)?v\b/g, ' voice '],
  [/(\u2318|\bcommand\s*|\bcmd\s*)(\+\s*)?(t|space)\b/g, ' commandkey '],
  [/\bcommand or option\b|\boption or command\b|\bwhich key is option\b|\boption key\b/g, ' commandkey '],
  // Out loud.
  [/\b(with|by|using) (my |your )?voice\b|\bout loud\b|\bhands[\s-]?free\b|\btalk (to|instead)\b|\btell it\b/g, ' voice '],
  // Time added or taken off a running timer.
  [/\b(add|plus|extend|more|another|extra|give me)( an?| \d+| one| two| five| ten| fifteen| thirty| some| a few| a couple of)? ?(more )?(min|mins|minutes?|time)\b/g, ' addtime '],
  [/\b(take off|remove|subtract|minus|knock off|less|shorten by)( an?| \d+| one| two| five| ten| fifteen| thirty| some| a few)? ?(min|mins|minutes?|time)\b/g, ' addtime '],
  // Where something went.
  [/\b(make|get) (it|the (widget|timer)|temro) (go away|disappear|off (my |the )?screen)\b|\bout of (my|the) way\b|\bin (my|the) way\b/g, ' hide '],
  [/\b(went|go|gone|is gone|disappeared|vanished|missing|lost|went away)\b/g, ' missing '],
  [/\b(bring|get) (it |the \w+ |my \w+ )?back\b|\bsee (it|the \w+) again\b/g, ' show '],
  [/\bget rid of\b/g, 'delete'],
  [/\bwhere('?s| is| are| did)\b.{0,24}\b(widget|timer|temro)\b/g, ' missing show widget '],
  [/\b(hid|hidden)\b.{0,30}\b(back|again|show|return)\b/g, ' missing show '],
  [/\b(my )?(data|info|information|timers)\b.{0,20}\b(anywhere|online|server|cloud|private|safe|shared|sold)\b|\btrack(s|ing)? (me|my)\b|\bspy\b/g, ' privacy '],
  // Days and times.
  [/\bevery (day|week|morning|evening|weekday|weekend|monday|tuesday|wednesday|thursday|friday|saturday|sunday)s?\b|\bweekdays\b/g, ' routine '],
  [/\b(at )?\d{1,2}(:\d\d)?\s?(am|pm)\b|\bo'?clock\b|\bat a (specific |certain )?time\b|\bthis (afternoon|evening)\b|\blater today\b/g, ' later '],
  [/\bback[\s-]to[\s-]back\b|\bin a row\b|\bone after (the )?another\b|\bseries of\b|\bchain\b/g, ' session '],
  [/\btime[\s-]?block(ing|s)?\b/g, ' start session '],
  [/\bcoming up\b|\bup next\b|\bupcoming\b|\bwhat'?s next\b/g, ' next '],
  [/\b(a )?bunch of\b|\ba lot of\b|\blots of\b|\bmany\b/g, 'several'],
  [/\bstart over\b|\bbegin again\b|\bfrom scratch\b/g, 'restart'],
  [/\b(at|on) (login|startup|start[\s-]?up|boot)\b|\bwhen (my |the )?mac (starts|turns on|boots)\b|\blogin items?\b/g, ' login '],
  [/\b(sent|send|shared|go|goes|leave|leaves|uploaded) (anywhere|somewhere|online|to (a|the) (server|cloud|internet))\b/g, ' privacy '],
];
const SYNONYMS: Record<string, string> = {
  remove: 'delete', trash: 'delete', erase: 'delete', wipe: 'delete', discard: 'delete', unsave: 'delete', forget: 'delete',
  rename: 'edit', modify: 'edit', update: 'edit', change: 'edit', adjust: 'edit', tweak: 'edit', fix: 'edit',
  shift: 'move', drag: 'move', relocate: 'move', reposition: 'move',
  create: 'start', make: 'start', new: 'start', set: 'start', begin: 'start', launch: 'start', run: 'start', kick: 'start',
  habit: 'routine', habits: 'routine', daily: 'routine', recurring: 'routine', recur: 'routine', repeating: 'routine', repeat: 'routine', weekly: 'routine',
  schedule: 'plan', scheduled: 'plan', book: 'plan', planned: 'plan', reschedule: 'plan',
  music: 'sound', noise: 'sound', ambience: 'sound', ambient: 'sound', rain: 'sound', lofi: 'sound', binaural: 'sound', sounds: 'sound', audio: 'sound',
  alarm: 'chime', ding: 'chime', beep: 'chime', beeping: 'chime', ringing: 'chime', ring: 'chime', bell: 'chime',
  countdown: 'timer', clock: 'timer', stopwatch: 'timer', timers: 'timer',
  floating: 'widget', overlay: 'widget', widgets: 'widget',
  popup: 'launcher', box: 'launcher', spotlight: 'launcher',
  preferences: 'settings', options: 'settings', prefs: 'settings', setting: 'settings', configure: 'settings',
  hotkey: 'shortcut', hotkeys: 'shortcut', keybinding: 'shortcut', keys: 'shortcut', keyboard: 'shortcut', shortcuts: 'shortcut', remap: 'shortcut',
  bookmark: 'save', store: 'save', keep: 'save', saved: 'save', favourite: 'save', favorite: 'save',
  freeze: 'pause', hold: 'pause', resume: 'pause', unpause: 'pause', continue: 'pause',
  startup: 'login', boot: 'login', autostart: 'login', automatically: 'login',
  mic: 'voice', microphone: 'voice', dictate: 'voice', dictation: 'voice', speech: 'voice', speak: 'voice', talk: 'voice', say: 'voice', spoken: 'voice',
  bought: 'purchase', buy: 'purchase', paid: 'purchase', unlock: 'purchase', reinstall: 'purchase', cost: 'purchase', price: 'purchase', subscription: 'purchase',
  history: 'recent', recents: 'recent',
  minimize: 'hide', tuck: 'hide', minimise: 'hide',
  disappear: 'missing', vanish: 'missing',
  unhide: 'show', reappear: 'show',
  tomato: 'pomodoro', pomodoros: 'pomodoro',
  stretch: 'move', stretches: 'move', stretching: 'move', exercise: 'move', exercises: 'move', movement: 'move',
  rest: 'break', breather: 'break',
  collapse: 'fold', shrink: 'fold',
  appearance: 'look', theme: 'look', dark: 'look', light: 'look', opacity: 'look', transparency: 'look', bigger: 'look',
  blocks: 'block', chunk: 'block', chunks: 'block', segment: 'block',
  appointment: 'block', meeting: 'block',
  done: 'complete', finished: 'complete', finish: 'complete',
  item: 'task', items: 'task', todo: 'task',
};
/** Clicky Lite: everyday words the synonym rules understand; typo correction must leave them alone. */
export const KNOWN_WORDS = new Set([
  ...Object.keys(SYNONYMS),
  ...'analysis analyses analyze analyse report reports homework essay article meeting meetings brought bring brings thought taught caught bough though through tough rough cough grab coffee accidentally accident someone something anything everything nothing kick kicked kicks capital'.split(' '),
  ...'rid scratch begin again later coming upcoming every weekday weekdays weekend monday tuesday wednesday thursday friday saturday sunday clock todo todos optionspace optiont commandkey addtime missing doesnt dont didnt cant wont isnt wasnt arent havent hasnt couldnt shouldnt wouldnt im ive id'.split(' '),
]);

export function tokenize(text: string): string[] {
  let t = text.toLowerCase().normalize('NFKD').replace(/[\u2019']/g, '');
  for (const [re, word] of PHRASES) t = t.replace(re, ` ${word} `);
  return (t.match(/[a-z0-9]+/g) ?? [])
    .filter((token) => !STOPWORDS.has(token) && token.length > 1)
    .map((token) => SYNONYMS[token] ?? token)
    .map(stem);
}

export interface Document<T> {
  item: T;
  /** Weighted fields: text and weight (e.g. heading ×2). */
  fields: Array<{ text: string; weight: number }>;
}

export interface Scored<T> {
  item: T;
  score: number;
  /** Fraction of distinct query terms present in the document (0–1). */
  coverage: number;
}

export function bm25<T>(query: string, docs: Array<Document<T>>, k1 = 1.4, b = 0.7, vocab?: Set<string>): Array<Scored<T>> {
  const queryTerms = [...new Set(tokenize(query))];
  if (!queryTerms.length || !docs.length) return [];
  const docTerms = docs.map((doc) => {
    const counts = new Map<string, number>();
    let length = 0;
    for (const field of doc.fields) {
      for (const token of tokenize(field.text)) {
        counts.set(token, (counts.get(token) ?? 0) + field.weight);
        length += field.weight;
      }
    }
    return { counts, length };
  });
  const avgLength = docTerms.reduce((sum, doc) => sum + doc.length, 0) / docTerms.length || 1;
  const docFreq = new Map<string, number>();
  for (const term of queryTerms) docFreq.set(term, docTerms.filter((doc) => doc.counts.has(term)).length);
  // Clicky Lite: words no document uses ("pay rent", "lunch") are what the person wants to do it
  // *to*, not which task they mean. Coverage counts only words the docs know.
  // "Known" means the whole help center uses the word (vocab), not just this group of docs.
  const known = queryTerms.filter((term) => (vocab ? vocab.has(term) : (docFreq.get(term) ?? 0) > 0));
  const denominator = known.length >= 1 && known.length < queryTerms.length ? known.length : queryTerms.length;

  return docs
    .map((doc, index) => {
      const terms = docTerms[index];
      if (!terms) return { item: doc.item, score: 0, coverage: 0 };
      let score = 0;
      let matched = 0;
      for (const term of queryTerms) {
        const tf = terms.counts.get(term) ?? 0;
        if (!tf) continue;
        matched += 1;
        const df = docFreq.get(term) ?? 0;
        const idf = Math.log(1 + (docs.length - df + 0.5) / (df + 0.5));
        score += (idf * tf * (k1 + 1)) / (tf + k1 * (1 - b + (b * terms.length) / avgLength));
      }
      return { item: doc.item, score, coverage: Math.min(1, matched / denominator) };
    })
    .filter((result) => result.score > 0)
    .sort((a, b) => b.score - a.score);
}
