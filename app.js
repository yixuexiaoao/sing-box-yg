const { createServer } = require('node:http');
const { execFile } = require('child_process');
const { readFileSync } = require('fs');
const { homedir, userInfo } = require('os');
const { join } = require('path');
const { timingSafeEqual } = require('crypto');
// 兼容旧站点的 .env，仅加载管理令牌，不执行旧 node_modules 中的代码。
function envToken() {
    const match = readValue('.env').match(/^[ \t]*(?:export[ \t]+)?SBYG_ADMIN_TOKEN[ \t]*=[ \t]*([^\r\n]*)/m);
    return match ? match[1].split('#')[0].trim().replace(/^(['"`])(.*)\1$/, '$2') : '';
}
const configuredToken = process.env.SBYG_ADMIN_TOKEN ?? envToken();
const home = homedir();
const username = userInfo().username.toLowerCase();
const workdir = join(home, 'domains', `${username}.serv00.net`, 'logs');
let running = false;
function readValue(path) {
    try { return readFileSync(path, 'utf8').trim(); } catch { return ''; }
}
function authorized(req) {
    const token = configuredToken || readValue(join(home, '.sbyg-admin-token'));
    const supplied = req.headers.authorization || '';
    if (!/^[a-f0-9]{64}$/.test(token)) return false;
    const expected = Buffer.from(`Bearer ${token}`);
    const actual = Buffer.from(supplied);
    return actual.length === expected.length && timingSafeEqual(actual, expected);
}
function send(res, status, body, type = 'text/plain') {
    res.writeHead(status, { 'Content-Type': type + '; charset=utf-8' });
    res.end(body);
}
function runScript(script, res, success) {
    if (running) {
        if (res) send(res, 409, '已有管理操作正在执行');
        return;
    }
    running = true;
    execFile('bash', [join(home, script)], { timeout: 180000, maxBuffer: 1024 * 1024 }, (error) => {
        running = false;
        if (error) {
            if (res) send(res, 500, '管理操作失败，请通过 SSH 查看日志');
            return;
        }
        if (res) send(res, 200, success);
    });
}
const operations = new Map([
    ['/up', ['serv00keep.sh', '网页保活启动完成']],
    ['/re', ['webrestart.sh', '主程序重启成功']],
    ['/rp', ['webport.sh', '端口重置完成']]
]);
const server = createServer((req, res) => {
    res.setHeader('Cache-Control', 'no-store');
    res.setHeader('X-Content-Type-Options', 'nosniff');
    const path = req.url.split('?')[0].replace(/\/$/, '');
    const read = req.method === 'GET' || req.method === 'HEAD';
    const missing = () => send(res, 404, 'Not Found');
    if (read && /^\/list\/[^/]+$/.test(path)) {
        let key;
        try { key = decodeURIComponent(path.slice(6)); } catch { return missing(); }
        const uuid = readValue(join(workdir, 'UUID.txt'));
        if (!uuid || key !== uuid) return missing();
        const content = readValue(join(workdir, 'list.txt'));
        return content ? send(res, 200, content) : missing();
    }
    if (!authorized(req)) return missing();
    if (read && path === '/jc') return send(res, 200, JSON.stringify({ busy: running }), 'application/json');
    if (req.method !== 'POST' || !operations.has(path)) return missing();
    const [script, success] = operations.get(path);
    runScript(script, res, success);
});
setInterval(() => runScript('serv00keep.sh'), (2 * 60 + 15) * 60 * 1000);
server.listen(3000);
