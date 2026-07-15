import assert from 'node:assert/strict';
import { readFile, writeFile } from 'node:fs/promises';
import path from 'node:path';

const upstreamDir = path.resolve(process.argv[2] || '.phanpy-upstream');
const packagePath = path.join(upstreamDir, 'package.json');
const lockPath = path.join(upstreamDir, 'package-lock.json');

const [packageJson, packageLock] = await Promise.all(
  [packagePath, lockPath].map(async (file) =>
    JSON.parse(await readFile(file, 'utf8')),
  ),
);

assert.equal(packageLock.lockfileVersion, 3, 'expected npm lockfile version 3');

const parseVersion = (version) =>
  version.replace(/^[^0-9]*/, '').split('.').map(Number);
const isOlder = (current, minimum) => {
  const currentParts = parseVersion(current);
  const minimumParts = parseVersion(minimum);
  for (let index = 0; index < minimumParts.length; index += 1) {
    const currentPart = currentParts[index] || 0;
    if (currentPart < minimumParts[index]) return true;
    if (currentPart > minimumParts[index]) return false;
  }
  return false;
};

const overrides = [];
const routerMinimum = '6.30.4';
const currentRouter = packageJson.dependencies['react-router-dom'];

if (isOlder(currentRouter, routerMinimum)) {
  packageJson.dependencies['react-router-dom'] = routerMinimum;
  packageLock.packages[''].dependencies['react-router-dom'] = routerMinimum;
  packageLock.packages['node_modules/@remix-run/router'] = {
    version: '1.23.3',
    resolved: 'https://registry.npmjs.org/@remix-run/router/-/router-1.23.3.tgz',
    integrity:
      'sha512-4An71tdz9X8+3sI4Qqqd2LWd9vS39J7sqd9EU4Scw7TJE/qB10Flv/UuqbPVgfQV9XoK8Np6jNquZitnZq5i+Q==',
    engines: { node: '>=14.0.0' },
  };
  packageLock.packages['node_modules/react-router'] = {
    version: '6.30.4',
    resolved: 'https://registry.npmjs.org/react-router/-/react-router-6.30.4.tgz',
    integrity:
      'sha512-SVUsDe+DybHM/WmYKIVYhZh1o5Dcuf16yM6WjG02Q9XVFMZIJyHYhwrr6bFBXZkVP6z69kNkMyBCujt8FaFLJA==',
    dependencies: { '@remix-run/router': '1.23.3' },
    engines: { node: '>=14.0.0' },
    peerDependencies: { react: '>=16.8' },
  };
  packageLock.packages['node_modules/react-router-dom'] = {
    version: '6.30.4',
    resolved: 'https://registry.npmjs.org/react-router-dom/-/react-router-dom-6.30.4.tgz',
    integrity:
      'sha512-q4HvNl+mmDdkS0g+MqiBZNteQJCuimWoOyHMy4T/RQLAn9Z29+E91QXRaxOujeMl2HTzRSS0KFPd7lxX3PjV0Q==',
    dependencies: {
      '@remix-run/router': '1.23.3',
      'react-router': '6.30.4',
    },
    engines: { node: '>=14.0.0' },
    peerDependencies: {
      react: '>=16.8',
      'react-dom': '>=16.8',
    },
  };
  overrides.push(`react-router-dom ${currentRouter} -> ${routerMinimum}`);
}

const wsMinimum = '8.21.1';
const wsEntry = packageLock.packages['node_modules/ws'];
assert.ok(wsEntry?.version, 'expected ws in upstream package-lock.json');

if (isOlder(wsEntry.version, wsMinimum)) {
  const currentWs = wsEntry.version;
  packageLock.packages['node_modules/ws'] = {
    ...wsEntry,
    version: '8.21.1',
    resolved: 'https://registry.npmjs.org/ws/-/ws-8.21.1.tgz',
    integrity:
      'sha512-+0NTnW77fFN/DjQi6k/Sq/Yvk4Sgajw7urW8V+asjXnRgDs9gyGkdb7EzgfhA4goXsRIZKE28fzIXBHEzhuiWw==',
  };
  overrides.push(`ws ${currentWs} -> ${wsMinimum}`);
}

await Promise.all([
  writeFile(packagePath, `${JSON.stringify(packageJson, null, 2)}\n`, 'utf8'),
  writeFile(lockPath, `${JSON.stringify(packageLock, null, 2)}\n`, 'utf8'),
]);

console.log(
  overrides.length > 0
    ? `Applied security overrides: ${overrides.join(', ')}`
    : 'Upstream dependencies already meet the security minimums',
);
