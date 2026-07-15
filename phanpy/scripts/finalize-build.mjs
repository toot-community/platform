import assert from 'node:assert/strict';
import { readFile, readdir, writeFile } from 'node:fs/promises';
import path from 'node:path';

const upstreamDir = path.resolve(process.argv[2] || '.phanpy-upstream');
const distDir = path.join(upstreamDir, 'dist');
const configDir = path.resolve(import.meta.dirname, '..');

const read = (relativePath) =>
  readFile(path.join(distDir, relativePath), 'utf8');

const isAtLeast = (current, minimum) => {
  const currentParts = current.split('.').map(Number);
  const minimumParts = minimum.split('.').map(Number);
  for (let index = 0; index < minimumParts.length; index += 1) {
    const currentPart = currentParts[index] || 0;
    if (currentPart > minimumParts[index]) return true;
    if (currentPart < minimumParts[index]) return false;
  }
  return true;
};

const [
  indexHtml,
  robots,
  versionText,
  extraHeaders,
  distEntries,
  routerPackage,
  wsPackage,
] =
  await Promise.all([
    read('index.html'),
    read('robots.txt'),
    read('version.json'),
    readFile(path.join(configDir, 'headers'), 'utf8'),
    readdir(distDir, { recursive: true }),
    readFile(
      path.join(upstreamDir, 'node_modules/react-router-dom/package.json'),
      'utf8',
    ).then(JSON.parse),
    readFile(path.join(upstreamDir, 'node_modules/ws/package.json'), 'utf8').then(
      JSON.parse,
    ),
  ]);

assert.ok(
  isAtLeast(routerPackage.version, '6.30.4'),
  `react-router-dom ${routerPackage.version} is below security minimum 6.30.4`,
);
assert.ok(
  isAtLeast(wsPackage.version, '8.21.1'),
  `ws ${wsPackage.version} is below security minimum 8.21.1`,
);

assert.match(indexHtml, /<title>Phanpy for toot\.community<\/title>/);
assert.match(indexHtml, /content="no-referrer"/);
assert.match(robots, /Allow:\s*\//);
assert.doesNotMatch(robots, /Disallow:\s*\//);

const version = JSON.parse(versionText);
assert.match(version.commitHash, /^[0-9a-f]{7,40}$/);
assert.ok(version.buildTime, 'version.json must contain a build time');

const manifestName = distEntries.find((name) =>
  /^manifest.*\.webmanifest$/.test(name),
);
assert.ok(manifestName, 'PWA manifest was not generated');
const manifest = JSON.parse(await read(manifestName));
assert.equal(manifest.name, 'Phanpy for toot.community');
assert.equal(manifest.short_name, 'Phanpy for toot.community');

const jsFiles = distEntries.filter((name) => name.endsWith('.js'));
const jsContents = await Promise.all(jsFiles.map(read));
const javascript = jsContents.join('\n');
assert.match(javascript, /toot\.community/);
assert.doesNotMatch(
  javascript,
  /translang\.phanpy\.social/,
  'external TransLang endpoint must remain disabled',
);

const headersPath = path.join(distDir, '_headers');
let generatedHeaders = '';
try {
  generatedHeaders = await read('_headers');
} catch (error) {
  if (error.code !== 'ENOENT') throw error;
}

const mergedHeaders = `${generatedHeaders.trim()}\n\n${extraHeaders.trim()}\n`;
await writeFile(headersPath, mergedHeaders, 'utf8');

console.log(
  JSON.stringify(
    {
      buildTime: version.buildTime,
      commitHash: version.commitHash,
      manifest: manifestName,
      securityMinimums: {
        reactRouterDom: routerPackage.version,
        ws: wsPackage.version,
      },
      externalFeatures: {
        giphy: false,
        imageDescriptionGenerator: false,
        rollbar: false,
        translang: false,
      },
    },
    null,
    2,
  ),
);
