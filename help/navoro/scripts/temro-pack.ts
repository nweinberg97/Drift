/**
 * clicky-pack: build an offline knowledge pack for Clicky Lite (from the Navoro engine).
 *
 *   node scripts/clicky-pack.ts [path/to/clicky.config.json] [--out file] [--check] [--allow-private-urls]
 *
 * Reads your docs, approved elements and privacy rules, writes a static
 * clicky-pack.json for the SDK to load from your own origin, and prints a
 * coverage report. --check exits non-zero if any documented step can't point at
 * an approved control (useful in CI after UI changes — "Refresh Learning" offline).
 */
import { readFileSync, writeFileSync, mkdirSync, existsSync } from 'node:fs';
import path from 'node:path';
import { buildPack, PackConfigError, parsePackConfig } from '../server/knowledge/pack-builder.ts';

const args = process.argv.slice(2);
const flag = (name: string) => args.includes(name);
const option = (name: string) => {
  const index = args.indexOf(name);
  return index >= 0 ? args[index + 1] : undefined;
};
const configPath = path.resolve(args.find((arg, i) => !arg.startsWith('--') && args[i - 1] !== '--out') ?? 'clicky.config.json');

if (flag('--help') || flag('-h')) {
  process.stdout.write(readFileSync(new URL(import.meta.url), 'utf8').split('*/')[0]?.replace(/^\/\*\*?|^ \* ?/gm, '') ?? '');
  process.exit(0);
}

async function main(): Promise<void> {
  if (!existsSync(configPath)) throw new PackConfigError(`No config at ${configPath}. Create a clicky.config.json (see README → Local mode).`);
  let raw: unknown;
  try {
    raw = JSON.parse(readFileSync(configPath, 'utf8'));
  } catch {
    throw new PackConfigError(`${configPath} is not valid JSON.`);
  }
  // Clicky Lite names ids `clickyId`; the Navoro engine underneath calls them `navoroId`.
  const rename = (value: unknown): unknown =>
    Array.isArray(value) ? value.map(rename) : value && typeof value === 'object'
      ? Object.fromEntries(Object.entries(value).map(([k, v]) => [k === 'clickyId' ? 'navoroId' : k, rename(v)]))
      : value;
  // Temro: intent rules live in their own file, named by the config's "intents" key.
  const intentsFile = (raw as { intents?: unknown }).intents;
  const targetsFile = (raw as { targets?: unknown }).targets;
  const browseFile = (raw as { browse?: unknown }).browse;
  if (raw && typeof raw === 'object') for (const k of ['intents', 'targets', 'browse']) delete (raw as Record<string, unknown>)[k];
  const config = parsePackConfig(rename(raw));
  const baseDir = path.dirname(configPath);
  const { pack, report } = await buildPack(config, baseDir, { allowPrivateUrls: flag('--allow-private-urls') });
  if (typeof intentsFile === 'string') {
    const rules = JSON.parse(readFileSync(path.resolve(baseDir, intentsFile), 'utf8')) as { defs?: Record<string, string>; intents: { topic: string; pattern: string; unless?: string; also?: string }[] };
    const known = new Set(['NONE', ...pack.workflows.map((w) => w.title), ...pack.items.filter((i) => i.kind === 'known_error' || i.kind === 'limitation').map((i) => i.title)]);
    const unknown = rules.intents.filter((r) => !known.has(r.topic)).map((r) => r.topic);
    if (unknown.length) throw new PackConfigError(`Intent rules name topics the docs don't have: ${unknown.join(', ')}`);
    for (const r of rules.intents) for (const s of [r.pattern, r.unless, r.also]) if (s) new RegExp(Object.entries(rules.defs ?? {}).reduce((a, [k, v]) => a.split(`{${k}}`).join(v), s), 'i');
    pack.intents = rules.intents.map(({ topic, pattern, unless, also }) => ({ topic, pattern, ...(unless ? { unless } : {}), ...(also ? { also } : {}) }));
    pack.intentDefs = rules.defs ?? {};
  }
  // Temro: every step points at a known control, and every control is used.
  if (typeof targetsFile === 'string') {
    const targets = JSON.parse(readFileSync(path.resolve(baseDir, targetsFile), 'utf8')) as NonNullable<typeof pack.targets>;
    const problems: string[] = [];
    const used = new Set<string>();
    for (const w of pack.workflows) w.steps.forEach((st, i) => {
      if (!st.targetKey) problems.push(`"${w.title}" step ${i + 1} has no {@target}`);
      else if (!targets[st.targetKey]) problems.push(`"${w.title}" step ${i + 1} points at unknown ${st.targetKey}`);
      else used.add(st.targetKey);
    });
    for (const key of Object.keys(targets)) if (!used.has(key)) problems.push(`target ${key} isn't used by any step`);
    for (const [key, t] of Object.entries(targets)) if (!t.shows?.trim()) problems.push(`target ${key} has no "shows" (what you'll see after doing it)`);
    if (problems.length) throw new PackConfigError(`Help targets:\n  ${problems.join('\n  ')}`);
    pack.targets = targets;
  }
  if (typeof browseFile === 'string') {
    const browse = JSON.parse(readFileSync(path.resolve(baseDir, browseFile), 'utf8')) as NonNullable<typeof pack.browse>;
    const howTos = new Set(pack.workflows.map((w) => w.title));
    const fixes = new Set(pack.items.filter((i) => i.kind === 'known_error').map((i) => i.title));
    const problems: string[] = [];
    for (const g of browse.groups) {
      for (const t of g.items) if (!howTos.has(t)) problems.push(`${g.name}: no how-to "${t}"`);
      for (const t of g.problems) if (!fixes.has(t)) problems.push(`${g.name}: no problem "${t}"`);
    }
    const listed = new Set(browse.groups.flatMap((g) => [...g.items, ...g.problems]));
    for (const t of [...howTos, ...fixes]) if (!listed.has(t)) problems.push(`"${t}" isn't in any browse group`);
    if (problems.length) throw new PackConfigError(`Help browse:\n  ${problems.join('\n  ')}`);
    pack.browse = browse;
  }
  const out = path.resolve(baseDir, option('--out') ?? config.out ?? 'clicky-pack.json');
  mkdirSync(path.dirname(out), { recursive: true });
  writeFileSync(out, `${JSON.stringify(pack)}\n`);

  const lines: string[] = [];
  lines.push(`clicky-pack: ${pack.application.name}`);
  for (const doc of report.docs) {
    lines.push(`  · ${doc.title} — ${doc.workflows} workflow(s), ${doc.items} rule(s)/term(s)`);
    for (const warning of doc.warnings) lines.push(`      ! ${warning}`);
  }
  lines.push(`  ${report.workflows} workflows, ${report.stepsPointing}/${report.steps} steps point at an approved control`);
  if (report.unmatchedLabels.length) {
    lines.push('  Steps that will not point at a tagged control:');
    for (const miss of report.unmatchedLabels) lines.push(`      ✗ ${miss.workflow} → "${miss.step}" (label "${miss.label}"): ${miss.detail}`);
  }
  if (report.unusedElements.length) lines.push(`  Approved elements no doc mentions: ${report.unusedElements.join(', ')}`);
  lines.push(`  Never read: ${[...pack.privacy.blockedNavoroIds, ...pack.privacy.blockedSelectors].join(', ') || '(only built-in exclusions)'}`);
  lines.push(`  Observes: ${pack.privacy.observe.join(', ')}`);
  lines.push(`  Wrote ${path.relative(process.cwd(), out)} (${(report.bytes / 1024).toFixed(1)} KB, hash ${pack.hash.slice(0, 10)})`);
  process.stdout.write(`${lines.join('\n')}\n`);
  if (flag('--check') && report.unmatchedLabels.length) {
    process.stderr.write(`clicky-pack --check: ${report.unmatchedLabels.length} step(s) can't point at an approved control.\n`);
    process.exit(2);
  }
}

main().catch((error: unknown) => {
  const message = error instanceof PackConfigError ? error.message : (error as Error).message;
  process.stderr.write(`clicky-pack: ${message}\n`);
  process.exit(1);
});
