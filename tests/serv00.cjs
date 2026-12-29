const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const crypto = require('node:crypto');
const token = '1'.repeat(64);
const http = require('node:http');
let server;
const commands = [];
let complete;
vm.runInNewContext(fs.readFileSync(path.join(__dirname, '..', 'app.js'), 'utf8'), {
    Buffer, process: { env: {} }, setInterval() {},
    require(name) {
        if (name === 'node:http') return { createServer(handler) {
            server = http.createServer(handler);
            return { listen(port) { assert.equal(port, 3000); } };
        } };
        if (name === 'child_process') return { execFile(file, args, options, callback) {
            commands.push({ file, args, options }); complete = callback; onStart();
        } };
        if (name === 'fs') return { readFileSync(file) {
            if (file.endsWith('.sbyg-admin-token')) return token;
            if (file.endsWith('UUID.txt')) return 'test-uuid';
            if (file.endsWith('list.txt')) return 'test subscription';
            throw new Error('missing fixture');
        } };
        if (name === 'os') return { homedir: () => '/fixture', userInfo: () => ({ username: 'Test' }) };
        if (name === 'path') return path.posix;
        if (name === 'crypto') return crypto;
        throw new Error(`unexpected module ${name}`);
    }
});
async function exercise() {
    await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
    const base = 'http://127.0.0.1:' + server.address().port;
    const request = (path, method = 'GET', auth = false) => fetch(base + path, {
        method, headers: auth ? { Authorization: 'Bearer ' + token } : {}
    });
    for (const url of ['/up', '/re', '/rp', '/jc']) {
        const res = await request(url, url === '/jc' ? 'GET' : 'POST');
        assert.equal(res.status, 404);
        assert.equal(res.headers.get('cache-control'), 'no-store');
    }
    assert.equal(commands.length, 0);
    for (const [url, script] of [['/up', 'serv00keep.sh'], ['/re', 'webrestart.sh'], ['/rp', 'webport.sh'], ['/up', null]]) {
        const started = new Promise(resolve => { onStart = resolve; });
        const result = request(url, 'POST', true);
        assert.equal(await Promise.race([started, result]), undefined, 'operation did not start');
        assert.equal(commands.at(-1).file, 'bash');
        assert.equal(commands.at(-1).args[0], '/fixture/' + (script || 'serv00keep.sh'));
        assert.equal((await request(url, 'POST', true)).status, 409);
        assert.deepEqual(await (await request('/jc', 'GET', true)).json(), { busy: true });
        complete(script ? null : new Error('fixture failure'), 'private output', 'private error');
        const res = await result;
        assert.equal(res.status, script ? 200 : 500);
        assert.ok(!(await res.text()).includes('private'));
    }
    assert.deepEqual(await (await request('/jc', 'GET', true)).json(), { busy: false });
    assert.equal((await request('/list/wrong')).status, 404);
    assert.equal(await (await request('/list/test-uuid?x=1')).text(), 'test subscription');
}
let onStart;
exercise().then(() => console.log("PASS Serv00 HTTP and deployment slots")).finally(() => { server.close(); server.closeAllConnections(); }).catch(error => { console.error(error); process.exitCode = 1; });
const keep = fs.readFileSync(path.join(__dirname, '..', 'serv00keep.sh'), 'utf8').split(/\r?\n/);
for (const [line, name] of [[14, 'UUID'], [15, 'ARGO_DOMAIN'], [16, 'ARGO_AUTH'], [17, 'vless_port'], [18, 'vmess_port'], [19, 'hy2_port'], [20, 'IP'], [21, 'reym']]) {
    assert.ok(keep[line - 1].startsWith(`export ${name}=`), `deployment slot ${line} retained`);
}
for (const file of ['serv00.sh', 'serv00keep.sh']) {
    const installer = fs.readFileSync(path.join(__dirname, '..', file), 'utf8');
    assert.doesNotMatch(installer, /\bnpm\s+install|\.npmrc/);
}
