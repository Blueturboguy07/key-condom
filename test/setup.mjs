// The script of app.html in a page that is not real: which page opens, and who gets the card "Found a bug? Have an idea?".
import { readFileSync } from "node:fs";
import vm from "node:vm";
const html = readFileSync(new URL("../app.html", import.meta.url), "utf8");
const script = html.match(/<script>([\s\S]*)<\/script>/)[1];
let bad = 0;
const check = (name, ok, more = "") => { console.log((ok ? "PASS  " : "FAIL  ") + name, more); if (!ok) bad++; };

async function open(status, due = true, early = "") {       // early: code that runs before the first answer comes
  const sent = [], parts = {};
  const document = {getElementById: id => parts[id] ??= {style: {}, innerHTML: "", getBoundingClientRect: () => ({})}, querySelector: () => ({outerHTML: "", style: {}, focus() {}, scrollIntoView() {}})};
  const window = {webkit: {messageHandlers: {kc: {postMessage(m) {
    sent.push(m.op);
    if (m.op === "integrate") status = {...status, claude: true};
    const answer = {status, step: {due}}[m.op] || {ok: true};
    if (m.id) queueMicrotask(() => window.__reply(m.id, JSON.stringify(answer)));
  }}}}};
  const page = vm.createContext({window, document, location: {search: ""}, URLSearchParams, setTimeout});
  vm.runInContext(script, page);
  if (early) vm.runInContext(early, page);
  await new Promise(done => setTimeout(done, 20));
  return {sent, text: () => parts.step.innerHTML, run: async code => { await vm.runInContext(code, page); await new Promise(done => setTimeout(done, 5)); }};
}
const lastPage = async p => {
  await p.run("go('agent')"); await p.run("S.agent = 'claude'; go('steps')"); await p.run("add()");
  const more = p.text().includes("go('feedback')");
  if (more) await p.run("go('feedback')");
  return more && p.text().includes("Found a bug? Have an idea?");
};

let p = await open({token: true, signed_in: false, claude: false, codex: false});
check("a new person: the sign-in is first, no card", p.text().includes("signIn()") && !p.sent.includes("step_card"));
await p.run("go('os')"); check("a new person: the step is the last page", await lastPage(p) && !p.sent.includes("step_card"));
p = await open({token: true, signed_in: true, claude: false, codex: false});
check("signed in, but the setup is not finished: no card", p.text().includes("Which computer") && !p.sent.includes("step_card"), p.sent);
check("signed in, but the setup is not finished: the step is the last page", await lastPage(p));
for (const has of ["claude", "codex"]) {
  p = await open({token: true, signed_in: true, claude: false, codex: false, [has]: true});
  check(`a person who has it in ${has}: the card, one time`, p.sent.filter(x => x === "step_card").length === 1 && !await lastPage(p));
}
p = await open({token: true, signed_in: true, claude: true, codex: false}, false);
check("seen: no card and no last page", !p.sent.includes("step_card") && !await lastPage(p));
p = await open({token: true, signed_in: true, claude: true, codex: false}, true, "demo()");
check("the animation in the first moment: the page of the animation stays", p.text().includes("<h2>The demo</h2>"));
await p.run("S.demo = false; draw()");
check("the animation in the first moment: Back opens the page of a person who is signed in", p.text().includes("Which computer") && p.sent.includes("step_card"));
process.exit(bad ? 1 : 0);
