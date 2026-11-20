// Extracts the WoW Forever spell-rank dataset from a saved copy of
// https://foreverchanges.pro/downrank-calculator
//
// Usage:
//   curl -sL -o calc.html https://foreverchanges.pro/downrank-calculator
//   node tools/extract.js calc.html tools/forever.json
const fs = require('fs');

const [, , inFile, outFile] = process.argv;
if (!inFile || !outFile) {
  console.error('usage: node extract.js <calc.html> <out.json>');
  process.exit(1);
}
const html = fs.readFileSync(inFile, 'utf8');

// Next.js streams its page data as self.__next_f.push([1,"..."]) chunks.
const re = /self\.__next_f\.push\((\[[\s\S]*?\])\)<\/script>/g;
let payload = '';
let m;
while ((m = re.exec(html))) {
  try {
    const arr = JSON.parse(m[1]);
    if (typeof arr[1] === 'string') payload += arr[1];
  } catch (e) {
    // not a data chunk
  }
}

const start = payload.indexOf('{"data":{"priest"');
if (start < 0) throw new Error('calculator dataset not found in page');

// Walk to the matching closing brace, skipping string contents.
let depth = 0;
let i = start;
let inStr = false;
for (; i < payload.length; i++) {
  const c = payload[i];
  if (inStr) {
    if (c === '\\') { i++; continue; }
    if (c === '"') inStr = false;
    continue;
  }
  if (c === '"') { inStr = true; continue; }
  if (c === '{') depth++;
  else if (c === '}') { depth--; if (depth === 0) break; }
}
const obj = JSON.parse(payload.slice(start, i + 1));

// React encodes undefined as "$undefined"; drop those keys.
const strip = (v) => {
  if (Array.isArray(v)) return v.map(strip);
  if (v && typeof v === 'object') {
    const o = {};
    for (const k in v) if (v[k] !== '$undefined') o[k] = strip(v[k]);
    return o;
  }
  return v;
};

const out = { builds: obj.builds, classes: {} };
for (const cls in obj.data) {
  out.classes[cls] = obj.data[cls]
    .filter((s) => s.forever) // a few spells only have Classic data
    .map((s) => ({ id: s.id, name: s.name, tab: s.tab, icon: s.icon, ...strip(s.forever) }));
}
fs.writeFileSync(outFile, JSON.stringify(out, null, 1) + '\n');
console.log('build', obj.builds && obj.builds.forever);
for (const c in out.classes) console.log(c.padEnd(8), out.classes[c].length, 'spells');
