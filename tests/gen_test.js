// Checks that tools/gen-lua.js refuses names that could break a macro line or
// start an escape code in the game, and still writes plain ones.
// Run from the repository root: node tests/gen_test.js
const { spawnSync } = require('child_process');
const fs = require('fs');
const os = require('os');
const path = require('path');

const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'downrank-gen-'));
let failures = 0;

function generate(name) {
  const data = {
    builds: { forever: '1.60.1.70959' },
    classes: {
      priest: [{
        id: 'heal', name, kind: 'heal', school: 'Holy', tab: 'Holy', icon: 'spell_holy_heal02',
        ranks: [{ rank: 1, spell_id: 2054, level: 1, mana: 10, cast: 1500, parts: [{ base: 10 }] }],
      }],
    },
  };
  const inFile = path.join(dir, 'in.json');
  const outFile = path.join(dir, 'Data.lua');
  fs.writeFileSync(inFile, JSON.stringify(data));
  if (fs.existsSync(outFile)) fs.unlinkSync(outFile);
  const run = spawnSync(process.execPath, [path.join('tools', 'gen-lua.js'), inFile, outFile], { encoding: 'utf8' });
  return { ok: run.status === 0, lua: fs.existsSync(outFile) ? fs.readFileSync(outFile, 'utf8') : '' };
}

function check(cond, msg) {
  if (!cond) {
    failures++;
    console.log('FAIL: ' + msg);
  }
}

for (const bad of ['Heal\n/run print(1)', 'Heal\r', 'Heal\0', 'Heal\x7f', 'Heal|cffff0000']) {
  const result = generate(bad);
  check(!result.ok && result.lua === '', `the name ${JSON.stringify(bad)} stops the build`);
}
const plain = generate('Слово Тьмы: "Боль" \\');
check(plain.ok && plain.lua.includes('name = "Слово Тьмы: \\"Боль\\" \\\\"'), 'a plain name is written, escaped');

fs.rmSync(dir, { recursive: true, force: true });
console.log(failures === 0 ? 'gen test passed' : `${failures} gen failures`);
process.exit(failures === 0 ? 0 : 1);
