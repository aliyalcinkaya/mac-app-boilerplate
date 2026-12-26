// Builds the web editors into the Swift modules that show them.
//   bun run build            both
//   bun run build editor     one
//   bun run check            builds again and compares with the committed files
import { cp, mkdir, mkdtemp, readdir, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, relative, resolve } from 'node:path';

const web = import.meta.dir;
/** Each has index.html, index.ts(x) and style.css in its folder. */
const pages: Record<string, { entry: string; out: string; also?: string[] }> = {
  editor: { entry: 'editor/index.tsx', out: '../Sources/ShellEditor/Resources/editor', also: ['editor/texts.json'] },
};

/** Small packages without a licence text of their own. Radix keeps them all in one repository, under one licence. */
const licenceOf = (name: string) => (name.startsWith('@radix-ui/') ? 'radix-ui' : name);

const args = process.argv.slice(2);
const checks = args.includes('--check');
const chosen = args.filter((arg) => !arg.startsWith('--'));
for (const name of chosen) if (!pages[name]) throw new Error(`No page is called ${name}. Choose from ${Object.keys(pages).join(', ')}.`);

let failed = false;
for (const [name, page] of Object.entries(pages)) {
  if (chosen.length ? !chosen.includes(name) : !(await Bun.file(join(web, page.entry)).exists())) continue;
  const committed = resolve(web, page.out);
  const fresh = await mkdtemp(join(tmpdir(), 'shell-web-'));
  try {
    await build(name, page.entry, fresh, page.also ?? []);
    if (checks) {
      const changed = await differences(fresh, committed);
      if (changed.length) {
        failed = true;
        console.error(`error: ${name} is out of date: ${changed.join(', ')}. Run bun run build.`);
      } else console.log(`${name} is up to date`);
    } else {
      await rm(committed, { recursive: true, force: true });
      await mkdir(committed, { recursive: true });
      await cp(fresh, committed, { recursive: true });
      const sizes = await Promise.all((await files(fresh)).map(async (file) => `${file} ${Math.ceil(Bun.file(join(fresh, file)).size / 1024)} KB`));
      console.log(`${name}: ${sizes.join(', ')}`);
    }
  } finally {
    await rm(fresh, { recursive: true, force: true });
  }
}
if (failed) process.exit(1);

async function build(name: string, entry: string, out: string, also: string[]) {
  const result = await Bun.build({
    entrypoints: [join(web, entry)],
    outdir: out,
    naming: 'index.js',
    target: 'browser',
    format: 'iife',
    minify: true,
    metafile: true,
    define: { 'process.env.NODE_ENV': '"production"' },
  });
  if (!result.success) throw new AggregateError(result.logs, `${name} did not build`);
  const css = Bun.spawnSync(['bun', '--bun', join(web, 'node_modules/.bin/tailwindcss'), '-i', join(web, name, 'style.css'), '-o', join(out, 'style.css'), '--minify'], { cwd: web });
  if (css.exitCode !== 0) throw new Error(`The styles of ${name} did not build:\n${css.stderr}`);
  await Bun.write(join(out, 'index.html'), Bun.file(join(web, name, 'index.html')));
  for (const file of also) await Bun.write(join(out, file.split('/').pop()!), Bun.file(join(web, file)));
  await Bun.write(join(out, 'LICENSES.txt'), await licences(name, Object.keys(result.metafile!.inputs)));
  await Bun.write(join(out, 'sources.sha256'), await sources(name));
}

/** The licence text of every package that is really in the bundle. */
async function licences(name: string, inputs: string[]) {
  const found = new Set<string>();
  for (const input of inputs) {
    const path = input.match(/^(?:.*\/)?node_modules\/(?:@[^/]+\/)?[^/]+/)?.[0];
    if (path) found.add(path);
  }
  const entries: string[] = [];
  for (const path of found) {
    const folder = resolve(web, path);
    const about = await Bun.file(join(folder, 'package.json')).json();
    const text = (await licenceIn(folder)) || (await licenceIn(join(web, 'node_modules', licenceOf(about.name))));
    if (!text) throw new Error(`${about.name} has no licence file.`);
    entries.push(`${about.name} ${about.version} (${about.license})\n\n${text.trim()}\n`);
  }
  // The menus in editor/ui.
  if (name === 'editor') entries.push(`shadcn/ui, adapted (MIT)\n\n${mit('2023 shadcn')}\n`);
  return entries.sort().join(`\n${'-'.repeat(80)}\n\n`);
}

async function licenceIn(folder: string) {
  const file = (await readdir(folder)).find((name) => /^(licen[cs]e|copying)/i.test(name));
  return file ? Bun.file(join(folder, file)).text() : '';
}

/** For `shasum -a 256 -c`, so that a check does not need Bun. */
async function sources(name: string) {
  const mine = ['package.json', 'bun.lock', 'build.ts', ...(await files(join(web, 'shared'))).map((file) => `shared/${file}`), ...(await files(join(web, name))).map((file) => `${name}/${file}`)];
  const lines = await Promise.all(
    mine
      .filter((file) => !/\.test\.tsx?$|\/test\/|\.md$|\.DS_Store$/.test(file))
      .sort()
      .map(async (file) => `${new Bun.CryptoHasher('sha256').update(await Bun.file(join(web, file)).arrayBuffer()).digest('hex')}  ${file}`),
  );
  return lines.join('\n') + '\n';
}

async function files(folder: string): Promise<string[]> {
  const all = await readdir(folder, { recursive: true, withFileTypes: true }).catch(() => []);
  return all.filter((entry) => entry.isFile()).map((entry) => relative(folder, join(entry.parentPath, entry.name))).sort();
}

async function differences(left: string, right: string) {
  const names = new Set([...(await files(left)), ...(await files(right))]);
  const changed: string[] = [];
  for (const name of names) {
    const [a, b] = await Promise.all([left, right].map((folder) => Bun.file(join(folder, name)).text().catch(() => null)));
    if (a === null || a !== b) changed.push(name);
  }
  return changed.sort();
}

function mit(owner: string) {
  return `MIT License

Copyright (c) ${owner}

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.`;
}
