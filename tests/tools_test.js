// Checks that the data tools refuse input that could put code into Data.lua
// or a macro line in the game: tools/gen-lua.js refuses unsafe names and
// values, and tools/extract-db2.js refuses a malformed build.
// Run with: node tests/tools_test.js (from any folder)
const { spawnSync } = require('child_process');
const fs = require('fs');
const os = require('os');
const path = require('path');

const root = path.join(__dirname, '..');
const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'downrank-tools-'));
let failures = 0;

function check(cond, msg, detail) {
  if (!cond) {
    failures++;
    console.log('FAIL: ' + msg + (detail ? '\n  ' + detail.trim().split('\n').join('\n  ') : ''));
  }
}

function sample() {
  return {
    builds: { forever: '1.60.1.70959' },
    classes: {
      priest: [{
        id: 'heal', name: 'Heal', kind: 'heal', school: 'Holy', tab: 'Holy', icon: 'spell_holy_heal02',
        ranks: [{ rank: 1, spell_id: 2054, level: 1, mana: 10, cast: 1500, parts: [{ base: 10 }] }],
      }],
    },
  };
}

// Runs the generator on data changed by edit; returns whether it succeeded,
// the Lua it wrote and what it printed.
function generate(edit) {
  const data = sample();
  edit(data);
  const inFile = path.join(dir, 'in.json');
  const outFile = path.join(dir, 'Data.lua');
  fs.writeFileSync(inFile, JSON.stringify(data));
  if (fs.existsSync(outFile)) fs.unlinkSync(outFile);
  const run = spawnSync(process.execPath, [path.join(root, 'tools', 'gen-lua.js'), inFile, outFile], { encoding: 'utf8' });
  return {
    ok: run.status === 0,
    lua: fs.existsSync(outFile) ? fs.readFileSync(outFile, 'utf8') : '',
    printed: (run.stdout || '') + (run.stderr || ''),
  };
}

function refuses(what, edit) {
  const result = generate(edit);
  check(!result.ok && result.lua === '', what + ' stops the build', result.ok ? result.lua : '');
}

for (const bad of ['Heal\n/run print(1)', 'Heal\r', 'Heal\0', 'Heal\x7f', 'Heal|cffff0000']) {
  refuses(`the name ${JSON.stringify(bad)}`, (d) => { d.classes.priest[0].name = bad; });
}
refuses('a class key with code in it', (d) => {
  d.classes['priest = nil os.exit() --'] = d.classes.priest;
  delete d.classes.priest;
});
refuses('a spell ID with code in it', (d) => { d.classes.priest[0].ranks[0].spell_id = '1, x = os.exit()'; });
refuses('a level that is not a whole number', (d) => { d.classes.priest[0].ranks[0].level = 1.5; });
refuses('a max level with code in it', (d) => { d.classes.priest[0].ranks[0].max_level = '60 } os.exit() {'; });
refuses('the part type "constructor"', (d) => { d.classes.priest[0].ranks[0].parts[0].type = 'constructor'; });

const group = generate((d) => { d.classes.priest[0].group = true; });
check(group.ok && group.lua.includes('group = true'), 'a group heal is marked', group.printed + group.lua);
const notGroup = generate((d) => { d.classes.priest[0].group = 'true, x = os.exit()'; });
check(notGroup.ok && !notGroup.lua.includes('os.exit'), 'only a plain true marks one', notGroup.printed + notGroup.lua);

const plain = generate((d) => { d.classes.priest[0].name = 'Слово Тьмы: "Боль" \\'; });
check(plain.ok && plain.lua.includes('name = "Слово Тьмы: \\"Боль\\" \\\\"'), 'a plain name is written, escaped',
  plain.printed + plain.lua);

// The build goes into the download address and file names, so a malformed
// one stops extract-db2.js before it downloads or writes anything.
for (const build of ['../../x', '1.60.1', '1.60.1.70959&product=wow', '1.60.1.70959\n']) {
  const outFile = path.join(dir, 'forever.json');
  const run = spawnSync(process.execPath, [path.join(root, 'tools', 'extract-db2.js'), build, path.join(dir, 'db2'), outFile],
    { encoding: 'utf8' });
  check(run.status === 1 && !fs.existsSync(path.join(dir, 'db2')) && !fs.existsSync(outFile),
    `the build ${JSON.stringify(build)} is refused`, (run.stdout || '') + (run.stderr || ''));
}

// A curve's brightness is hidden from addons: in game, comparing it is an
// error. The smoke test's stand-ins can be compared, so this reads the code.
const glow = fs.readFileSync(path.join(root, 'Glow.lua'), 'utf8');
const compared = glow.split('\n').filter((line) => /\balphas?(\[[^\]]*\])?\s*(==|~=|<|>)|(==|~=|<|>)=?\s*alphas?\b/.test(line));
check(compared.length === 0, 'the glow never compares a brightness', compared.join('\n'));

fs.rmSync(dir, { recursive: true, force: true });
console.log(failures === 0 ? 'tools test passed' : `${failures} tools failures`);
process.exit(failures === 0 ? 0 : 1);
