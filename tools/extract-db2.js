// Builds tools/forever.json from the WoW Forever client's own spell tables.
//
// The tables are the client's DB2 files, exported as CSV by wago.tools for a
// given build. tools/spells.json says which spell IDs make up each spell; all
// numbers (base amount, variance, growth per level, coefficient, ticks, chain
// jumps, learn level, mana, cast time, channel, school, name) come from the
// tables.
//
// Usage:
//   node tools/extract-db2.js <build> <csv dir> tools/forever.json
//   e.g. node tools/extract-db2.js 1.60.1.70959 db2 tools/forever.json
// The CSVs are downloaded into <csv dir> if missing:
//   https://wago.tools/db2/<Table>/csv?build=<build>&product=wowf
const fs = require('fs');
const path = require('path');
const { execFileSync } = require('child_process');

const [, , build, dir, outFile] = process.argv;
if (!build || !dir || !outFile) {
  console.error('usage: node extract-db2.js <build> <csv dir> <out.json>');
  process.exit(1);
}
// The build goes into the download address and the file names.
if (!/^\d+\.\d+\.\d+\.\d+$/.test(build)) {
  console.error(`bad build "${build}": expected four numbers, such as 1.60.1.70959`);
  process.exit(1);
}
const TABLES = ['SpellEffect', 'SpellLevels', 'SpellMisc', 'SpellPower', 'SpellCastTimes', 'SpellDuration', 'SpellName'];

fs.mkdirSync(dir, { recursive: true });
for (const table of TABLES) {
  const file = path.join(dir, `${table}-${build}.csv`);
  if (fs.existsSync(file)) continue;
  const url = `https://wago.tools/db2/${table}/csv?build=${build}&product=wowf`;
  console.log('downloading', table);
  execFileSync('curl', ['-sSfL', '-o', file, url]);
}

// Minimal CSV reader: handles quoted fields (spell names contain commas).
function parseCsv(text) {
  const rows = [];
  let row = [], field = '', quoted = false;
  for (let i = 0; i < text.length; i++) {
    const c = text[i];
    if (quoted) {
      if (c === '"' && text[i + 1] === '"') { field += '"'; i++; }
      else if (c === '"') quoted = false;
      else field += c;
    } else if (c === '"') quoted = true;
    else if (c === ',') { row.push(field); field = ''; }
    else if (c === '\n' || c === '\r') {
      if (c === '\r' && text[i + 1] === '\n') i++;
      row.push(field); rows.push(row); row = []; field = '';
    } else field += c;
  }
  if (field || row.length) { row.push(field); rows.push(row); }
  const header = rows.shift();
  return rows.filter((r) => r.length > 1).map((r) => Object.fromEntries(header.map((h, i) => [h, r[i]])));
}
const load = (table) => parseCsv(fs.readFileSync(path.join(dir, `${table}-${build}.csv`), 'utf8'));
const bySpell = (rows, key = 'SpellID') => {
  const map = new Map();
  for (const r of rows) {
    if (r.DifficultyID && r.DifficultyID !== '0') continue;
    const id = Number(r[key]);
    if (!map.has(id)) map.set(id, []);
    map.get(id).push(r);
  }
  return map;
};

const effects = bySpell(load('SpellEffect'));
const levels = bySpell(load('SpellLevels'));
const misc = bySpell(load('SpellMisc'));
const power = bySpell(load('SpellPower'));
const names = new Map(load('SpellName').map((r) => [Number(r.ID), r.Name_lang]));
const castTimes = new Map(load('SpellCastTimes').map((r) => [r.ID, Number(r.Base)]));
const durations = new Map(load('SpellDuration').map((r) => [r.ID, Number(r.Duration)]));

const SCHOOLS = { 1: 'Physical', 2: 'Holy', 4: 'Fire', 8: 'Nature', 16: 'Frost', 32: 'Shadow', 64: 'Arcane', 20: 'Frostfire' };
// SpellEffect.Effect
const EFFECT_DAMAGE = 2, EFFECT_LEECH = 9, EFFECT_HEAL = 10;
const AURA_EFFECTS = new Set([6, 35, 65]); // apply aura, party area aura, raid area aura
// SpellEffect.EffectAura
const AURA_DAMAGE = new Set([3, 53, 226, 271]); // periodic damage, leech, dummy, ramping
const AURA_HEAL = 8, AURA_ABSORB = 69, AURA_TRIGGER = 23;
// SpellMisc.Attributes_1 channel flags
const CHANNELED = 0x4 | 0x40;

const num = (v) => Number(v) || 0;
const round = (v, d) => Math.round(v * 10 ** d) / 10 ** d;

function parts(id, duration) {
  const out = [];
  const rows = (effects.get(id) || []).sort((a, b) => num(a.EffectIndex) - num(b.EffectIndex));
  for (const e of rows) {
    const effect = num(e.Effect), aura = num(e.EffectAura);
    // Damage the spell does to its own caster (Hellfire burning you) is not
    // its output; its damage to enemies comes through the trigger below.
    const onCaster = e.ImplicitTarget_0 === '1';
    if (onCaster && (effect === EFFECT_DAMAGE || AURA_DAMAGE.has(aura))) continue;
    const p = { base: round(num(e.EffectBasePointsF), 4) };
    if (effect === EFFECT_HEAL || effect === EFFECT_DAMAGE || effect === EFFECT_LEECH) {
      p.effect = effect === EFFECT_HEAL ? 'heal' : 'damage';
    } else if (AURA_EFFECTS.has(effect) && (aura === AURA_HEAL || AURA_DAMAGE.has(aura))) {
      const period = num(e.EffectAuraPeriod);
      if (!period || !duration) continue;
      p.type = 'periodic';
      p.effect = aura === AURA_HEAL ? 'heal' : 'damage';
      p.ticks = Math.round(duration / period);
    } else if (AURA_EFFECTS.has(effect) && aura === AURA_TRIGGER) {
      // Each tick casts another spell (Arcane Missiles): use its direct effect.
      const period = num(e.EffectAuraPeriod);
      const tick = parts(num(e.EffectTriggerSpell), 0).find((t) => !t.type);
      if (!period || !duration || !tick) continue;
      out.push({ ...tick, type: 'periodic', ticks: Math.round(duration / period), variance: undefined });
      continue;
    } else if (AURA_EFFECTS.has(effect) && aura === AURA_ABSORB) {
      p.type = 'absorb';
      p.effect = 'absorb';
    } else continue;
    if (num(e.Variance)) p.variance = round(num(e.Variance), 4);
    if (num(e.EffectRealPointsPerLevel)) p.per_level = round(num(e.EffectRealPointsPerLevel), 4);
    if (num(e.EffectBonusCoefficient)) p.coef = round(num(e.EffectBonusCoefficient), 4);
    if (num(e.EffectChainTargets) > 1) {
      p.chain = num(e.EffectChainTargets);
      p.jump = round(num(e.EffectChainAmplitude), 4);
    }
    // An effect with no amount and no coefficient (Flamestrike's empty burn).
    if (!p.base && !p.coef) continue;
    out.push(p);
  }
  return out;
}

function rank(id, index) {
  const lv = (levels.get(id) || [])[0];
  const mi = (misc.get(id) || [])[0];
  const pw = (power.get(id) || []).find((r) => r.PowerType === '0');
  if (!lv || !mi || !pw) throw new Error(`spell ${id}: missing levels, misc or mana cost`);
  const duration = durations.get(mi.DurationIndex) || 0;
  const r = {
    rank: index + 1,
    spell_id: id,
    level: num(lv.BaseLevel),
    max_level: num(lv.MaxLevel) || undefined,
    mana: num(pw.ManaCost),
    cast: castTimes.get(mi.CastingTimeIndex) || 0,
    parts: parts(id, duration),
  };
  if (num(mi.Attributes_1) & CHANNELED) {
    r.channel = true;
    r.cast = duration; // a channel lasts its duration
  } else if (duration > 0 && r.parts.some((p) => p.type === 'periodic')) {
    r.duration = duration; // how long a heal or damage over time runs
  }
  return { r, school: SCHOOLS[num(mi.SchoolMask)] };
}

const list = JSON.parse(fs.readFileSync(path.join(__dirname, 'spells.json'), 'utf8'));
const out = { builds: { forever: build }, classes: {} };
for (const cls of Object.keys(list)) {
  out.classes[cls] = list[cls].map((s) => {
    const ranks = s.ranks.map(rank);
    const empty = ranks.filter((x) => !x.r.parts.length).map((x) => x.r.spell_id);
    if (empty.length) {
      console.warn(`skipping ${cls}/${s.key}: no heal, damage or absorb amount in spells ${empty.join(", ")}`);
      return null;
    }
    return {
      id: s.key,
      name: names.get(s.ranks[0]) || s.key,
      tab: s.tab,
      icon: s.icon,
      kind: s.kind,
      group: s.group === true || undefined, // heals several people at once
      school: ranks[0].school,
      ranks: ranks.map((x) => x.r),
    };
  }).filter(Boolean);
}
fs.writeFileSync(outFile, JSON.stringify(out, null, 1) + '\n');
let count = 0;
for (const c in out.classes) for (const s of out.classes[c]) count += s.ranks.length;
console.log(`build ${build}: ${Object.keys(out.classes).length} classes, ${count} ranks -> ${outFile}`);
